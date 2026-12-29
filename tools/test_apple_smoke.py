"""Apple 启动/目录重启探针的离线夹具测试。运行: python3 tools/test_apple_smoke.py

不接触 Darwin/真机/账号/网络: 用假 flutter/xcrun/probe 驱动 tools/apple-smoke.sh,
覆盖基本正例(两端)、未完成初始化、路径错误、超时非零退出, 以及不泄漏路径/标识.
"""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SMOKE = ROOT / "tools/apple-smoke.sh"

FAKE_PROBE = r"""#!/bin/bash
set -u
phase=${APPLE_SMOKE_PHASE:-}
mode=${FAKE_PROBE_MODE:-pass}
case "$mode" in
  pass|stale|conflict)
    test -n "$APPLE_SMOKE_RUN" || exit 3
    if [ "$phase" = first ]; then
      echo "$APPLE_SMOKE_RUN" > "$FAKE_ROOT/run"
    else
      grep -Fxq "$APPLE_SMOKE_RUN" "$FAKE_ROOT/run" || exit 4
      if [ "$mode" = stale ]; then phase=first; fi
    fi
    if [ "$mode" = conflict ]; then echo "APPLE_SMOKE_STAGE rust_init FAIL mismatch"; fi
    echo "APPLE_SMOKE_STAGE data_dir PASS"
    echo "APPLE_SMOKE_STAGE sandbox_write PASS"
    echo "APPLE_SMOKE_STAGE rust_lib_init PASS"
    echo "APPLE_SMOKE_STAGE frb_hash PASS"
    echo "APPLE_SMOKE_STAGE ffi_ping PASS"
    echo "APPLE_SMOKE_STAGE rust_init PASS"
    if [ "$phase" = first ]; then
      echo "APPLE_SMOKE_STAGE device_identity_first_launch PASS"
    else
      echo "APPLE_SMOKE_STAGE device_identity_reused PASS"
    fi
    echo "APPLE_SMOKE_RESULT PASS phase=$phase"
    ;;
  incomplete)
    echo "APPLE_SMOKE_STAGE data_dir PASS"
    echo "APPLE_SMOKE_STAGE sandbox_write PASS"
    echo "APPLE_SMOKE_STAGE rust_lib_init PASS"
    ;;
  path_error)
    echo "APPLE_SMOKE_STAGE data_dir FAIL data_dir_unavailable"
    echo "APPLE_SMOKE_RESULT FAIL phase=$phase code=data_dir_unavailable"
    exit 0
    ;;
  timeout)
    sleep 5
    ;;
  *)
    exit 3
    ;;
esac
"""


def write_fixture(root: Path, probe_mode: str, platform: str = "Darwin") -> Path:
    tools = root / "tools"
    tools.mkdir(parents=True)
    script = tools / "apple-smoke.sh"
    shutil.copyfile(SMOKE, script)
    script.chmod(0o755)
    (root / "ui").mkdir(exist_ok=True)
    bindir = root / "bin"
    bindir.mkdir()
    probe = root / "fake_probe.sh"
    probe.write_text(FAKE_PROBE)
    probe.chmod(0o755)

    def stub(name: str, body: str) -> None:
        path = bindir / name
        path.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
        path.chmod(0o755)

    stub("uname", f"echo {platform}")

    flutter = r'''
if [ "$1" = pub ] && [ "$2" = get ]; then exit 0; fi
if [ "$1" = build ] && [ "$2" = macos ]; then
  app="$FAKE_ROOT/ui/build/macos/Build/Products/Debug/MiniNCM.app/Contents/MacOS"
  mkdir -p "$app"
  cp "$FAKE_PROBE" "$app/MiniNCM"
  chmod +x "$app/MiniNCM"
  exit 0
fi
if [ "$1" = build ] && [ "$2" = ios ]; then
  app="$FAKE_ROOT/ui/build/ios/Debug-iphonesimulator/Runner.app"
  mkdir -p "$app"
  cp "$FAKE_PROBE" "$app/Runner"
  chmod +x "$app/Runner"
  exit 0
fi
echo "unexpected flutter $*" >&2
exit 2
'''
    stub("flutter", flutter)

    xcrun = r'''
if printf '%s\n' "$*" | grep -Fq "simctl list devices available"; then
  echo "-- iOS 18.0 --"
  echo "    iPhone 16 (11111111-1111-1111-1111-111111111111) (Shutdown)"
  exit 0
fi
if [ "$2" = get_app_container ]; then
  if [ "$FAKE_PROBE_MODE" = occupied ]; then exit 0; fi
  exit 1
fi
if [ "$2" = install ] && [ "$FAKE_PROBE_MODE" = install_error ]; then exit 1; fi
if [ "$2" = uninstall ]; then touch "$FAKE_ROOT/uninstalled"; exit 0; fi
if printf '%s\n' "$*" | grep -Fq "simctl launch "; then
  export APPLE_SMOKE_PHASE="$SIMCTL_CHILD_APPLE_SMOKE_PHASE"
  export APPLE_SMOKE_RUN="$SIMCTL_CHILD_APPLE_SMOKE_RUN"
  exec "$FAKE_PROBE"
fi
if printf '%s\n' "$*" | grep -Fq "simctl "; then exit 0; fi
echo "unexpected xcrun $*" >&2
exit 2
'''
    stub("xcrun", xcrun)
    return bindir


class AppleSmokeFixtureTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="apple-smoke-")
        self.root = Path(self._tmp.name)
        self.home = self.root / "home"
        self.home.mkdir()

    def tearDown(self):
        self._tmp.cleanup()

    def run_script(self, probe_mode: str, args, platform: str = "Darwin",
                   timeout: str = "10"):
        probe_path = self.root / "fake_probe.sh"
        if not probe_path.exists():
            bindir = write_fixture(self.root, probe_mode, platform)
        else:
            bindir = self.root / "bin"
        env = {
            "PATH": f"{bindir}:/usr/bin:/bin",
            "HOME": str(self.home),
            "FAKE_ROOT": str(self.root),
            "FAKE_PROBE": str(probe_path),
            "FAKE_PROBE_MODE": probe_mode,
            "APPLE_SMOKE_TIMEOUT": timeout,
        }
        return subprocess.run(
            ["bash", str(self.root / "tools/apple-smoke.sh"), *args],
            cwd=self.root, env=env, capture_output=True, text=True, timeout=20,
        )

    def test_positive_macos_two_launches(self):
        cp = self.run_script("pass", ["macos"])
        self.assertEqual(cp.returncode, 0, cp.stdout + cp.stderr)
        self.assertIn("PASS apple-smoke: macos", cp.stdout)
        self.assertNotIn(str(self.root), cp.stdout)
        self.assertNotIn(str(self.root), cp.stderr)

    def test_positive_ios_simulator_two_launches(self):
        cp = self.run_script("pass", ["ios-simulator"])
        self.assertEqual(cp.returncode, 0, cp.stdout + cp.stderr)
        self.assertIn("PASS apple-smoke: ios-simulator", cp.stdout)
        self.assertTrue((self.root / "uninstalled").exists())
        self.assertNotIn("11111111-1111-1111-1111-111111111111",
                         cp.stdout + cp.stderr)
        self.assertNotIn(str(self.root), cp.stdout)

    def test_incomplete_initialization_exits_nonzero(self):
        cp = self.run_script("incomplete", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("标记不完整或失败", cp.stderr)

    def test_path_error_exits_nonzero_even_with_exit_zero(self):
        cp = self.run_script("path_error", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("标记不完整或失败", cp.stderr)

    def test_first_launch_cannot_stand_in_for_second(self):
        cp = self.run_script("stale", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("second", cp.stderr)

    def test_fail_marker_overrides_success(self):
        cp = self.run_script("conflict", ["macos"])
        self.assertNotEqual(cp.returncode, 0)

    def test_only_our_successful_install_is_removed_on_failure(self):
        for mode in ("occupied", "install_error", "incomplete"):
            with self.subTest(mode=mode):
                cp = self.run_script(mode, ["ios-simulator"])
                self.assertNotEqual(cp.returncode, 0)
                self.assertEqual((self.root / "uninstalled").exists(),
                                 mode == "incomplete")

    def test_timeout_exits_nonzero(self):
        cp = self.run_script("timeout", ["macos"], timeout="1")
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("超时", cp.stderr)

    def test_non_darwin_skip_and_required_fail(self):
        cp = self.run_script("pass", ["macos"], platform="Linux")
        self.assertEqual(cp.returncode, 0, cp.stderr)
        self.assertIn("SKIP apple-smoke", cp.stdout)
        cp = self.run_script("pass", ["--required", "macos"], platform="Linux")
        self.assertNotEqual(cp.returncode, 0)


if __name__ == "__main__":
    unittest.main()
