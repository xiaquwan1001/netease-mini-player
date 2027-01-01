import 'rust/api_all.dart' as rust;
import 'i18n/i18n.dart';

/// 错误 kind 的文本名, 与 Rust 侧 `ncm_provider::ProviderErrorKind::as_str` 一致:
/// network / auth / riskControl / notFound / unsupported / forbidden / internal。
///
/// 跨桥之后 Dart 拿到的是结构化的 [rust.FfiError](kind/retryable/detail 三个字段),
/// 不用再靠文本前缀猜; 下面这些字符串解析**只为兼容老路径**(测试里手工构造的
/// `Exception('[network] ...')`、以及不会进 FfiError 的本地异常)。
const _kindNetwork = 'network';
const _kindForbidden = 'forbidden';
const _kindAuth = 'auth';
const _kindRiskControl = 'riskControl';
const _kindInternal = 'internal';
const _kindNotFound = 'notFound';
const _kindUnsupported = 'unsupported';

/// 取错误 kind: [rust.FfiError] 直接读字段, 其它异常兜底解析 `[kind]` 前缀。
String? errorKind(Object? e) {
  if (e is rust.FfiError) return e.kind;
  final m = RegExp(r'\[(\w+)\]').firstMatch(e?.toString() ?? '');
  return m?.group(1);
}

/// 把异常渲染成与 Rust 侧 `Display` 一致的文本(`[kind] detail`),
/// 便于日志/兜底文案继续可读; 非 FfiError 一律走 `toString()`(行为不变)。
String describeError(Object? e) {
  if (e is rust.FfiError) return '[${e.kind}] ${e.detail}';
  return e.toString();
}

/// 网络类错误(移动网络抖动/切网时常见 connection reset / os error 104)。
bool isNetworkError(Object? e) => errorKind(e) == _kindNetwork;

/// 是否值得重试: 结构化错误直接看 provider 给的 `retryable`(只有网络抖动类为 true),
/// 老字符串路径仍按 `[network]` 前缀判断。鉴权/风控/无版权一律立刻抛出。
bool isRetryableError(Object? e) {
  if (e is rust.FfiError) return e.retryable;
  return isNetworkError(e);
}

/// 布尔写入只有 true 才算成功；false 与异常走同一条回滚路径，不做自动重试。
void requireApplied(bool applied) {
  if (!applied) throw const _WriteNotApplied();
}

class _WriteNotApplied implements Exception {
  const _WriteNotApplied();

  @override
  String toString() => tr('操作未生效, 请稍后重试');
}

/// 写请求可能已送达，不能谎称已重试，或引导用户直接重复提交。
String friendlyWriteError(Object e) =>
    isNetworkError(e) ? tr('网络不稳定，请先确认操作是否已生效') : friendlyError(e);

/// 给"读类"操作(搜索/取链/歌单/红心列表)套一层退避重试。
/// 写类操作(收藏)默认不重试, 避免重复副作用。
Future<T> retryNetwork<T>(
  Future<T> Function() op, {
  int attempts = 3,
  Duration delay = const Duration(milliseconds: 500),
  Future<void> Function(Duration)? sleep,
}) async {
  final wait = sleep ?? (Duration d) => Future<void>.delayed(d);
  var tries = 0;
  while (true) {
    try {
      return await op();
    } catch (e) {
      tries += 1;
      if (!isRetryableError(e) || tries >= attempts) rethrow;
      await wait(delay * tries);
    }
  }
}

/// 给用户看的错误文案: 网络问题不要甩整串 os error 给他。
///
/// 按 [rust.FfiError.kind] 决策(不再靠 contains 猜), 用户可见文案与改造前一致:
/// - network: 统一"网络不稳定, 已自动重试仍失败, 请稍后重试"
/// - forbidden: "对方设置了隐私"(关注/粉丝列表不可见等), Rust 侧 detail
///   已经是能直接读的中文, 不要把内部 kind 前缀露给用户(用户反馈看到的
///   "[internal]code=400" 就是这类)
/// - riskControl: 网易云的**人机验证/风控**(典型 `code=-462 请完成验证操作`)。
///   这不是客户端坏了, 也不是没网: 用户能做的就是换网络/登录后再试, 所以文案要给
///   这两条出路(2026-11-23 实测: 校园 NAT 出口被 -462, 手机流量直连正常)。
/// - auth: 统一中性引导。detail 是后端内部文本(`[auth] Unknown error` 这种),
///   对用户没有任何信息量, 露出来只会让人以为客户端坏了(2026-11-18 用户反馈
///   推荐页把 `[auth] Unknown error` 直接当成错误占位)。页面上"需登录才有的
///   内容"还应该在未登录时直接隐藏(见 recommend_view 的登录态门), 这里是兵底。
/// - internal/notFound/unsupported: 统一中性文案, 不露内部 kind 前缀
///   (2026-11-24 审计 P1: 这三个 kind 之前落到 describeError 原文)。
/// - 真正的未知 kind: 保留 `[kind] detail` 原文, 方便定位问题
String friendlyError(Object e) {
  final kind = errorKind(e);
  if (kind == _kindNetwork) {
    return tr('网络不稳定, 已自动重试仍失败, 请稍后重试');
  }
  if (kind == _kindAuth) {
    return tr('需要登录后才能查看');
  }
  if (kind == _kindForbidden) {
    final detail =
        (e is rust.FfiError
                ? e.detail
                : e.toString().split('[$_kindForbidden]').last)
            .trim();
    return detail.isEmpty ? tr('没有权限查看') : detail;
  }
  if (kind == _kindRiskControl) {
    final detail =
        (e is rust.FfiError
                ? e.detail
                : e.toString().split('[$_kindRiskControl]').last)
            .trim();
    final hint = tr('被网易云安全风控拦截(需人机验证): 换网络(如手机流量)或登录后再试');
    return detail.isEmpty ? hint : '$hint\n$detail';
  }
  // map_code 的兜底臂与全部未知码都落 internal, 是用户最可能撞到的 kind ——
  // 不能再把 `[internal] code=500` 原文甩给用户(2026-11-18/24 两轮同类反馈)。
  if (kind == _kindInternal) {
    return tr('服务开小差了, 请稍后再试');
  }
  if (kind == _kindNotFound) {
    return tr('内容不存在或已下架');
  }
  if (kind == _kindUnsupported) {
    return tr('当前版本不支持该功能');
  }
  return describeError(e);
}
