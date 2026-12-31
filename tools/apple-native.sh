#!/usr/bin/env bash
# Hosted Swift Testing：只运行 RunnerTests；不从控制台的 XCTest 汇总推断成功。
# 默认（无签名 hosted 门）只证明宿主桥接功能：KeychainTests.swift 仍参与编译，
# 但用 -skip-testing 跳过系统 Keychain 往返；这不是 D2/C2 系统 Keychain 验收。
# --keychain-roundtrip 是显式 opt-in 入口：要求 KeychainTests 实际通过。
# 2026-12-30 凭据存储策略：macOS 走文件型(legacy) login keychain，ad-hoc/无签名
# 宿主不需要 provisioning profile 或 DP keychain entitlement；iOS 仍为 DP Keychain。
# 任何失败（锁定/拒绝/签名回归导致的 -34018）都按固定阶段报红，不当通过、不降级明文。
set -euo pipefail

required=0
keychain_roundtrip=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --required) required=1 ;;
    --keychain-roundtrip) keychain_roundtrip=1 ;;
    *) break ;;
  esac
  shift
done
if [ "$#" -ne 1 ] || { [ "$1" != ios-simulator ] && [ "$1" != macos ]; }; then
  echo '用法: apple-native [--required] [--keychain-roundtrip] <ios-simulator|macos>' >&2
  exit 2
fi
target=$1
die() { echo "ERROR apple-native: $target: $*" >&2; exit 1; }
if [ "$(uname -s)" != Darwin ]; then
  if [ "$required" -eq 1 ] || [ "$keychain_roundtrip" -eq 1 ]; then
    die '需要 macOS + Xcode'
  fi
  echo "SKIP apple-native: $target 需要 macOS + Xcode"
  exit 0
fi
if [ "$keychain_roundtrip" -eq 1 ]; then mode=keychain; else mode=host; fi

cd "$(dirname "$0")/../ui"
for tool in flutter xcrun python3; do
  command -v "$tool" >/dev/null || die "缺少 $tool"
done
platform=${target%-simulator}
sdk=macosx
build=(macos)
if [ "$platform" = ios ]; then
  sdk=iphonesimulator
  build=(ios --simulator)
fi
sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path 2>/dev/null) || die "缺少 $sdk SDK"
[ -d "$sdk_path" ] || die "缺少 $sdk SDK"

scratch=$(mktemp -d "${TMPDIR:-/tmp}/minincm-native.XXXXXXXX")
entry_dir=''
simulator=''
cleanup() {
  local rc=0 file
  if [ -n "$simulator" ]; then
    xcrun simctl delete "$simulator" >/dev/null 2>&1 || rc=1
  fi
  for file in FlutterInputs.xcfilelist FlutterOutputs.xcfilelist; do
    if [ -f "$scratch/$file" ]; then
      mv -f "$scratch/$file" "macos/Flutter/ephemeral/$file" || rc=1
    fi
  done
  if [ -n "$entry_dir" ]; then rm -rf -- "$entry_dir"; fi
  rm -rf -- "$scratch"
  [ "$rc" -eq 0 ] || die '清理临时测试环境失败'
}
trap cleanup EXIT

# --config-only 更新 Flutter 配置和 Pods，不把临时入口写进 Generated.xcconfig。
# 两端均有 TEST_HOST，单独传 FLUTTER_TARGET，避免启动业务 main 或会 exit 的冒烟探针。
flutter build "${build[@]}" --debug --config-only >"$scratch/flutter.log" 2>&1 || die 'Flutter/Pods 配置失败'
entry_dir=$(mktemp -d "$PWD/.apple-native.XXXXXXXX")
printf 'void main() {}\n' >"$entry_dir/main.dart"
destination='platform=macOS,arch=arm64'
if [ "$platform" = ios ]; then
  # 用本机可用的 iPhone 机型和最新的 iOS runtime 新建一台；不安装到已有沙盒。
  xcrun simctl list devices available --json >"$scratch/devices.json" 2>/dev/null || die '无法列出模拟器'
  sdk_version=$(xcrun --sdk iphonesimulator --show-sdk-version 2>/dev/null) || die '缺少模拟器 SDK'
  spec=$(python3 - "$scratch/devices.json" "$sdk_version" 2>/dev/null <<'PY'
import json, re, sys

sdk = tuple(map(int, sys.argv[2].split('.')[:2]))
choices = []
for runtime, devices in json.load(open(sys.argv[1]))['devices'].items():
    match = re.fullmatch(r'com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+(?:-\d+)*)', runtime)
    if not match:
        continue
    version = tuple(map(int, match[1].split('-')))
    for device in devices:
        model = device.get('deviceTypeIdentifier', '')
        if (15,) <= version[:2] <= sdk and model.startswith('com.apple.CoreSimulator.SimDeviceType.iPhone-'):
            choices.append((version, model, runtime))
_, model, runtime = max(choices)
print(model, runtime)
PY
  ) || die '缺少可用的 iPhone 模拟器运行时'
  read -r model runtime <<< "$spec"
  id=$(xcrun simctl create MiniNCM-Native "$model" "$runtime" 2>/dev/null) || die '创建模拟器失败'
  [[ $id =~ ^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$ ]] || die '无效模拟器'
  simulator=$id
  destination="platform=iOS Simulator,id=$simulator"
