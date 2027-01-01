"""Apple 启动/目录重启探针的离线夹具测试。运行: python3 tools/test_apple_smoke.py

不接触 Darwin/真机/账号/网络: 用假 flutter/xcrun/probe 驱动 tools/apple-smoke.sh,
覆盖两端两次启动正例、首个缺标、明确 FAIL 码、空输出、冲突、超时、失败仍非零、
仅清理自安装应用，以及输出只含静态诊断不泄漏路径/标识/原日志.
"""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SMOKE = ROOT / "tools/apple-smoke.sh"
SIM_UDID = "11111111-1111-1111-1111-111111111111"

FAKE_PROBE = r"""#!/bin/bash
set -u
phase=${APPLE_SMOKE_PHASE:-}
mode=${FAKE_PROBE_MODE:-pass}
emit_pass_stages() {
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
}
all_steps_for() {
  local p=$1
  printf '%s\n' dart_main binding_ready data_dir_request data_dir_response \
    data_dir sandbox_write rust_lib_init frb_hash ffi_ping rust_init
  if [ "$p" = first ]; then echo device_identity_first_launch; else echo device_identity_reused; fi
}
emit_receipt() {
  [ -n "${FAKE_RECEIPT_PATH:-}" ] || return 0
  if [ "${FAKE_RECEIPT_LINK:-0}" = 1 ]; then
    rm -f "$FAKE_RECEIPT_PATH"
    ln -s "$FAKE_ROOT/outside_receipt" "$FAKE_RECEIPT_PATH"
  fi
  {
    echo "APPLE_SMOKE_RECEIPT v1"
    echo "run=${FAKE_RECEIPT_RUN:-$APPLE_SMOKE_RUN}"
    echo "phase=${FAKE_RECEIPT_PHASE:-$phase}"
    printf '%s\n' "$1" | sed '/^$/d; s/^/step=/'
    if [ -n "${2:-}" ]; then echo "result=$2"; fi
    if [ -n "${3:-}" ]; then echo "code=$3"; fi
  } > "$FAKE_RECEIPT_PATH"
}
case "$mode" in
  pass|stale|conflict)
    test -n "$APPLE_SMOKE_RUN" || exit 3
    if [ "$phase" = first ]; then
      echo "$APPLE_SMOKE_RUN" > "$FAKE_ROOT/run"
    else
      grep -Fxq "$APPLE_SMOKE_RUN" "$FAKE_ROOT/run" || exit 4
      if [ "$mode" = stale ]; then phase=first; fi
    fi
    if [ "$mode" = conflict ]; then
      echo "APPLE_SMOKE_STAGE rust_init FAIL rust_init_failed"
    fi
    emit_receipt "$(all_steps_for "$phase")" PASS
    emit_pass_stages
    ;;
  not_entered_dart)
    echo "native startup log"
    exit 0
    ;;
  dart_main_only)
    echo "native startup log"
    emit_receipt "dart_main"
    exit 0
    ;;
  binding_ready_before_request)
    echo "native startup log"
    emit_receipt $'dart_main\nbinding_ready'
    exit 0
    ;;
  data_dir_request_no_response)
    echo "native startup log"
    emit_receipt $'dart_main\nbinding_ready\ndata_dir_request'
    exit 0
    ;;
  data_dir_responded_no_stage)
    echo "native startup log"
    emit_receipt $'dart_main\nbinding_ready\ndata_dir_request\ndata_dir_response'
    exit 0
    ;;
  receipt_valid_stdout_missing)
    emit_pass_stages | grep -v 'STAGE data_dir '
    emit_receipt "$(all_steps_for "$phase")" PASS
    exit 0
    ;;
  receipt_stale)
    echo "native startup log"
    FAKE_RECEIPT_RUN="old-run" emit_receipt "$(all_steps_for "$phase")" PASS
    exit 0
    ;;
  receipt_phase_mismatch)
    echo "native startup log"
    other=second
    if [ "$phase" = second ]; then other=first; fi
    FAKE_RECEIPT_PHASE="$other" emit_receipt "$(all_steps_for "$other")" PASS
    exit 0
    ;;
  receipt_conflict)
    echo "native startup log"
    emit_receipt $'binding_ready\ndart_main'
    exit 0
    ;;
  receipt_invalid)
    echo "native startup log"
    if [ -n "${FAKE_RECEIPT_PATH:-}" ]; then echo "garbage" > "$FAKE_RECEIPT_PATH"; fi
    exit 0
    ;;
  receipt_fail)
    echo "native startup log"
    emit_receipt $'dart_main\nbinding_ready\ndata_dir_request\ndata_dir_response\ndata_dir' FAIL data_dir_unavailable
    exit 0
    ;;
  receipt_link)
    echo "native startup log"
    FAKE_RECEIPT_LINK=1 emit_receipt "$(all_steps_for "$phase")" PASS
    exit 0
    ;;
  container_error|container_escape|wrong_container)
    echo "native startup log"
    emit_receipt "$(all_steps_for "$phase")" PASS
    exit 0
    ;;
  incomplete)
    echo "APPLE_SMOKE_STAGE data_dir PASS"
    echo "APPLE_SMOKE_STAGE sandbox_write PASS"
    echo "APPLE_SMOKE_STAGE rust_lib_init PASS"
    ;;
  first_missing_data_dir)
    emit_pass_stages | grep -v 'STAGE data_dir '
    ;;
  missing_result)
    emit_pass_stages | grep -v 'APPLE_SMOKE_RESULT '
    ;;
  path_error)
    echo "APPLE_SMOKE_STAGE data_dir FAIL data_dir_unavailable"
    echo "APPLE_SMOKE_RESULT FAIL phase=$phase code=data_dir_unavailable"
    exit 0
    ;;
  empty)
    exit 0
    ;;
  noise)
    echo "unrelated raw log $FAKE_ROOT secret_token_123"
    exit 0
    ;;
  fail_dynamic)
    echo "APPLE_SMOKE_STAGE data_dir FAIL secret_code_987"
    echo "APPLE_SMOKE_RESULT FAIL phase=$phase code=secret_code_987"
    exit 0
    ;;
  prefixed_fail)
    printf '2026-01-01 Runner[1:2] APPLE_SMOKE_STAGE rust_init FAIL rust_init_failed\r\n'
    emit_pass_stages
    ;;
  fail_nonzero)
    echo "APPLE_SMOKE_RESULT FAIL phase=$phase code=rust_init_failed"
    exit 7
    ;;
  timeout)
    emit_receipt $'dart_main\nbinding_ready\ndata_dir_request'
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
  for arg in "$@"; do
    case "$arg" in
      --dart-define=APPLE_SMOKE_RUN=*) printf '%s\n' "${arg#--dart-define=APPLE_SMOKE_RUN=}" > "$FAKE_ROOT/compiled-run" ;;
    esac
  done
  test -s "$FAKE_ROOT/compiled-run" || exit 6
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
  if [ "${5:-}" = data ]; then
    case "$FAKE_PROBE_MODE" in
      container_error) exit 1 ;;
      container_escape) printf '../escaped\n'; exit 0 ;;
      wrong_container)
        mkdir -p "$FAKE_ROOT/other-container/tmp"
        echo "$FAKE_ROOT/other-container"
        exit 0
        ;;
      *) echo "$FAKE_ROOT/container"; exit 0 ;;
    esac
  fi
  if [ "$FAKE_PROBE_MODE" = occupied ]; then exit 0; fi
  exit 1
fi
if [ "$2" = install ] && [ "$FAKE_PROBE_MODE" = install_error ]; then exit 1; fi
if [ "$2" = uninstall ]; then
  rm -f "$FAKE_ROOT/container/tmp/apple_smoke_receipt.txt"
  touch "$FAKE_ROOT/uninstalled"
  exit 0
fi
if printf '%s\n' "$*" | grep -Fq "simctl launch "; then
  printf '%s\n' "$*" >> "$FAKE_ROOT/launch.args"
  mkdir -p "$FAKE_ROOT/container/tmp"
  export FAKE_RECEIPT_PATH="$FAKE_ROOT/container/tmp/apple_smoke_receipt.txt"
  # No inherited simctl or parent environment: use the build input and the
  # prior launch's receipt, independently of the host's expected phase.
  unset APPLE_SMOKE_PHASE APPLE_SMOKE_RUN
  read -r APPLE_SMOKE_RUN < "$FAKE_ROOT/compiled-run" || exit 6
  APPLE_SMOKE_PHASE=first
  if [ -f "$FAKE_RECEIPT_PATH" ]; then
    grep -Fxq "run=$APPLE_SMOKE_RUN" "$FAKE_RECEIPT_PATH" || exit 7
    grep -Fxq 'phase=first' "$FAKE_RECEIPT_PATH" || exit 7
    grep -Fxq 'result=PASS' "$FAKE_RECEIPT_PATH" || exit 7
    APPLE_SMOKE_PHASE=second
  fi
  export APPLE_SMOKE_PHASE APPLE_SMOKE_RUN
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
        self.assertIn("ios-simulator: iOS 18.0", cp.stdout)
        self.assertTrue((self.root / "uninstalled").exists())
        self.assertNotIn(SIM_UDID, cp.stdout + cp.stderr)
        self.assertNotIn(str(self.root), cp.stdout + cp.stderr)
        launch_args = (self.root / "launch.args").read_text().splitlines()
        self.assertEqual(len(launch_args), 2)
        for line in launch_args:
            self.assertIn("--console ", line)
            self.assertNotIn("--console-pty", line)
            self.assertIn("--terminate-running-process", line)
            self.assertIn(SIM_UDID, line)
            self.assertIn("io.github.xiaquwan1001.minincm.ios.dev", line)

    def test_first_missing_marker_is_reported_statically(self):
        cp = self.run_script("incomplete", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("标记不完整或失败", cp.stderr)
        self.assertIn("[缺失阶段 frb_hash]", cp.stderr)

        # 即使后面的阶段都在，也优先报告固定顺序里的第一个缺标阶段.
        cp = self.run_script("first_missing_data_dir", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("[缺失阶段 data_dir]", cp.stderr)
        self.assertNotIn("sandbox_write", cp.stderr)

        cp = self.run_script("missing_result", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("[缺失阶段 result_pass]", cp.stderr)

    def test_explicit_failure_code_is_reported(self):
        cp = self.run_script("path_error", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("[明确失败 data_dir_unavailable]", cp.stderr)

    def test_empty_output_exits_nonzero(self):
        cp = self.run_script("empty", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("[空输出]", cp.stderr)

    def test_fail_marker_overrides_success(self):
        cp = self.run_script("conflict", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("[明确失败 rust_init_failed]", cp.stderr)

    def test_prefixed_crlf_fail_still_vetoes_success(self):
        cp = self.run_script("prefixed_fail", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("[明确失败 rust_init_failed]", cp.stderr)

    def test_nonzero_exit_with_fail_marker_is_diagnosed(self):
        cp = self.run_script("fail_nonzero", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("探针退出码 7", cp.stderr)
        self.assertIn("[明确失败 rust_init_failed]", cp.stderr)

    def test_unknown_failure_code_and_raw_log_are_redacted(self):
        cp = self.run_script("fail_dynamic", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("[明确失败 unknown_code]", cp.stderr)
        self.assertNotIn("secret_code_987", cp.stdout + cp.stderr)
        self.assertNotIn(str(self.root), cp.stdout + cp.stderr)

        cp = self.run_script("noise", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("[缺失阶段 data_dir]", cp.stderr)
        self.assertNotIn("secret_token_123", cp.stdout + cp.stderr)
        self.assertNotIn(str(self.root), cp.stdout + cp.stderr)

    def test_first_launch_cannot_stand_in_for_second(self):
        cp = self.run_script("stale", ["macos"])
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("second", cp.stderr)
        self.assertIn("[缺失阶段 device_identity_reused]", cp.stderr)

    def test_receipt_distinguishes_startup_stages(self):
        cases = (
            ("not_entered_dart", "[无Dart入口回执]"),
            ("dart_main_only", "[进入Dart但绑定未就绪]"),
            ("binding_ready_before_request", "[绑定就绪但未请求目录]"),
            ("data_dir_request_no_response", "[目录请求无响应]"),
            ("data_dir_responded_no_stage", "[目录已响应]"),
            ("receipt_valid_stdout_missing", "[回执有效但控制台缺标]"),
            ("receipt_fail", "[回执失败 data_dir_unavailable]"),
        )
        for mode, expected in cases:
            with self.subTest(mode=mode):
                cp = self.run_script(mode, ["ios-simulator"])
                self.assertNotEqual(cp.returncode, 0)
                output = cp.stdout + cp.stderr
                self.assertIn(expected, cp.stderr)
                self.assertIn("[缺失阶段 data_dir]", cp.stderr)
                self.assertNotIn(SIM_UDID, output)
                self.assertNotIn(str(self.root), output)

    def test_receipt_rejects_stale_phase_conflict_and_links(self):
        for mode, expected in (
            ("receipt_stale", "[回执过期]"),
            ("receipt_phase_mismatch", "[回执阶段不符]"),
            ("receipt_conflict", "[回执冲突]"),
            ("receipt_invalid", "[回执无效]"),
            ("receipt_link", "[回执链接非法]"),
        ):
            with self.subTest(mode=mode):
                cp = self.run_script(mode, ["ios-simulator"])
                self.assertNotEqual(cp.returncode, 0)
                output = cp.stdout + cp.stderr
                self.assertIn(expected, cp.stderr)
                self.assertNotIn(SIM_UDID, output)
                self.assertNotIn(str(self.root), output)
                self.assertNotIn("APPLE_SMOKE_RECEIPT", output)

    def test_receipt_container_is_validated_per_bundle(self):
        for mode, expected in (
            ("container_error", "[回执容器不可用]"),
            ("container_escape", "[回执容器不可用]"),
            ("wrong_container", "[无Dart入口回执]"),
        ):
            with self.subTest(mode=mode):
                cp = self.run_script(mode, ["ios-simulator"])
                self.assertNotEqual(cp.returncode, 0)
                output = cp.stdout + cp.stderr
                self.assertIn(expected, cp.stderr)
                self.assertNotIn(SIM_UDID, output)
                self.assertNotIn(str(self.root), output)

    def test_ios_failures_do_not_leak_device_id_or_path(self):
        for mode, expected in (
            ("incomplete", "[缺失阶段 frb_hash]"),
            ("path_error", "[明确失败 data_dir_unavailable]"),
            ("empty", "[空输出]"),
            ("conflict", "[明确失败 rust_init_failed]"),
            ("fail_dynamic", "[明确失败 unknown_code]"),
        ):
            with self.subTest(mode=mode):
                cp = self.run_script(mode, ["ios-simulator"])
                self.assertNotEqual(cp.returncode, 0)
                output = cp.stdout + cp.stderr
                self.assertIn(expected, cp.stderr)
                self.assertNotIn(SIM_UDID, output)
                self.assertNotIn(str(self.root), output)
                self.assertNotIn("secret_code_987", output)

    def test_only_our_successful_install_is_removed_on_failure(self):
        for mode in ("occupied", "install_error", "incomplete"):
            with self.subTest(mode=mode):
                cp = self.run_script(mode, ["ios-simulator"])
                self.assertNotEqual(cp.returncode, 0)
                self.assertEqual((self.root / "uninstalled").exists(),
                                 mode == "incomplete")

    def test_timeout_keeps_last_receipt_stage(self):
        cp = self.run_script("timeout", ["ios-simulator"], timeout="1")
        self.assertNotEqual(cp.returncode, 0)
        self.assertIn("探针超时(1s) [目录请求无响应]", cp.stderr)
        self.assertNotIn(str(self.root), cp.stdout + cp.stderr)
        self.assertNotIn(SIM_UDID, cp.stdout + cp.stderr)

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
