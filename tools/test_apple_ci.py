"""Apple CI 门测试。运行: python3 tools/test_apple_ci.py"""

import platform
import subprocess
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
        self.assertIn("apple-ffi", cp.stdout)
        self.assertIn("apple-host", cp.stdout)

    @unittest.skipIf(platform.system() == "Darwin", "非 Darwin SKIP 语义只在非 Darwin 可验")
    def test_non_darwin_skip_and_required_fail(self):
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

    @unittest.skipIf(yaml is None, "需要 PyYAML 校验 workflow 语法")
    def test_workflow_syntax_permissions_triggers_and_jobs(self):
        data = yaml.safe_load(WORKFLOW.read_text())
        on = data.get("on", data.get(True))
        paths = set()
        for event in ("pull_request", "push"):
            self.assertIn(event, on)
            paths.update(on[event]["paths"])
        for required in (
            "core/**", "ui/lib/**", "ui/pubspec.yaml", "ui/pubspec.lock",
            "ui/ios/**", "ui/macos/**", "ui/rust_builder/**",
            "tools/ci-gates.sh", ".github/workflows/apple.yml",
        ):
            self.assertIn(required, paths)
        self.assertEqual(data["permissions"], {"contents": "read"})
        raw = WORKFLOW.read_text()
        for forbidden in ("secrets.", "write", "codesign --", "notarytool",
                          "APP_STORE_CONNECT", "keychain"):
            self.assertNotIn(forbidden, raw)
        jobs = data["jobs"]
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
        for cmd in BUILDS:
            self.assertIn(cmd, GATES.read_text())


if __name__ == "__main__":
    unittest.main()