else
  # macos_assemble 会把临时 Dart 入口和 DerivedData 写进下次构建的输入/输出清单。
  for file in FlutterInputs.xcfilelist FlutterOutputs.xcfilelist; do
    cp "macos/Flutter/ephemeral/$file" "$scratch/$file"
  done
fi

# 结果、日志和 DerivedData 均只属于本次运行，禁止将原始日志/设备信息回显到 CI。
echo "+ apple-native: $target RunnerTests (Debug)"
result="$scratch/native.xcresult"
# 只对这一轮 hosted test 启用隔离自检；不写入 Pod 配置、普通 Debug 或 smoke。
# Cargo 中 encoded 设置的优先级高于 RUSTFLAGS，因此在这一个子进程内移除它。
# 默认门跳过 KeychainTests 执行但仍编译其 Swift 源码；opt-in 门交给 xcresult 判定。
test_filter=(-only-testing:RunnerTests)
if [ "$keychain_roundtrip" -eq 0 ]; then
  test_filter+=(-skip-testing:RunnerTests/KeychainTests)
fi
env -u CARGO_ENCODED_RUSTFLAGS xcrun xcodebuild test -workspace "$platform/Runner.xcworkspace" -scheme Runner \
  -configuration Debug -sdk "$sdk" -destination "$destination" -parallel-testing-enabled NO \
  "${test_filter[@]}" -derivedDataPath "$scratch/DerivedData" -resultBundlePath "$result" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= \
  'RUSTFLAGS=--cfg=minincm_apple_keychain_tests' \
  "FLUTTER_TARGET=$entry_dir/main.dart" >"$scratch/build.log" 2>&1 || {
    rc=$?
    # 仅匹配白名单标记；禁止把编译参数、测试断言或设备日志直接转发给 CI。
    phase=build-or-launch
    if xcrun xcresulttool get test-results summary --path "$result" >"$scratch/failure.json" 2>/dev/null; then
      phase=$(python3 - "$scratch/failure.json" "$platform" "$scratch/build.log" 2>/dev/null <<'PY'
import json, re, sys
from pathlib import Path

with open(sys.argv[1]) as stream:
    report = json.load(stream)
failures = json.dumps(report.get('testFailures', []))
if 'missing minincm_apple_keychain_self_test' in failures:
    print('keychain-symbol')
elif 'minincm_apple_keychain_self_test failed with status' in failures:
    # Only interpret the fixed Debug ABI in apple_keychain_test. Even an
    # unknown status must never cause raw test metadata to be printed.
    status = re.search(r'minincm_apple_keychain_self_test failed with status (\d{1,2})\b', failures)
    phases = {1: 'panic', 2: 'random'}
    for step, label in enumerate(('probe', 'preflight', 'write', 'read', 'reopen', 'delete', 'verify'), 1):
        phases[10 * step] = label
        phases[10 * step + 1] = label + '-denied'
        if label in ('preflight', 'read', 'reopen', 'verify'):
            phases[10 * step + 2] = label + '-mismatch'
    print('keychain-' + phases.get(int(status[1]) if status else 0, 'roundtrip'))
elif 'isolatedKeychainSelfTestSucceeds' in failures:
    print('keychain-case')
elif report.get('failedTests'):
    # Only emit identifiers declared by the checked-out tests. Xcode's names,
    # arguments, assertion messages, device metadata and paths are untrusted.
    ids = {item.get('testIdentifierString') for item in report.get('testFailures', [])
           if isinstance(item, dict) and isinstance(item.get('testIdentifierString'), str)}
    log = Path(sys.argv[3]).read_text(errors='replace')
    labels = []
    for path in sorted(Path(sys.argv[2], 'RunnerTests').glob('*Tests.swift')):
        if not re.fullmatch(r'[A-Za-z0-9_]+Tests', path.stem) or path.stem == 'KeychainTests':
            continue
        source = path.read_text()
        methods = re.finditer(r'^[ \t]*(?:@Test\s+func\s+|(?:@MainActor\s+)?func\s+(?=test))'
                              r'([A-Za-z0-9_]+)\(', source, re.M)
        for match in methods:
            name = match[1]
            case = f'{path.stem}/{name}'
            if case in ids or case + '()' in ids:
                labels.append(case)
        # XCTest also writes source locations, even if the summary has no ID.
        lines = re.findall(r'/RunnerTests/' + re.escape(path.name) +
                           r':([1-9][0-9]{0,4})(?::[0-9]+)?: error:', log)
        for line in sorted(set(map(int, lines))):
            if line <= len(source.splitlines()):
                labels.append(f'{path.name}:{line}')
    print('native-case' + (', tests=' + ','.join(labels[:8]) if labels else ''))
else:
    print('build-or-launch')
PY
      ) || phase=unreadable-result
    fi
    if [ "$phase" = build-or-launch ]; then
      # 只回显已入库测试文件的 basename:line:col；不输出编译器消息或原始路径。
      compile=$(python3 - "$platform" "$scratch/build.log" 2>/dev/null <<'PY'
import re, sys
from pathlib import Path

platform, path = sys.argv[1:]
log = Path(path).read_text(errors='replace')
known = {}
for source in Path(platform, 'RunnerTests').glob('*Tests.swift'):
    if re.fullmatch(r'[A-Za-z0-9_]+Tests', source.stem):
        known[source.name] = len(source.read_text().splitlines())
found = []
for name, line, col in re.findall(
        r'(?:^|/)([A-Za-z0-9_]+[.]swift):([1-9][0-9]{0,4})(?::([0-9]+))?: error:', log, re.M):
    if name in known and 1 <= int(line) <= known[name]:
        location = f'{name}:{int(line)}' + (f':{int(col)}' if col else '')
        if location not in found:
            found.append(location)
if found:
    print('tests=' + ','.join(found[:12]))
PY
      ) || compile=''
      if [ -n "$compile" ]; then phase="swift-compile, $compile"; fi
    fi
    die "xcodebuild 构建或测试失败 (exit=$rc, phase=$phase)"
  }
