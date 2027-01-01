#!/usr/bin/env python3
"""写入门：测试只走替身，产品写操作不能按读请求重试或丢掉确认值。

只检直接接线，不推断变量/回调的数据流。注入的 hook、回滚和过期回包由 widget 测试验。
"""
from pathlib import Path
import re
import sys

from dart_source import RUST_REF, clean_source, rust_consumers

UI = Path(__file__).resolve().parents[1] / 'ui'
# 新 Future<bool> 缺省按需确认的写操作处理。离线 FFI 冒烟可操作临时库。
LOCAL = {'clearSearchHistory', 'rememberPlay', 'credentialAndroidActivate'}
# 仅允许下列幂等清理丢弃结果；仍然不允许测试直调或套读重试。
CLEANUP = {'logout', 'accountRemove'}
# 返回 ID / DTO 而非 bool 的写入。改名、删除后必须同步清理，不能留下空规则。
OTHER = {'createPlaylist', 'cloudUpload', 'updateSignature', 'signIn',
         'loginSmsSend', 'loginSmsVerify', 'loginQrCreate', 'loginQrCheck', 'accountSyncActive'}
SHARE = 'lib/src/detail/detail_shared.dart'
EXPORT = re.compile(r'''^export\s+['"]([^'"]+)['"];''', re.M)
IMPORT = re.compile(r"\bimport\s+['\"][^'\"]*rust/api(?:_all|/\w+)?\.dart['\"]")
RETRY = re.compile(r'\bretryNetwork(?:<[^;()]*>)?\s*\(')


def write_apis():
    root = UI / 'lib/src/rust'
    files = [root / 'api.dart', *sorted((root / 'api').glob('*.dart'))]
    barrel = (root / 'api_all.dart').read_text()
    code = clean_source(barrel)
    exported = {m[1] for m in EXPORT.finditer(barrel) if code.startswith('export', m.start())}
    missing_files = {p.relative_to(root).as_posix() for p in files} - exported
    if missing_files:
        sys.exit(f'write-guard: api_all.dart 漏导出: {sorted(missing_files)}')
    src = '\n'.join(clean_source(p.read_text()) for p in files)
    exports = set(re.findall(r'^Future<[^\n]+?>\s+(\w+)\(', src, re.M))
    booleans = set(re.findall(r'^Future<bool>\s+(\w+)\s*\(', src, re.M))
    required = LOCAL | CLEANUP | {'setLiked', 'shareResource', 'privateSend'}
    missing = (required - booleans) | (OTHER - exports) | (OTHER & booleans)
    if missing:
        sys.exit(f'write-guard: 桥接清单与生成物不一致: {sorted(missing)}')
    return (booleans - LOCAL) | OTHER


def closing_paren(src, start):
    """start 在左括号之后；字符串和注释已抹去。"""
    depth = 1
    for i in range(start, len(src)):
        depth += (src[i] == '(') - (src[i] == ')')
        if depth == 0:
            return i
    return len(src)


def issues(path, text, writes):
    src = clean_source(text)
    # api-coverage 与本门同用 as rust。别名或无前缀的 import 会让两者同时漏报。
    for m in IMPORT.finditer(text):
        if src.startswith('import', m.start()) and not re.match(r'\s*as\s+rust\b', src[m.end():]):
            yield m.start(), '桥接 API 统一 import ... as rust'
    for m in re.finditer(r'\bRustLib\s*\.\s*instance\s*\.\s*api\b', src):
        yield m.start(), '请使用桥接入口，测试通过 initMock 或 hook 注入'
    retries = [(m.end(), closing_paren(src, m.end())) for m in RETRY.finditer(src)]
    for m in RUST_REF.finditer(src):
        name = m[1]
        if name not in writes:
            continue
        if path.startswith(('test/', 'integration_test/')):
            yield m.start(), f'{name}: 测试不得直连写接口（包括 tear-off）'
            continue
        if name == 'shareResource' and path != SHARE:
            yield m.start(), f'{name}: 请走 showResourceShareSheet'
        if any(a <= m.start() < b for a, b in retries):
            yield m.start(), f'{name}: 写操作不得套 retryNetwork'
        # 仅拒绝裸语句；赋值、返回值、条件、传给确认函数的表达式均不在此列。
        if name in CLEANUP or name in OTHER:
            continue
        if not re.search(r'(?:^|[;{}])\s*(?:await\s+)?$', src[:m.start()]):
            continue
        call = re.match(r'\s*\(', src[m.end():])
        if call:
            end = closing_paren(src, m.end() + call.end())
            if re.match(r'\s*;', src[end + 1:]):
                yield m.start(), f'{name}: 不得丢弃写入结果'


def selftest(writes):
    sample = '''// rust.deletePlaylist()
        print("rust.setLiked()"); rust.PodcastRadio();
        final read = rust. /* wrap */ myPlaylists;
        print("${rust.songDetail()}");'''
    if rust_consumers(sample) != {'myPlaylists', 'songDetail'}:
        sys.exit('write-guard 自检失败: FFI 消费者统计')
    cases = [
        ('test/a.dart', 'final f = rust.\n privateSend;', 1),
        ('test/a.dart', 'await rust.setLiked();', 1),
        ('integration_test/a.dart', 'await rust.cloudUpload();', 1),
        ('test/a.dart', 'RustLib.instance.api.crateApiAccountLogout();', 1),
        ('test/a.dart', 'await rust.rememberPlay(song: fake);', 0),
        ('test/a.dart', '''print("${rust.signIn()}");''', 1),
        ('test/a.dart', "import 'src/rust/api_all.dart' as api;", 1),
        ('test/a.dart', "// rust.setLiked()\n print('rust.shareResource()'); rust.songDetail();", 0),
        ('test/a.dart', 'Future<bool> crateApiLibrarySetLiked() async => true;', 0),
        ('lib/a.dart', 'void f() async { await rust.deletePlaylist(); }', 1),
        ('lib/a.dart', 'final ok = await retryNetwork(() => rust.artistSubToggle());', 1),
        ('lib/a.dart', 'await rust.accountSwitch();', 1),
        ('lib/a.dart', 'requireApplied(await rust.setLiked());', 0),
        ('lib/a.dart', 'await rust.setLiked().then(requireApplied);', 0),
        ('lib/a.dart', 'await rust.accountRemove();', 0),
        ('lib/a.dart', 'final ok = await rust.shareResource();', 1),
        (SHARE, 'final ok = await rust.shareResource();', 0),
        ('lib/a.dart', 'await retryNetwork(rust.myPlaylists);\nreturn rust.addToPlaylist();', 0),
    ]
    for path, src, count in cases:
        if len(list(issues(path, src, writes))) != count:
            sys.exit(f'write-guard 自检失败: {src}')


def main():
    writes = write_apis()
    selftest(writes)
    errors = 0
    for folder in ('lib', 'test', 'integration_test'):
        files = [p for p in (UI / folder).rglob('*.dart') if UI / 'lib/src/rust' not in p.parents]
        if not files:
            sys.exit(f'write-guard: ui/{folder} 为空')
        for file in sorted(files):
            path = file.relative_to(UI).as_posix()
            text = file.read_text()
            for pos, message in issues(path, text, writes):
                line = text.count('\n', 0, pos) + 1
                print(f'::error file=ui/{path},line={line}::ui/{path}:{line}: {message}')
                errors += 1
    if errors:
        sys.exit(f'write-guard: {errors} 处违规')
    print(f'write-guard OK: {len(writes)} 个写接口，含正反例自检')


if __name__ == '__main__':
    main()
