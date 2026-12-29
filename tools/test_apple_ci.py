"""Apple CI 门测试。运行: python3 tools/test_apple_ci.py"""

import platform
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover
    yaml = None

ROOT = Path(__file__).resolve().parent.parent
GATES = ROOT / "tools/ci-gates.sh"
WORKFLOW = ROOT / ".github/workflows/apple.yml"
BUILDS = [
    "flutter build ios --no-codesign",
    "flutter build ios --simulator --debug",
    "flutter build macos --debug",
]


def run(args):
    return subprocess.run(args, cwd=ROOT, capture_output=True, text=True,
                          env={"PATH": "/usr/bin:/bin", "CI": "1", "HOME": "/tmp"})


class AppleCiGateTest(unittest.TestCase):
    def test_shell_syntax(self):
        cp = run(["bash", "-n", str(GATES)])
        self.assertEqual(cp.returncode, 0, cp.stderr)

    def test_list_exposes_apple_gates(self):
        cp = run(["bash", str(GATES), "list"])
        self.assertEqual(cp.returncode, 0, cp.stderr)
        self.assertIn("apple-test", cp.stdout)
        self.assertIn("apple-ffi", cp.stdout)
        self.assertIn("apple-host", cp.stdout)
        self.assertIn("apple-smoke", cp.stdout)

    @unittest.skipIf(platform.system() == "Darwin", "非 Darwin SKIP 语义只在非 Darwin 可验")
    def test_non_darwin_skip_and_required_fail(self):
        cp = run(["bash", str(GATES), "apple-test"])
        self.assertEqual(cp.returncode, 0, cp.stderr)
        self.assertIn("SKIP apple-test", cp.stdout)
        for arg in ("--required", "--unknown"):
            self.assertNotEqual(run(["bash", str(GATES), "apple-test", arg]).returncode, 0)
        for target in ([], ["ios-device"], ["ios-simulator"], ["macos"]):
            cp = run(["bash", str(GATES), "apple-host", *target])
            self.assertEqual(cp.returncode, 0, cp.stderr)
            self.assertIn("SKIP apple-host", cp.stdout)
            cp = run(["bash", str(GATES), "apple-host", "--required", *target])
            self.assertNotEqual(cp.returncode, 0)
        cp = run(["bash", str(GATES), "apple-ffi"])
        self.assertEqual(cp.returncode, 0, cp.stderr)
        self.assertIn("SKIP apple-ffi", cp.stdout)
        cp = run(["bash", str(GATES), "apple-ffi", "--required"])
        self.assertNotEqual(cp.returncode, 0)
        for target in ("macos", "ios-simulator"):
            cp = run(["bash", str(GATES), "apple-smoke", target])
            self.assertEqual(cp.returncode, 0, cp.stderr)
            self.assertIn("SKIP apple-smoke", cp.stdout)
            cp = run(["bash", str(GATES), "apple-smoke", "--required", target])
            self.assertNotEqual(cp.returncode, 0)
        cp = run(["bash", str(GATES), "apple-smoke", "--required"])
        self.assertNotEqual(cp.returncode, 0)

    def test_darwin_shared_gate_requires_real_library_and_propagates_failures(self):
        with tempfile.TemporaryDirectory(prefix="apple tests ") as tmp:
            root = Path(tmp)
            for name in ("tools", "core", "ui", "bin", "scratch"):
                (root / name).mkdir()
            gates = root / "tools/ci-gates.sh"
            shutil.copyfile(GATES, gates)
            for name, body in {
                "uname": "echo Darwin",
                "cargo": """test "$PWD" = "$ROOT/core"
                    test -d "$TMPDIR" && test "$TMPDIR" != "$ROOT/scratch"
                    echo "cargo $*" >> "$ROOT/calls"
                    if [ "$1" = test ]; then
                        echo 'test result: ok. 1 passed'
                        if [ "$FAIL" = rust ]; then
                            swap=backend::growing_tests::upgrade_applies_pending_position_and_keeps_playing
                            fade=backend::fade_tests::resume_ramp_goes_linearly_from_zero_to_full_over_fade_ms
                            file=crates/ncm-playback/src/lib.rs
                            echo "thread '$swap' (123) panicked at $file:2535:13:"
                            echo '相对位置应该只算了换源之后的, 实测 28ms'
                            echo "thread '$fade' panicked at $file:2945:13:"
                            echo '半程应约 0.5, 实测 0.74(tick 粒度允许宽松 ±0.2)'
                            echo "thread 'other' (123) panicked at $file:999:1:"
                            echo '相对位置应该只算了换源之后的, 实测 999ms'
                            echo "thread '$swap' panicked at $file:2535:13:"
                            echo '相对位置应该只算了换源之后的, 实测 999ms PRIVATE'
                            echo "thread '$fade' panicked at $file:999:1: PRIVATE"
                            exit 1
                        fi
                    elif [ "$FAIL" != library ]; then
                        mkdir -p "$CARGO_TARGET_DIR/debug"
                        echo library > "$CARGO_TARGET_DIR/debug/libncm_ffi.dylib"
                    fi""",
                "flutter": """test "$PWD" = "$ROOT/ui"
                    echo "flutter $*" >> "$ROOT/calls"
                    [ "$1" != test ] || [ "$FAIL" != dart ]""",
            }.items():
                path = root / "bin" / name
                path.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
                path.chmod(0o755)
            for failure in ("rust", "library", "dart", ""):
                (root / "calls").write_text("")
                cp = subprocess.run(
                    ["bash", str(gates), "apple-test", "--required"], cwd=root,
                    capture_output=True, text=True, env={"CI": "1", "ROOT": tmp,
                        "TMPDIR": f"{tmp}/scratch", "FAIL": failure, "PATH": f"{tmp}/bin:/usr/bin:/bin"})
                self.assertEqual(cp.returncode == 0, not failure, cp.stdout + cp.stderr)
                self.assertNotIn("PRIVATE", cp.stdout + cp.stderr)
                self.assertNotRegex(cp.stdout + cp.stderr, r"(line|rel_ms)=999")
                if failure == "rust":
                    for diagnostic in ("P10 line=2535", "P10 rel_ms=28", "fade line=2945", "fade mid=0.74"):
                        self.assertIn(diagnostic, cp.stderr)
                self.assertEqual(list((root / "scratch").iterdir()), [])
                calls = (root / "calls").read_text()
                if failure in ("rust", "library"):
                    self.assertNotIn("flutter", calls)
            self.assertIn("cargo test --locked -p ncm-service -p ncm_ffi -p ncm-playback", calls)
            self.assertIn("cargo build --locked -p ncm_ffi", calls)
            self.assertIn("flutter test --no-pub --exclude-tags network", calls)
            for suite in ("apple_data_dir", "apple_startup_probe", "lyric_source_rust_parity"):
                self.assertIn(f"test/{suite}_test.dart", calls)

    def test_ios_release_preserves_frb_lookups(self):
        cp = run(["ruby", "tools/check-apple-pods.rb"])
        self.assertEqual(cp.returncode, 0, cp.stdout + cp.stderr)
        self.assertEqual(cp.stdout.count("PASS "), 3, cp.stdout)

    def test_each_force_load_target_requires_cpal_frameworks(self):
        with tempfile.TemporaryDirectory(prefix="apple pods ") as tmp:
            root = Path(tmp)
            checker = Path("tools/check-apple-pods.rb")
            ios = Path("ui/rust_builder/ios/rust_lib_minincm.podspec")
            mac = Path("ui/rust_builder/macos/rust_lib_minincm.podspec")
            for path in (checker, ios, mac, Path("ui/ios/Flutter/Release.xcconfig"),
                         Path("ui/rust_builder/cargokit/build_pod.sh"),
                         Path("core/crates/ncm-ffi/Cargo.toml")):
                (root / path).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / path, root / path)

            # Mutate only one evaluated xcconfig: the other consumer still links.
            for path, sdk, flag in (
                (ios, "iphoneos", "-framework AudioToolbox"),
                (ios, "iphoneos", "-framework CoreAudio"),
                (ios, "iphoneos", "-framework AVFAudio"),
                (mac, "macosx", "-framework AudioToolbox"),
                (mac, "macosx", "-weak_framework CoreAudio"),
            ):
                for scope, target in (("pod", "pod"), ("user", "Runner")):
                    with self.subTest(sdk=sdk, target=target, flag=flag):
                        original = (ROOT / path).read_text()
                        (root / path).write_text(original + (
                            f"\nPod::Spec.current.{scope}_target_xcconfig"
                            f".fetch('OTHER_LDFLAGS').sub!('{flag}', '')\n"))
                        cp = run(["ruby", str(root / checker)])
                        (root / path).write_text(original)
                        self.assertNotEqual(cp.returncode, 0, cp.stdout)
                        self.assertIn(f"{sdk}: {target} missing {flag}", cp.stderr)

    def test_gate_contains_three_unsigned_builds_and_link_checks(self):
        text = GATES.read_text()
        for cmd in BUILDS:
            self.assertIn(cmd, text)
        self.assertIn("--no-codesign", text)
        self.assertIn("libncm_ffi.a", text)
        self.assertIn("_frb_get_rust_content_hash", text)
        self.assertIn("xcrun lipo", text)
        self.assertIn("apple_host_verify", text)
        self.assertNotIn("codesign --", text)
        self.assertNotIn("security import", text)

    def test_host_gate_checks_products_from_the_ui_directory(self):
        # Exercise the real gate with a fake Darwin toolchain, not Xcode. Paths
        # contain spaces and Debug builds have the Xcode 16 launcher stub.
        with tempfile.TemporaryDirectory(prefix="apple host ") as tmp:
            root = Path(tmp)
            gates = root / "tools/ci-gates.sh"
            gates.parent.mkdir()
            shutil.copyfile(GATES, gates)
            ui = root / "ui"
            ui.mkdir()
            shutil.copyfile(ROOT / "tools/check-apple-pods.rb", gates.with_name("check-apple-pods.rb"))
            config = Path("ui/ios/Flutter/Release.xcconfig")
            (root / config).parent.mkdir(parents=True)
            shutil.copyfile(ROOT / config, root / config)
            symbols = re.findall(r"-Wl,-u,(_[a-z0-9_]+)", (root / config).read_text())
            tools = root / "bin"
            tools.mkdir()

            def stub(name, body):
                path = tools / name
                path.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
                path.chmod(0o755)
                return path

            stub("uname", "echo Darwin")
            stub("rustup", 'test "$*" = "component add llvm-tools-preview"')
            stub("rustc", 'if [ "$1" = -vV ]; then echo "host: mock"; else echo "$ROOT"; fi')
            nm = stub("llvm-nm", 'test "$1" = --arch=arm64; grep "^_" "$4"')
            rust_bin = root / "lib/rustlib/mock/bin"
            rust_bin.mkdir(parents=True)
            nm.rename(rust_bin / nm.name)
            stub("flutter", 'test "$PWD" = "$ROOT/ui"; echo "flutter $*" >> "$ROOT/calls"')
            stub("xcrun", 'test "$1" = lipo && test -s "$2" && test "$3 $4" = "-verify_arch arm64"')
            stub("plutil", 'awk -v key="$2" \'$1 == key {print $2}\' "$6"')
            for product, exe, suffix in (
                ("ios/Release-iphoneos", "Runner", "ios"),
                ("ios/Debug-iphonesimulator", "Runner", "ios.dev"),
                ("macos/Build/Products/Debug", "MiniNCM", "macos.dev"),
            ):
                products = ui / "build" / product
                archive = products / "rust_lib_minincm/libncm_ffi.a"
                archive.parent.mkdir(parents=True)
                archive.write_text("\n".join(symbols) + "\n")
                app = products / f"{exe}.app"
                if suffix == "macos.dev":
                    app /= "Contents"
                    binary = app / "MacOS" / exe
                else:
                    binary = app / exe
                binary.parent.mkdir(parents=True)
                plist = app / "Info.plist"
                plist.write_text(f"CFBundleExecutable {exe}\n"
                                 f"CFBundleIdentifier io.github.xiaquwan1001.minincm.{suffix}\n")
                image = binary
                if suffix.endswith(".dev"):
                    binary.write_text("stub")
                    image = binary.with_suffix(".debug.dylib")
                shutil.copyfile(archive, image)
                binary.chmod(0o755)

            def gate(*targets):
                return subprocess.run(
                    ["bash", str(gates), "apple-host", "--required", *targets],
                    cwd=root, capture_output=True, text=True,
                    env={"CI": "1", "ROOT": tmp, "PATH": f"{tools}:/usr/bin:/bin"})

            cp = gate()
            self.assertEqual(cp.returncode, 0, cp.stdout + cp.stderr)
            self.assertEqual((root / "calls").read_text().splitlines(), ["flutter pub get", *BUILDS])
            self.assertEqual(cp.stdout.count("PASS apple-host:"), 3)
            # A hash alone (or a stray Debug dylib) cannot prove a Release link.
            runner = ui / "build/ios/Release-iphoneos/Runner.app/Runner"
            shutil.copyfile(runner, runner.with_suffix(".debug.dylib"))
            runner.write_text("_frb_get_rust_content_hash\n")
            cp = gate("ios-device")
            self.assertNotEqual(cp.returncode, 0)
            self.assertIn("_frb_pde_ffi_dispatcher_primary", cp.stderr)
            self.assertIn("_store_dart_post_cobject", cp.stderr)
            # Reject a missing symbol in the linked image even if the archive is good.
            image.write_text("unlinked\n")
            self.assertNotEqual(gate("macos").returncode, 0)
            shutil.copyfile(archive, image)
            plist.write_text(plist.read_text().replace(".dev", ""))
            self.assertNotEqual(gate("macos").returncode, 0)

    @unittest.skipIf(yaml is None, "需要 PyYAML 校验 workflow 语法")
    def test_workflow_syntax_permissions_triggers_and_jobs(self):
        data = yaml.safe_load(WORKFLOW.read_text())
        on = data.get("on", data.get(True))
        self.assertEqual(set(on["push"]["branches"]), {"main", "apple/**"})
        self.assertEqual(set(on["pull_request"]["paths"]), set(on["push"]["paths"]))
        paths = set(on["push"]["paths"])
        for required in (
            "core/**", "ui/lib/**", "ui/integration_test/**", "ui/pubspec.yaml", "ui/pubspec.lock",
            "ui/ios/**", "ui/macos/**", "ui/rust_builder/**", "ui/test/**",
            "tools/ci-gates.sh", "tools/apple-smoke.sh", ".github/workflows/apple.yml",
        ):
            self.assertIn(required, paths)
        self.assertEqual(data["permissions"], {"contents": "read"})
        raw = WORKFLOW.read_text()
        for forbidden in ("secrets.", "write", "codesign --", "notarytool",
                          "APP_STORE_CONNECT", "keychain"):
            self.assertNotIn(forbidden, raw)
        jobs = data["jobs"]
        self.assertEqual(jobs["apple-test"]["runs-on"], "macos-15")
        self.assertIn("bash tools/ci-gates.sh apple-test --required",
                      [s.get("run") for s in jobs["apple-test"]["steps"]])
        ffi_steps = "\n".join(str(s.get("run", "")) for s in jobs["apple-ffi"]["steps"])
        self.assertIn("bash tools/ci-gates.sh apple-ffi --required", ffi_steps)
        expected = {
            "apple-host-ios-device": "ios-device",
            "apple-host-ios-simulator": "ios-simulator",
            "apple-host-macos": "macos",
        }
        for job, target in expected.items():
            self.assertIn(job, jobs)
            self.assertTrue(jobs[job]["runs-on"].startswith("macos-"))
            steps = jobs[job]["steps"]
            runs = "\n".join(str(s.get("run", "")) for s in steps)
            self.assertIn(f"bash tools/ci-gates.sh apple-host --required {target}", runs)
        for job, target in {
            "apple-smoke-macos": "macos",
            "apple-smoke-ios-simulator": "ios-simulator",
        }.items():
            self.assertIn(job, jobs)
            self.assertTrue(jobs[job]["runs-on"].startswith("macos-"))
            runs = "\n".join(str(s.get("run", ""))
                              for s in jobs[job]["steps"])
            self.assertIn(f"bash tools/ci-gates.sh apple-smoke --required {target}", runs)
        for cmd in BUILDS:
            self.assertIn(cmd, GATES.read_text())
        self.assertIn("apple-smoke.sh", GATES.read_text())


if __name__ == "__main__":
    unittest.main()