# 查实际链接的宿主镜像，不用 Rust 静态库代替；此处不调用系统 Keychain。
products="$scratch/DerivedData/Build/Products"
if [ "$platform" = ios ]; then
  host="$products/Debug-iphonesimulator/Runner.app/Runner"
else
  host="$products/Debug/MiniNCM.app/Contents/MacOS/MiniNCM"
fi
[ -s "$host" ] || die '缺少测试宿主'
if [ -s "$host.debug.dylib" ]; then host="$host.debug.dylib"; fi
xcrun nm -arch arm64 -gU "$host" 2>/dev/null | awk '
  $NF == "_minincm_apple_keychain_self_test" { found=1 }
  END { exit !found }
' || die '未确认原生测试宿主的隔离自检入口'
for report in summary tests; do
  xcrun xcresulttool get test-results "$report" --path "$result" >"$scratch/$report.json" 2>/dev/null ||
    die "无法读取 xcresult $report"
done

# Swift Testing 和 XCTest 可在同一日志中分别报告非零和零测试。只数结果树中
# RunnerTests bundle 中对应套件的实际通过用例；导出存在不代表自检已执行。
count=$(python3 - "$platform" "$scratch" "$mode" 2>/dev/null <<'PY'
import json, re, sys
from pathlib import Path

platform, path, mode = sys.argv[1:]
required = {
    'ios': {
        'registrationIsIdempotentAndKeepsPathsSeparate',
        'probeOnlyAdvertisesOpenUrlAndDoesNotQuerySystem',
        'waitsForSystemAndRepliesOncePerRequest',
        'noHandlerDoesNotAttemptOpen',
        'rejectsInvalidURLsAndExtraArgumentsBeforeQueryingSystem',
    },
    'macos': {
        'registersOnceAndOnlyAdvertisesOpenURL',
        'waitsForConfirmationAndRepliesOncePerRequest',
        'missingHandlerDoesNotLaunchOrRetry',
        'rejectsUnsafeURLsAndExtraArgumentsBeforeSystemLookup',
    },
}[platform]
source = Path(platform, 'RunnerTests/RunnerTests.swift').read_text()
methods = re.split(r'^[ \t]*@Test\s+func\s+(\w+)\(', source, flags=re.M)
checked = {name for name, body in zip(methods[1::2], methods[2::2])
           if re.search(r'^[ \t]*#expect\(', body, re.M)}
if not required <= checked:
    print(f'RunnerTests source matched={len(required & checked)}/{len(required)}')
    sys.exit(1)

# 普通门也要求 KeychainTests 用例源码仍在（参与编译），只是不执行系统往返。
keychain_source = Path(platform, 'RunnerTests/KeychainTests.swift').read_text()
keychain_methods = re.split(r'^[ \t]*@Test\s+func\s+(\w+)\(', keychain_source, flags=re.M)
keychain_checked = {name for name, body in zip(keychain_methods[1::2], keychain_methods[2::2])
                    if re.search(r'^[ \t]*#expect\(', body, re.M)}
if ('isolatedKeychainSelfTestSucceeds' not in keychain_checked
        or 'minincm_apple_keychain_self_test' not in keychain_source):
    print('KeychainTests source matched=0/1')
    sys.exit(1)

required = {('RunnerTests', method) for method in required}
if mode == 'keychain':
    required.add(('KeychainTests', 'isolatedKeychainSelfTestSucceeds'))

summary = json.loads(Path(path, 'summary.json').read_text())
counts = [summary[k] for k in ('totalTestCount', 'passedTests', 'skippedTests', 'failedTests')]
if not all(type(n) is int and n >= 0 for n in counts):
    sys.exit(1)
total, successes, skipped, failed = counts
if summary['result'] != 'Passed' or skipped or failed or successes != total or total < len(required):
    print(f'xcresult total={total} passed={successes} skipped={skipped} failed={failed}')
    sys.exit(1)

passed = set()

def visit(node, bundle=False, suite=None):
    kind = node['nodeType'].lower()
    name = node['name']
    if node.get('result') in ('Failed', 'Skipped'):
        sys.exit(1)
    if kind.endswith('test bundle'):
        bundle = kind in ('unit test bundle', 'test bundle') and name in ('RunnerTests', 'RunnerTests.xctest')
        suite = None
    elif kind == 'test suite':
        suite = name
    elif kind == 'test case':
        if node['result'] != 'Passed':
            sys.exit(1)
        if bundle and suite:
            passed.add((suite, re.sub(r'\(\)$', '', name)))
        return 1
    return sum(visit(child, bundle, suite) for child in node.get('children', []))

tree = json.loads(Path(path, 'tests.json').read_text())
cases = sum(visit(root) for root in tree['testNodes'])
if not required <= passed or cases != total:
    print(f'xcresult total={total} cases={cases} RunnerTests={len(passed)} matched={len(required & passed)}')
    sys.exit(1)
if mode == 'host':
    # 普通无签名门不得执行/宣称 KeychainTests：出现即视为越界假绿。
    if any(suite == 'KeychainTests' for suite, _ in passed):
        print(f'ordinary gate must not execute KeychainTests (total={total})')
        sys.exit(1)
    print(f'({len(passed)} passed) xcresult total={total} skipped={skipped} failed={failed} host-only')
else:
    print(f'({len(passed)} passed) xcresult total={total} skipped={skipped} failed={failed} keychain-opt-in')
PY
) || die "RunnerTests 为空、缺少桥接用例、未全部通过或结果无效${count:+: $count}"
trap - EXIT
cleanup
if [ "$keychain_roundtrip" -eq 1 ]; then
  echo "PASS apple-native: $target RunnerTests $count; isolated test export linked; KeychainTests passed (signed host roundtrip)"
else
  echo "PASS apple-native: $target RunnerTests $count; isolated test export linked (host-only, KeychainTests skipped; system Keychain NOT verified, not D2/C2 acceptance)"
fi
