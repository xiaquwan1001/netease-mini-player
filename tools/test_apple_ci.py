"""Apple CI 门测试。运行: python3 tools/test_apple_ci.py"""

import fnmatch
import hashlib
import json
import platform
import re
import shutil
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover
    yaml = None

ROOT = Path(__file__).resolve().parent.parent
GATES = ROOT / "tools/ci-gates.sh"
NATIVE = ROOT / "tools/apple-native.sh"
WORKFLOW = ROOT / ".github/workflows/apple.yml"
RELEASE_WORKFLOW = ROOT / ".github/workflows/release.yml"
CI_WORKFLOW = ROOT / ".github/workflows/ci.yml"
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
        for path in (GATES, NATIVE):
            cp = run(["bash", "-n", str(path)])
            self.assertEqual(cp.returncode, 0, cp.stderr)

    def test_list_exposes_apple_gates(self):
        cp = run(["bash", str(GATES), "list"])
        self.assertEqual(cp.returncode, 0, cp.stderr)
        self.assertIn("apple-test", cp.stdout)
        self.assertIn("apple-ffi", cp.stdout)
        self.assertIn("apple-host", cp.stdout)
        self.assertIn("apple-smoke", cp.stdout)
        self.assertIn("apple-native [--required] <ios-simulator|macos>", cp.stdout)

    def test_native_gate_rejects_invalid_targets(self):
        for args in ([], ["--required"], ["--keychain-roundtrip"], ["ios-device"],
                     ["--unknown"], ["macos", "ios-simulator"]):
            cp = run(["bash", str(GATES), "apple-native", *args])
            self.assertEqual(cp.returncode, 2, cp.stdout + cp.stderr)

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
            cp = run(["bash", str(GATES), "apple-native", target])
            self.assertEqual(cp.returncode, 0, cp.stderr)
            self.assertIn("SKIP apple-native", cp.stdout)
            cp = run(["bash", str(GATES), "apple-native", "--required", target])
            self.assertNotEqual(cp.returncode, 0)
            self.assertNotIn("SKIP", cp.stdout)
            cp = run(["bash", str(GATES), "apple-native", "--keychain-roundtrip", target])
            self.assertNotEqual(cp.returncode, 0)
            self.assertNotIn("SKIP", cp.stdout)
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
                        if [ "$FAIL" = rust ]; then echo PRIVATE; exit 1; fi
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
        self.assertIn("--check-host-symbols", text)
        self.assertIn("--check-archive-symbols", text)
        self.assertIn("--check-runner-symbols", text)
        self.assertIn("frb_get_rust_content_hash", (ROOT / "tools/check-apple-pods.rb").read_text())
        self.assertIn("xcrun lipo", text)
        self.assertIn("apple_host_verify", text)
        self.assertNotIn("codesign --", text)
        self.assertNotIn("security import", text)

    def test_apple_keychain_macos_uses_file_based_login_keychain(self):
        # 2026-12-30 凭据存储策略: macOS 写路径走 legacy 文件型 login keychain
        # (无 SecAccessControl / DP keychain 选项)，iOS 保留 DP Keychain 分支。
        source = (ROOT / "core/crates/ncm-service/src/identity/credential_apple.rs").read_text()
        mac_attr = source.index('#[cfg(target_os = "macos")]')
        ios_attr = source.index('#[cfg(not(target_os = "macos"))]', mac_attr)
        macos_branch = source[mac_attr:ios_attr]
        self.assertIn("fn put_bytes", macos_branch)
        self.assertIn("security_framework::passwords::set_generic_password(", macos_branch)
        for forbidden in (
            "SecAccessControl",
            "set_access_control",
            "set_generic_password_options",
            "kSecUseDataProtectionKeychain",
        ):
            self.assertNotIn(forbidden, macos_branch)
        ios_branch = source[ios_attr:source.index("impl CredentialStore", ios_attr)]
        self.assertIn("set_generic_password_options", ios_branch)
        self.assertIn("SecAccessControl::create_with_protection", ios_branch)
        self.assertNotIn("set_generic_password(", ios_branch)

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
            audio_symbols = ["_minincm_apple_audio_register_ios_session_activator",
                             "_minincm_apple_audio_output_generation",
                             "_minincm_apple_audio_post_output_event"]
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
                with archive.open("a") as lib:
                    for symbol in audio_symbols:
                        print(symbol, file=lib)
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
            runner = ui / "build/ios/Release-iphoneos/Runner.app/Runner"
            # The FRB entries are still present. Even a trailing test-only export is fatal.
            for target, artifact in (("ios-device", runner), ("macos", image), ("macos", archive)):
                with self.subTest(target=target, artifact=artifact.name):
                    original = artifact.read_bytes()
                    artifact.write_bytes(original + b"_minincm_apple_keychain_self_test\n")
                    cp = gate(target)
                    self.assertNotEqual(cp.returncode, 0)
                    self.assertIn("unexpected RunnerTests export", cp.stderr)
                    artifact.write_bytes(original)
            for symbol in audio_symbols:
                with self.subTest(missing=symbol):
                    original = archive.read_text()
                    archive.write_text(original.replace(symbol, symbol + "_other"))
                    cp = gate("macos")
                    self.assertNotEqual(cp.returncode, 0)
                    self.assertIn(symbol, cp.stderr)
                    archive.write_text(original)
            # A hash alone (or a stray Debug dylib) cannot prove a Release link.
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

    def _release_gate_fixture(self):
        tmp = tempfile.TemporaryDirectory(prefix="apple release ")
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        for rel in ("tools/ci-gates.sh", "ui/pubspec.yaml", "ui/lib/src/app_meta.dart"):
            dest = root / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / rel, dest)
        version = re.search(r"^version: ([0-9.]+)\+", (ROOT / "ui/pubspec.yaml").read_text(), re.M).group(1)
        return root, version

    def _run_release_gate(self, root, *args):
        return subprocess.run(
            ["bash", str(root / "tools/ci-gates.sh"), "apple-release-gate", *args],
            cwd=root, capture_output=True, text=True,
            env={"PATH": "/usr/bin:/bin", "CI": "1", "HOME": "/tmp"})

    def test_apple_release_gate_defaults_to_deny_per_platform(self):
        root, version = self._release_gate_fixture()
        sha = "a" * 40
        common = ["--tag", f"v{version}", "--sha", sha, "--approved-sha", sha]
        before = sorted(str(p.relative_to(root)) for p in root.rglob("*"))
        # 显式证据通过只代表 readiness；另一端未就绪不影响本端。
        for platform in ("ios", "macos"):
            with self.subTest(platform=platform):
                cp = self._run_release_gate(
                    root, "--platform", platform, *common,
                    f"--env-authorized-{platform}", "1",
                    f"--m3-{platform}", "pass",
                    f"--credentials-{platform}", "present")
                self.assertEqual(cp.returncode, 0, cp.stdout + cp.stderr)
                self.assertIn(f"ALLOW apple-release readiness: {platform}", cp.stdout)
                self.assertIn("no build/sign/upload", cp.stdout)
        # 默认（缺授权/M3/凭据）与每项缺失都固定原因拒绝。
        cases = [
            ("stale-sha", ["--approved-sha", "b" * 40], "sha-mismatch"),
            ("malformed-sha", ["--sha", "abc", "--approved-sha", "abc"], "sha-mismatch"),
            ("version-mismatch", ["--tag", "v999.999.999"], "version-mismatch"),
            ("no-env-auth", ["--env-authorized-ios", "0"], "no-environment-authorization"),
            ("no-m3", ["--m3-ios", "missing"], "m3-missing"),
            ("missing-credentials", ["--credentials-ios", "missing"], "credentials-missing"),
        ]
        base_evidence = [
            "--env-authorized-ios", "1", "--m3-ios", "pass",
            "--credentials-ios", "present",
        ]
        for name, extra, reason in cases:
            with self.subTest(case=name):
                cp = self._run_release_gate(root, "--platform", "ios", *common, *base_evidence, *extra)
                self.assertNotEqual(cp.returncode, 0, cp.stdout + cp.stderr)
                expected = reason if reason in ("sha-mismatch", "version-mismatch") else f"ios {reason}"
                self.assertIn(f"DENY apple-release: {expected}", cp.stdout)
        cp = self._run_release_gate(root, "--platform", "ios", *common)
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("DENY apple-release: ios no-environment-authorization", cp.stdout)
        # --platform all 需要两端都满足；只缺一端仍拒绝整体，但不会伪造另一端的通过。
        cp = self._run_release_gate(
            root, "--platform", "all", *common,
            "--env-authorized-ios", "1", "--m3-ios", "pass", "--credentials-ios", "present",
            "--env-authorized-macos", "1", "--m3-macos", "missing", "--credentials-macos", "present")
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("ALLOW apple-release readiness: ios", cp.stdout)
        self.assertIn("DENY apple-release: macos m3-missing", cp.stdout)
        # 纯判定门不产生任何文件/可分发物。
        after = sorted(str(p.relative_to(root)) for p in root.rglob("*"))
        self.assertEqual(before, after)
        self.assertFalse((root / "dist").exists())

    @unittest.skipIf(yaml is None, "需要 PyYAML 校验 workflow 语法")
    def test_release_workflow_is_three_platform_only_without_apple(self):
        data = yaml.safe_load(RELEASE_WORKFLOW.read_text())
        on = data.get("on", data.get(True))
        self.assertEqual(set(on), {"push", "workflow_dispatch"})
        self.assertNotIn("pull_request", on)
        self.assertEqual(set(on["push"]), {"tags"})
        self.assertEqual(on["push"]["tags"], ["v*"])
        jobs = data["jobs"]
        self.assertEqual(set(jobs), {
            "verify-rust", "verify-flutter", "verify-android",
            "build-android", "build-linux-x64", "build-linux-arm64",
            "build-windows", "publish",
        })
        for name, job in jobs.items():
            self.assertNotRegex(name.lower(), r"apple|ios|macos")
            self.assertNotIn("environment", job, name)
        self.assertEqual(set(jobs["publish"]["needs"]), {
            "build-android", "build-linux-x64", "build-windows", "build-linux-arm64",
        })
        self.assertEqual(jobs["publish"].get("if"), "startsWith(github.ref, 'refs/tags/')")
        publish_step = next(
            step for step in jobs["publish"]["steps"]
            if str(step.get("uses", "")).startswith("softprops/action-gh-release"))
        patterns = [line.strip() for line in publish_step["with"]["files"].splitlines() if line.strip()]
        self.assertEqual(set(patterns), {
            "dist/*.apk", "dist/*.tar.gz", "dist/*.deb", "dist/*.AppImage",
            "dist/*.zip", "dist/*.exe", "dist/SHA256SUMS.txt",
        })
        raw = RELEASE_WORKFLOW.read_text().lower()
        for forbidden in (
            "flutter build ios", "flutter build macos", "xcodebuild", "codesign",
            "notarytool", "app_store_connect", "testflight", "altool",
            "apple-ffi", "apple-host", "apple-test", "apple-native",
            "apple-smoke", "apple-release",
        ):
            self.assertNotIn(forbidden, raw)
        for ext in (".ipa", ".dmg", ".pkg"):
            self.assertFalse(any(fnmatch.fnmatch("dist/MiniNCM-1.2.3-ios" + ext, p) for p in patterns), ext)

    @unittest.skipIf(yaml is None, "需要 PyYAML 校验 workflow 语法")
    def test_ordinary_branch_and_pr_have_no_signing_or_release_permission(self):
        apple = yaml.safe_load(WORKFLOW.read_text())
        on = apple.get("on", apple.get(True))
        self.assertEqual(set(on), {"push", "pull_request", "workflow_dispatch"})
        self.assertEqual(on["push"]["branches"], ["main", "apple/**"])
        self.assertIn("pull_request", on)
        self.assertNotIn("pull_request_target", on)
        self.assertEqual(apple["permissions"], {"contents": "read"})
        raw = WORKFLOW.read_text()
        for forbidden in (
            "secrets.", "write", "codesign --", "notarytool", "APP_STORE_CONNECT",
            "environment:", "upload-artifact", "action-gh-release", "exportArchive",
            "xcodebuild archive",
        ):
            self.assertNotIn(forbidden, raw)
        for name, job in apple["jobs"].items():
            self.assertNotIn("permissions", job, name)
            self.assertNotIn("environment", job, name)
        # 普通 PR/push 的另一条主 CI 也不带签名/发布凭据；发布 workflow 不监听 PR/分支。
        ci_raw = CI_WORKFLOW.read_text()
        for forbidden in ("secrets.", "codesign", "notarytool", "APP_STORE_CONNECT", "action-gh-release"):
            self.assertNotIn(forbidden, ci_raw)
        release = yaml.safe_load(RELEASE_WORKFLOW.read_text())
        release_on = release.get("on", release.get(True))
        self.assertNotIn("pull_request", release_on)
        self.assertNotIn("branches", release_on["push"])

    @unittest.skipIf(yaml is None, "需要 PyYAML 校验 workflow 语法")
    def test_personal_ipa_is_manual_and_only_downloadable_in_forks(self):
        raw = (WORKFLOW.parent / "ios-personal.yml").read_text()
        data = yaml.safe_load(raw)
        self.assertEqual(data.get("on", data.get(True)), {"workflow_dispatch": None})
        self.assertEqual(data["permissions"], {"contents": "read"})
        self.assertEqual(set(data["jobs"]), {"ios-device"})
        job = data["jobs"]["ios-device"]
        self.assertNotIn("permissions", job)
        for forbidden in ("secrets.", "environment:", "write", "codesign ", "action-gh-release"):
            self.assertNotIn(forbidden, raw.lower())
        steps = job["steps"]
        self.assertFalse(steps[0]["with"]["persist-credentials"])
        self.assertEqual(steps[-3]["run"], "bash tools/ci-gates.sh apple-host --required ios-device")
        upload = steps[-1]
        self.assertEqual(raw.count("actions/upload-artifact@"), 1)
        self.assertTrue(upload["uses"].startswith("actions/upload-artifact@"))
        self.assertEqual(upload["if"], "github.event.repository.fork == true")
        self.assertEqual(upload["with"]["path"], "${{ runner.temp }}/MiniNCM-unsigned.ipa")

        # Exercise the actual packaging commands without a Mac or a signing identity.
        with tempfile.TemporaryDirectory(prefix="personal ipa ") as tmp:
            root = Path(tmp)
            app = root / "ui/build/ios/Release-iphoneos/Runner.app"
            app.mkdir(parents=True)
            (app / "Runner").write_bytes(b"device")
            (app / "Runner").chmod(0o755)
            (app.parent / "Runner.app.dSYM").touch()
            output = root / "runner temp"
            output.mkdir()
            summary = output / "summary"
            ipa = output / "MiniNCM-unsigned.ipa"

            def package():
                return subprocess.run(["bash", "-c", steps[-2]["run"]], cwd=root,
                                      env={"PATH": "/usr/bin:/bin", "RUNNER_TEMP": str(output),
                                           "GITHUB_STEP_SUMMARY": str(summary)},
                                      capture_output=True, text=True)

            for marker in (app / "embedded.mobileprovision", app / "_CodeSignature"):
                marker.touch()
                self.assertNotEqual(package().returncode, 0)
                self.assertFalse(ipa.exists())
                marker.unlink()
            cp = package()
            self.assertEqual(cp.returncode, 0, cp.stderr)
            self.assertIn(hashlib.sha256(ipa.read_bytes()).hexdigest(), summary.read_text())
            with zipfile.ZipFile(ipa) as archive:
                files = [i for i in archive.infolist() if not i.is_dir()]
                self.assertEqual([i.filename for i in files], ["Payload/Runner.app/Runner"])
                self.assertTrue((files[0].external_attr >> 16) & 0o100)

    def test_negative_apple_release_paths_leave_three_platform_assets_publishable(self):
        root, version = self._release_gate_fixture()
        sha = "a" * 40
        common = ["--tag", f"v{version}", "--sha", sha, "--approved-sha", sha]
        data = yaml.safe_load(RELEASE_WORKFLOW.read_text()) if yaml else None
        if data is None:
            self.skipTest("需要 PyYAML 校验 workflow 语法")
        publish_step = next(
            step for step in data["jobs"]["publish"]["steps"]
            if str(step.get("uses", "")).startswith("softprops/action-gh-release"))
        patterns = [line.strip() for line in publish_step["with"]["files"].splitlines() if line.strip()]
        three_platform_assets = [
            f"MiniNCM-{version}-android-arm64.apk",
            f"MiniNCM-{version}-linux-x64.tar.gz",
            f"MiniNCM-{version}-linux-x64.deb",
            f"MiniNCM-{version}-linux-x64.AppImage",
            f"MiniNCM-{version}-linux-arm64.tar.gz",
            f"MiniNCM-{version}-linux-arm64.deb",
            f"MiniNCM-{version}-windows-x64.zip",
            f"MiniNCM-{version}-windows-x64-setup.exe",
            "SHA256SUMS.txt",
        ]
        staged = [f"dist/{name}" for name in three_platform_assets]
        published = [p for p in staged if any(fnmatch.fnmatch(p, pat) for pat in patterns)]
        self.assertEqual(published, staged)
        # 同一组负例下 Apple 门均拒绝，且拒绝路径不写 dist/、不产可分发物。
        negatives = [
            ("expired-sha", ["--approved-sha", "b" * 40], "sha-mismatch"),
            ("version-mismatch", ["--tag", "v999.999.999"], "version-mismatch"),
            ("no-environment-authorization", ["--env-authorized-ios", "0"],
             "no-environment-authorization"),
            ("no-m3", ["--m3-ios", "missing"], "m3-missing"),
            ("missing-credentials", ["--credentials-ios", "missing"], "credentials-missing"),
        ]
        for name, extra, reason in negatives:
            with self.subTest(case=name):
                cp = self._run_release_gate(
                    root, "--platform", "ios", *common,
                    "--env-authorized-ios", "1", "--m3-ios", "pass",
                    "--credentials-ios", "present", *extra)
                self.assertNotEqual(cp.returncode, 0, cp.stdout + cp.stderr)
                expected = reason if reason in ("sha-mismatch", "version-mismatch") else f"ios {reason}"
                self.assertIn(f"DENY apple-release: {expected}", cp.stdout)
                self.assertFalse((root / "dist").exists())
                # 原三端产物仍在 release.yml 白名单内，可照常发布。
                self.assertEqual(
                    [p for p in staged if any(fnmatch.fnmatch(p, pat) for pat in patterns)],
                    staged)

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
            "tools/ci-gates.sh", "tools/apple-smoke.sh", "tools/apple-native*.sh",
            "tools/test_apple_ci.py", ".github/workflows/apple.yml",
        ):
            self.assertIn(required, paths)
        self.assertEqual(data["permissions"], {"contents": "read"})
        raw = WORKFLOW.read_text()
        for forbidden in ("secrets.", "write", "codesign --", "notarytool",
                          "APP_STORE_CONNECT", "keychain"):
            self.assertNotIn(forbidden, raw)
        jobs = data["jobs"]
        self.assertEqual(len(jobs), 7)
        self.assertNotIn("continue-on-error", raw)
        self.assertEqual(raw.count("bash tools/ci-gates.sh apple-native --required"), 2)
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
            if target != "ios-device":
                self.assertIn(f"bash tools/ci-gates.sh apple-native --required {target}",
                              [step.get("run") for step in steps])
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


class NativeGateTest(unittest.TestCase):
    """Fake Darwin; only the two Swift source files and the gate are real."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="apple native ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for name in ("tools", "bin", "scratch", "ui"):
            (self.root / name).mkdir()
        for path in (GATES, NATIVE):
            shutil.copyfile(path, self.root / "tools" / path.name)
        self.stub("uname", "echo Darwin")
        self.stub("flutter", '''
            echo PRIVATE >&2
            test "$PWD" = "$ROOT/ui"
            echo "flutter $*" >> "$ROOT/calls"
            test "$FAIL" != flutter
            if [ "$2" = macos ]; then
                mkdir -p macos/Flutter/ephemeral
                for list in FlutterInputs FlutterOutputs; do
                    echo original > "macos/Flutter/ephemeral/$list.xcfilelist"
                done
            fi
        ''')
        self.stub("xcrun", '''
            echo PRIVATE >&2
            echo "$*" >> "$ROOT/calls"
            case "$1" in
              --sdk)
                test "$FAIL" != sdk
                if [ "$3" = --show-sdk-path ]; then echo "$ROOT"; else echo 18.5; fi ;;
              simctl)
                case "$2" in
                  list) cat "$ROOT/devices" ;;
                  create) echo "$SIM" ;;
                  delete) test "$3" = "$SIM"; test "$FAIL" != delete ;;
                  *) exit 2 ;;
                esac ;;
              xcodebuild)
                test "$2" = test
                test -z "${CARGO_ENCODED_RUSTFLAGS:-}"
                while [ "$#" -gt 0 ]; do
                  case "$1" in
                    -derivedDataPath) products="$2/Build/Products" ;;
                    -sdk) sdk=$2 ;;
                    -resultBundlePath) result=$2 ;;
                    FLUTTER_TARGET=*) entry=${1#*=} ;;
                  esac
                  shift
                done
                test "$(cat "$entry")" = 'void main() {}'
                if [ "$sdk" = macosx ]; then
                    for list in FlutterInputs FlutterOutputs; do
                        echo "$entry" > "macos/Flutter/ephemeral/$list.xcfilelist"
                    done
                fi
                if [ "$sdk" = iphonesimulator ]; then
                    host="$products/Debug-iphonesimulator/Runner.app/Runner"
                else
                    host="$products/Debug/MiniNCM.app/Contents/MacOS/MiniNCM"
                fi
                mkdir -p "$(dirname "$host")"
                echo stub > "$host"
                if [ "$sdk" = macosx ]; then host="$host.debug.dylib"; fi
                if [ "$FAIL" = missing_symbol ]; then
                    echo '0000 T _minincm_apple_keychain_self_test_other' > "$host"
                else
                    echo '0000 T _minincm_apple_keychain_self_test' > "$host"
                fi
                test ! -e "$result"
                mkdir "$result"
                echo 'Executed 99 tests, with 0 failures'
                echo '** TEST SUCCEEDED **'
                if [ -f "$ROOT/diagnostic" ]; then cat "$ROOT/diagnostic"; fi
                test "$FAIL" != build
                test "$FAIL" != compile ;;
              nm)
                test "$2 $3 $4" = '-arch arm64 -gU'
                cat "$5"
                test "$FAIL" != nm ;;
              xcresulttool)
                test "$2 $3" = 'get test-results'
                test "$5" = --path && test -d "$6"
                cat "$ROOT/$4.json"
                test "$FAIL" != compile
                test "$FAIL" != "$4" ;;
              *) exit 2 ;;
            esac
        ''')
        self.sim = "00000000-0000-0000-0000-000000000001"
        (self.root / "devices").write_text(json.dumps({"devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [
                {"deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16"}],
        }}))

    def stub(self, name, body):
        path = self.root / "bin" / name
        path.write_text("#!/bin/bash\nset -eu\n" + body)
        path.chmod(0o755)

    def fixture(self, target, keychain=False):
        self.target = target
        rel = Path("ui", target.split("-")[0], "RunnerTests/RunnerTests.swift")
        self.source = self.root / rel
        self.source.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / rel, self.source)
        methods = re.findall(r"@Test func (\w+)\(", self.source.read_text())
        self.cases = [{"nodeType": "Test Case", "name": name + "()", "result": "Passed",
                       "nodeIdentifier": f"RunnerTests/{name}()"} for name in methods]
        self.suite = {"nodeType": "Test Suite", "name": "RunnerTests", "children": self.cases}
        self.bundle = {"nodeType": "Unit test bundle", "name": "RunnerTests", "children": [self.suite]}
        self.tree = {"testNodes": [{"nodeType": "Test Plan", "name": "Runner", "children": [self.bundle]}]}
        self.keychain_source = self.root / rel.with_name("KeychainTests.swift")
        shutil.copyfile(ROOT / rel.with_name("KeychainTests.swift"), self.keychain_source)
        names = re.findall(r"@Test func (\w+)\(", self.keychain_source.read_text())
        self.assertIn("isolatedKeychainSelfTestSucceeds", names)
        total = len(methods)
        if keychain:
            self.bundle["children"].append({
                "nodeType": "Test Suite", "name": "KeychainTests",
                "children": [{"nodeType": "Test Case", "name": name + "()", "result": "Passed"}
                             for name in names],
            })
            total += len(names)
        self.summary = {"result": "Passed", "passedTests": total, "totalTestCount": total,
                        "skippedTests": 0, "failedTests": 0}

    def gate(self, *, fail="", success=False, keychain=False):
        calls = self.root / "calls"
        calls.write_text("")
        (self.root / "tests.json").write_text(json.dumps(self.tree))
        (self.root / "summary.json").write_text(json.dumps(self.summary))
        extra = ["--keychain-roundtrip"] if keychain else []
        cp = subprocess.run(
            ["bash", "tools/ci-gates.sh", "apple-native", "--required", *extra, self.target],
            cwd=self.root, capture_output=True, text=True,
            env={"CI": "1", "ROOT": str(self.root), "TMPDIR": str(self.root / "scratch"),
                 "FAIL": fail, "SIM": self.sim, "CARGO_ENCODED_RUSTFLAGS": "conflict",
                 "PATH": f"{self.root}/bin:/usr/bin:/bin"})
        output = cp.stdout + cp.stderr
        for private in ("PRIVATE", self.sim, str(self.root), "Executed 99", "TEST SUCCEEDED"):
            self.assertNotIn(private, output)
        self.assertEqual(cp.returncode == 0, success, output)
        self.assertEqual("PASS apple-native" in output, success, output)
        self.assertEqual(list((self.root / "scratch").iterdir()), [])
        self.assertEqual(list((self.root / "ui").glob(".apple-native.*")), [])
        for path in (self.root / "ui/macos/Flutter/ephemeral").glob("*.xcfilelist"):
            self.assertEqual(path.read_text().strip(), "original")
        self.calls = calls.read_text()
        if "simctl create" in self.calls:
            self.assertIn(f"simctl delete {self.sim}", self.calls)
        return output

    def test_real_methods_in_both_unsigned_hosted_suites(self):
        for target, build, sdk, minimum in (
            ("ios-simulator", "ios --simulator", "iphonesimulator", 5),
            ("macos", "macos", "macosx", 4),
        ):
            with self.subTest(target=target):
                self.fixture(target)
                self.assertGreaterEqual(len(self.cases), minimum)
                output = self.gate(success=True)
                self.assertIn(f"{target} RunnerTests ({self.summary['passedTests']} passed)", output)
                self.assertNotIn("KeychainTests passed", output)
                self.assertIn("host-only", output)
                self.assertIn("system Keychain NOT verified", output)
                self.assertIn("not D2/C2 acceptance", output)
                self.assertIn("KeychainTests skipped", output)
                self.assertIn("isolated test export linked", output)
                self.assertIn("-skip-testing:RunnerTests/KeychainTests", self.calls)
                self.assertIn("RUSTFLAGS=--cfg=minincm_apple_keychain_tests", self.calls)
                self.assertIn(f"flutter build {build} --debug --config-only", self.calls)
                self.assertIn(f"--sdk {sdk} --show-sdk-path", self.calls)
                self.assertIn(f"-workspace {target.split('-')[0]}/Runner.xcworkspace", self.calls)
                for arg in ("-scheme Runner", "-configuration Debug", "-only-testing:RunnerTests",
                            "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "-sdk " + sdk):
                    self.assertIn(arg, self.calls)
                if target == "ios-simulator":
                    self.assertIn(f"-destination platform=iOS Simulator,id={self.sim}", self.calls)
                else:
                    self.assertIn("-destination platform=macOS", self.calls)
                    self.assertNotIn("simctl", self.calls)

    def test_both_platforms_require_the_keychain_case_in_its_own_suite(self):
        for target in ("ios-simulator", "macos"):
            with self.subTest(target=target):
                self.fixture(target, keychain=True)
                output = self.gate(keychain=True, success=True)
                self.assertIn("KeychainTests passed", output)
                self.assertNotIn("host-only", output)
                self.assertNotIn("-skip-testing", self.calls)
                self.assertIn("RUSTFLAGS=--cfg=minincm_apple_keychain_tests", self.calls)
                keychain = self.bundle["children"][-1]
                keychain["name"] = "OtherTests"
                self.gate(keychain=True)
                keychain["name"] = "KeychainTests"
                keychain["children"][0]["name"] = "unrelated()"
                self.gate(keychain=True)
                self.bundle["children"].pop()
                self.summary.update(passedTests=len(self.cases), totalTestCount=len(self.cases))
                self.gate(keychain=True)

    def test_ordinary_gate_rejects_keychain_fake_green_and_missing_swift_case(self):
        for target in ("ios-simulator", "macos"):
            with self.subTest(target=target, case="keychain-passed-in-ordinary"):
                # 普通无签名门遇到 KeychainTests 实际通过（越界/假绿）必须拒绝。
                self.fixture(target, keychain=True)
                self.gate()
            with self.subTest(target=target, case="missing-keychain-source"):
                self.fixture(target)
                self.keychain_source.unlink()
                self.gate()
            with self.subTest(target=target, case="empty-keychain-source"):
                self.fixture(target)
                self.keychain_source.write_text("struct KeychainTests {}\n")
                self.gate()
            with self.subTest(target=target, case="renamed-keychain-case"):
                self.fixture(target)
                self.keychain_source.write_text(self.keychain_source.read_text().replace(
                    "isolatedKeychainSelfTestSucceeds", "renamedKeychainCase"))
                self.gate()
            with self.subTest(target=target, case="missing-abi-symbol-string"):
                self.fixture(target)
                self.keychain_source.write_text(self.keychain_source.read_text().replace(
                    "minincm_apple_keychain_self_test", "missing_self_test_symbol"))
                self.gate()

    def test_keychain_roundtrip_opt_in_rejects_missing_symbol_nonzero_and_bad_suite(self):
        for target in ("ios-simulator", "macos"):
            with self.subTest(target=target, case="missing-host-symbol"):
                self.fixture(target, keychain=True)
                self.gate(keychain=True, fail="missing_symbol")
            with self.subTest(target=target, case="ordinary-run-cannot-satisfy-opt-in"):
                self.fixture(target)
                self.gate(keychain=True)
            with self.subTest(target=target, case="missing-keychain-case"):
                self.fixture(target, keychain=True)
                self.bundle["children"][-1]["children"][0]["name"] = "unrelated()"
                self.gate(keychain=True)
            with self.subTest(target=target, case="mismatched-suite"):
                self.fixture(target, keychain=True)
                self.bundle["children"][-1]["name"] = "OtherTests"
                self.gate(keychain=True)
            with self.subTest(target=target, case="case-in-wrong-suite"):
                self.fixture(target, keychain=True)
                moved = self.bundle["children"].pop()["children"][0]
                self.suite["children"].append(moved)
                self.gate(keychain=True)
            for message, phase in (
                ("minincm_apple_keychain_self_test failed with status 11", "keychain-probe-denied"),
                ("minincm_apple_keychain_self_test failed with status 31", "keychain-write-denied"),
                ("minincm_apple_keychain_self_test failed with status 1", "keychain-panic"),
                ("isolatedKeychainSelfTestSucceeds", "keychain-case"),
            ):
                with self.subTest(target=target, message=message):
                    self.fixture(target, keychain=True)
                    self.summary.update(
                        failedTests=1,
                        testFailures=[{"failureText": message + " PRIVATE"}])
                    self.assertIn("phase=" + phase, self.gate(keychain=True, fail="build"))

    def test_missing_sdk_runtime_and_failed_commands_are_fatal(self):
        self.fixture("ios-simulator")
        for stage in ("sdk", "flutter", "build", "summary", "tests", "delete"):
            with self.subTest(stage=stage):
                self.gate(fail=stage)
        (self.root / "devices").write_text('{"devices": {}}')
        self.gate()
        self.assertNotIn("xcodebuild", self.calls)

    def test_failed_hosted_run_reports_only_fixed_stage(self):
        self.fixture("ios-simulator")
        for message, stage in (
            ("missing minincm_apple_keychain_self_test", "keychain-symbol"),
            ("minincm_apple_keychain_self_test failed with status 1", "keychain-panic"),
            ("minincm_apple_keychain_self_test failed with status 11", "keychain-probe-denied"),
            ("minincm_apple_keychain_self_test failed with status 30", "keychain-write"),
            ("minincm_apple_keychain_self_test failed with status 52", "keychain-reopen-mismatch"),
            ("minincm_apple_keychain_self_test failed with status 61", "keychain-delete-denied"),
            ("minincm_apple_keychain_self_test failed with status 72", "keychain-verify-mismatch"),
            ("minincm_apple_keychain_self_test failed with status 11111", "keychain-roundtrip"),
            ("isolatedKeychainSelfTestSucceeds", "keychain-case"),
            ("other", "native-case"),
        ):
            self.summary.update(failedTests=1, testFailures=[{"failureText": message + " PRIVATE"}])
            self.assertIn("phase=" + stage, self.gate(fail="build"))

    def test_failed_native_case_only_reports_known_methods_and_source_locations(self):
        self.fixture("ios-simulator")
        share = self.source.with_name("ImageShareTests.swift")
        share.write_text("@MainActor func testExample() {\n    XCTAssertTrue(false)\n}\n")
        valid = self.cases[0]["nodeIdentifier"]
        self.summary.update(failedTests=3, testFailures=[
            {"testIdentifierString": valid, "failureText": "PRIVATE"},
            {"testIdentifierString": "ImageShareTests/testExample", "device": "PRIVATE"},
            {"testIdentifierString": "ImageShareTests/testPRIVATE()"},
            {"testIdentifierString": valid + "\nPRIVATE"},
        ])
        (self.root / "diagnostic").write_text(
            "/PRIVATE/RunnerTests/ImageShareTests.swift:2: error: PRIVATE\n"
            "/PRIVATE/RunnerTests/ImageShareTests.swift:999:1: error: PRIVATE\n"
            "/PRIVATE/RunnerTests/PRIVATETests.swift:1: error: PRIVATE\n")
        output = self.gate(fail="build")
        self.assertIn("phase=native-case, tests=", output)
        self.assertIn(valid.removesuffix("()"), output)
        self.assertIn("ImageShareTests/testExample", output)
        self.assertIn("ImageShareTests.swift:2", output)
        self.assertNotIn(":999", output)

    def test_failed_compile_only_reports_checked_in_test_source_locations(self):
        for target in ("ios-simulator", "macos"):
            with self.subTest(target=target):
                self.fixture(target)
                (self.root / "diagnostic").write_text(
                    "/PRIVATE/RunnerTests/RunnerTests.swift:2:4: error: PRIVATE\n"
                    "/PRIVATE/RunnerTests/RUNKNOWN.swift:2:4: error: PRIVATE\n"
                    "/PRIVATE/RunnerTests/RunnerTests.swift:999:1: error: PRIVATE\n")
                output = self.gate(fail="compile")
                self.assertIn("phase=swift-compile, tests=RunnerTests.swift:2:4", output)
                self.assertNotIn("RUNKNOWN", output)
                self.assertNotIn(":999", output)

    def test_test_export_required_in_linked_image_not_just_archive(self):
        for target in ("macos", "ios-simulator"):
            for stage in ("missing_symbol", "nm"):
                with self.subTest(target=target, stage=stage):
                    self.fixture(target)
                    self.gate(fail=stage)
                    self.assertNotIn("xcresulttool", self.calls)

    def test_template_or_absent_source_cannot_pass_even_with_good_results(self):
        self.fixture("macos")
        self.source.write_text("struct RunnerTests { @Test func getPlatformVersionSucceeds() {} }")
        self.gate()
        self.source.write_text("struct RunnerTests {\n" + "".join(
            f"  @Test func {case['name']} {{}}\n" for case in self.cases) + "}\n")
        self.gate()
        self.source.unlink()
        self.gate()

    def test_counts_alone_or_an_unrelated_suite_do_not_prove_execution(self):
        self.fixture("macos")
        self.bundle["name"] = "OtherTests"
        self.gate()
        self.fixture("macos")
        self.suite["name"] = "OtherTests"
        self.gate()
        self.fixture("macos")
        self.cases[-1] = self.cases[0]
        self.gate()
        self.cases.clear()
        self.gate()
        self.tree = {}
        self.gate()

    def test_empty_skipped_and_failed_results_override_success_banners(self):
        for status in ("Skipped", "Failed", "Unknown"):
            with self.subTest(status=status):
                self.fixture("ios-simulator")
                self.cases[0]["result"] = status
                self.gate()
        self.fixture("macos")
        self.summary.update(passedTests=0, skippedTests=len(self.cases))
        self.gate()
        self.summary.update(skippedTests=0, totalTestCount=0)
        self.gate()
        self.fixture("macos")
        self.summary.update(result="Failed", failedTests=1)
        self.gate()
        self.fixture("macos")
        self.summary.update(totalTestCount=99, passedTests=99)
        self.gate()
        self.summary.update(totalTestCount="PRIVATE", passedTests="PRIVATE")
        self.gate()


if __name__ == "__main__":
    unittest.main()
