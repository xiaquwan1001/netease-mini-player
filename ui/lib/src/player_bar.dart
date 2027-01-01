/// 常驻播放条(排版 + 与宿主的契约)。
///
/// **桌面右键契约(接线方 = HomePage / 车道 D)**: [PlayerBarActions.onMenu] 是
/// **可选**回调, 语义 = 「对当前曲目打开**现有的**歌曲操作 sheet」—— 与
/// `song_tile.dart` 列表行的长按/右键同一个入口(`showSongActionsSheet`),
/// 播放条不新写一份菜单, 只把**封面**与**信息区**的 `onSecondaryTap` 转给它。
/// 接线方负责: `onMenu: () { final song = <当前曲目>; if (song != null) showSongActionsSheet(...); }`。
/// 不传 = 右键没有任何反应(既有行为); 因此它是可选字段, 既有构造点不用改。
library;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'cover_art.dart';
import 'format.dart' show formatDurationClock;
import 'layout.dart'
    show
        LayoutTier,
        kPagePadding,
        kPlayerBarAlbumMinWidth,
        kPlayerBarEdgeInset,
        kPlayerBarRoomyWidth,
        kRowTitleGap,
        layoutTierFor;
import 'local_audio.dart' show isLocalAudioTrackId;
import 'platform.dart' show currentProcessPlatform;
import 'platform_capabilities.dart' show PlatformCapabilities;
import 'platform_is.dart' show isAndroidPlatform;
import 'playback.dart';
import 'player_volume_button.dart';
import 'queue.dart' show PlayMode;
import 'rust/api_all.dart' as rust;
import 'stream_note.dart' show currentStreamNote, StreamNote;
import 'i18n/i18n.dart';

/// 常驻播放条的不可变数据快照。
///
/// HomePage 每次 build 生成一份; 与上一份相等时 ValueNotifier 不通知,
/// 播放条因此只在"数据真的变了"时才重建(回调集合另行经 [PlayerBarActions] 投递)。
class PlayerBarData {
  const PlayerBarData({
    required this.player,
    required this.current,
    required this.liked,
    required this.queueIndex,
    required this.queueLength,
    required this.dragMax,
    required this.dragMs,
    this.mode = PlayMode.repeatAll,
    this.heartActive = false,
    this.fmActive = false,
  });

  final PlayerView player;
  final rust.SongDto? current;
  final bool liked;

  /// 当前曲在队列里的序号(1 起)与队列长度
  final int queueIndex;
  final int queueLength;

  /// 拖动中冻结的量程与位置(null = 跟随播放状态)
  final double? dragMax;
  final double? dragMs;

  /// 播放顺序(只有 4 档; 引导态不在里面)
  final PlayMode mode;

  /// 心动模式引导态(火焰图标; 播放顺序按钮此时 = 退出引导回到列表循环)
  final bool heartActive;

  /// 私人FM 引导态(广播图标; 同上)
  final bool fmActive;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlayerBarData &&
        other.liked == liked &&
        other.queueIndex == queueIndex &&
        other.queueLength == queueLength &&
        other.dragMax == dragMax &&
        other.dragMs == dragMs &&
        other.mode == mode &&
        other.heartActive == heartActive &&
        other.fmActive == fmActive &&
        other.player.seekable == player.seekable &&
        _playerEquals(other.player, player) &&
        identical(other.current, current);
  }

  @override
  int get hashCode => Object.hash(
    liked,
    queueIndex,
    queueLength,
    dragMax,
    dragMs,
    mode,
    heartActive,
    fmActive,
    player.trackId,
    player.playing,
    player.positionMs,
    player.durationMs,
    player.volume,
    player.seekable,
    identityHashCode(current),
  );

  static bool _playerEquals(PlayerView a, PlayerView b) =>
      a.trackId == b.trackId &&
      a.playing == b.playing &&
      a.positionMs == b.positionMs &&
      a.durationMs == b.durationMs &&
      a.volume == b.volume &&
      a.seekable == b.seekable &&
      a.pendingSeekMs == b.pendingSeekMs;

  /// 进度条能不能拖: 有量程就可拖。
  ///
  /// 桌面「边下边播」期 [PlayerView.seekable] 为 false, 但 P-10 方案 B 之后 Rust 侧不再直接
  /// 拒绝 —— 它会把这次跳转**登记成待跳**(`pending_seek_ms`), 缓存完成后换源重建解码器再跳。
  /// 所以 UI 不能再用 seekable 提前把进度条钉死(那会变成「明明能排队却不让拖」);
  /// 真正不可跳(下载失败)只在 seek 结果里回传 `seek_error`, 由页面 toast 如实告知。
  bool get canSeek => player.durationMs > BigInt.zero;

  /// 已登记的待跳位置(null = 没有挂起的跳转)。播放条据此把拇指停在待跳点并在信息行
  /// 显示「已排队→mm:ss」, 而不是停在一个之后会被换源改掉的位置上。
  BigInt? get pendingSeekMs => player.pendingSeekMs;
}

/// 常驻播放条的回调集合: 不可变, 同一实例跨帧复用(HomePage 建一次后不再变)。
class PlayerBarActions {
  const PlayerBarActions({
    required this.onSeekStart,
    required this.onSeekChanging,
    required this.onSeekEnd,
    required this.onToggleLyrics,
    required this.onOpenDetail,
    required this.onToggleLike,
    required this.onToggle,
    required this.onPrevious,
    required this.onNext,
    required this.onCycleMode,
    required this.onOpenQueue,
    this.onMenu,
  });

  final void Function(double ms) onSeekStart;
  final void Function(double ms) onSeekChanging;
  final void Function(double ms) onSeekEnd;
  final VoidCallback onToggleLyrics;

  /// 点封面 = 进入播放详情(歌词页). 之前是打开专辑预览, 用户要求改为详情页;
  /// 专辑仍然可以从歌曲"..."菜单里的「专辑信息」进.
  final VoidCallback onOpenDetail;
  final VoidCallback onToggleLike;
  final VoidCallback onToggle;

  /// 上一首(播放条左侧控制组的一员)
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  /// 播放顺序轮转: 列表循环 → 单曲 → 顺序 → 随机 → 列表循环(**只有 4 档**,
  /// 见 `home/queue_sheet_controller.dart` 的 `cycleMode`)。
  /// 心动/私人FM 不在轮转里(它们有自己的入口与续播逻辑); 处于引导态时这个按钮
  /// 的语义 = 「退出引导回到列表循环」, 图标由 [PlayerBarData.heartActive] /
  /// [PlayerBarData.fmActive] 换成火焰/广播。
  final VoidCallback onCycleMode;

  /// 打开播放队列面板(播放条右侧)
  final VoidCallback onOpenQueue;

  /// 桌面右键(封面 / 信息区)= 打开**现有的**歌曲操作 sheet(见文件头契约)。
  ///
  /// null(默认)= 右键无动作。语义与 `song_tile.dart` 列表行的右键完全同一入口,
  /// 播放条只负责把命中区上的 `onSecondaryTap` 转出来, 接线在 HomePage。
  final VoidCallback? onMenu;
}

/// 播放顺序图标/文案: 通知栏、播放条、详情页共用一份口径。
final Map<PlayMode, IconData> playModeIcons = {
  PlayMode.repeatAll: Icons.repeat,
  PlayMode.repeatOne: Icons.repeat_one,
  PlayMode.sequence: Icons.playlist_play,
  PlayMode.shuffle: Icons.shuffle,
};

Map<PlayMode, String> get playModeLabels => <PlayMode, String>{
  PlayMode.repeatAll: tr('列表循环'),
  PlayMode.repeatOne: tr('单曲循环'),
  PlayMode.sequence: tr('顺序播放'),
  PlayMode.shuffle: tr('随机播放'),
};

/// 宽档播放条是否追加「专辑名」—— 文案分档里「空间还有」的唯一判据。
///
/// 两条同时成立才加:
///   · 档位是宽档(>= [kWideMinWidth]): 中/窄档按用户口径根本不放专辑名;
///   · 信息块(封面与右侧控件之间那一段)实测可用宽 >= [kPlayerBarAlbumMinWidth]。
///
/// 可用宽由播放条的 LayoutBuilder 给出, 不是窗口宽: 窗口再宽, 若壳层把播放条
/// 塞进窄容器, 也不该硬塞专辑名(那时专辑名只会变成一串省略号)。
bool playerBarShowsAlbum({
  required LayoutTier tier,
  required double infoWidth,
}) {
  if (tier != LayoutTier.wide) return false;
  if (infoWidth.isNaN) return false;
  if (!infoWidth.isFinite) return true;
  return infoWidth >= kPlayerBarAlbumMinWidth;
}

/// 测试注入: 在桌面宿主上强制按「非桌面」(手机)判定。
///
/// 与 `platform_is.dart` 的 `debugForceAndroid` 同形: widget 测试跑在 Linux 宿主机上,
/// `Platform.isLinux` 恒为 true, 想验「手机全屏页仍让导航让位」就只能靠它。用完复位。
@visibleForTesting
bool debugForceNonDesktopPlatform = false;

/// 当前进程是不是「桌面版」(Linux / Windows / macOS)。
///
/// 用户口径(2026-11-18): **桌面版**底部播放栏不要显示当前曲在队列的排位(2/35);
/// 手机端(Android)保留。判据只看平台, 不看窗口宽度 —— 桌面窗口拖窄了仍然是桌面版。
bool get isDesktopPlatform =>
    !debugForceNonDesktopPlatform &&
    !kIsWeb &&
    PlatformCapabilities.isDesktopTarget(currentProcessPlatform);

/// 播放条是否显示队列排位 `N/M`。
///
/// 抽成纯函数: 只吃平台布尔, 与宽度/档位无关, 便于单测(见 player_bar_tiers_test)。
/// 桌面隐藏的理由: 排位在桌面窗口里多是 "5/12" 这种噪音 —— 队列顺序在队列面板里
/// 看更准, 播放条第二行的位置/时长与「已排队→mm:ss」才是当下要的信息。
bool playerBarShowsQueueIndex({required bool isDesktop}) => !isDesktop;

/// 常驻播放条: 从 HomePage.bottomNavigationBar 上移到根布局(见 [PlayerBarHost])。
///
/// 数据([PlayerBarData])与回调([PlayerBarActions])全部由 _HomePageState 注入
/// (播放状态与队列只有一份, 在那边), 这里只负责排版,
/// 方便被根布局在任意路由之上渲染。
/// 把窄档封面**精确居中到自己的槽位中心**。
///
/// 为什么不是 `Center(child: builder(c))`: `Center` 按**子件实测宽**居中, 而
/// [CoverArt] 的宽就是它的 `size` —— 只要 size 与槽宽差一个偶数 dp(240dp 屏上
/// 槽宽 33.71 ⇒ size 33.71, 而 48 高的控件行里其他元素是 34), 图形中心就会与槽
/// 中心差开, “中心间距全等”在**图形**层面就不成立了(槽位自己是等宽的)。
/// 这里把可用宽**强制传给图形**(宽高取同一个值 = [playerBarCoverSize]), 图形宽 ==
/// 可用宽 ⇒ 它的中心恒等于槽位中心, 与屏宽/字号无关。
class _SlotCentered extends StatelessWidget {
  const _SlotCentered({required this.builder, required this.slotWidth});

  final Widget Function(double slotWidth) builder;
  final double slotWidth;

  @override
  Widget build(BuildContext context) {
    final size = playerBarCoverSize(slotWidth);
    return Center(
      child: SizedBox(width: size, height: size, child: builder(size)),
    );
  }
}

/// 拖进度条失败的提示。getter 而不是 final：切语言后要读新文案。
String get seekFailedHint => tr('跳转没生效：当前音源暂不可跳转');

/// 进度条的**命中高度与盒高**。视觉仍是 2dp 轨道 + 10dp 拇指(见 [_ProgressSlider])。
///
/// 20dp 高的横条单手/走路时极难点中(2026-11-26 安卓交互审计 P2#4), 32 是在
/// 「目测高度只有占用高度的 1/3」(2026-11-26 用户反馈: 48dp 盒里只有一条 2dp 轨道,
/// 上下各 19dp 看起来全是浪费的留白) 与触控可用性之间取的新值: 轨道仍画在盒的
/// 垂直中心, 上下各 15dp 是**真**命中带(点上去真的 seek, 不是 `Slider.padding`
/// 撑出来的空白, 见 [_ProgressSlider] 的注释)。代价是播放条总高 98 → 82dp。
const double kProgressHitHeight = 32;

/// 播放条控件行的**命中高度**(封面与 6 个图标按钮共用一个数字)。
///
/// 与 [kProgressHitHeight] 是两个独立口径: 32 是进度条那种“只有上下留白”的
/// 细条能接受的值; 封面/按钮是**图形本体就有 40/38dp** 的东西, 它们的行高由
/// 图形自己撑出来(40 + 上下各 4), 不是留白 —— 收到 32 会把 40dp 的封面/播放键
/// 压到裁切。2026-11-26 安卓交互审计 P2#4 定下的“>= 48”不因此回退。
const double kBarIconHitHeight = 48;

/// 封面图形(40)与控件行命中高度([kBarIconHitHeight])之间的上下呼吸量。
///
/// 不是新 token: 它 = ([kBarIconHitHeight] - 40) / 2, 写常量是为了不拿 40 去反推。
const double kCoverHitPadding = 4;

/// 窄档播放条封面的**图形边长**: `min([kCoverGraphicSize], 槽位可用宽)`。
///
/// 窄档一行是 7 个等宽槽位, 300dp 屏上槽宽≈41.7dp: 写死 40 在 240dp 等极窄屏上
/// 会把封面撑出槽位(要么溢出、要么裁切), 所以按实际槽位宽夹紧。抽成纯函数是为了
/// 能直接单测边界, 不必靠渲染反推。
const double kCoverGraphicSize = 40;

/// 见 [kCoverGraphicSize]: 按可用宽返回封面图形边长(拿不到有限宽时给基准值)。
double playerBarCoverSize(double availableWidth) {
  if (!availableWidth.isFinite || availableWidth.isNaN) {
    return kCoverGraphicSize;
  }
  return availableWidth < kCoverGraphicSize
      ? availableWidth
      : kCoverGraphicSize;
}

class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({
    super.key,
    required this.data,
    required this.actions,
    required this.absorbBottomInset,
    this.desktopPlatformOverride,
  });

  final PlayerBarData data;
  final PlayerBarActions actions;

  /// 桌面平台判定的注入口(null = 按当前进程平台, 见 [isDesktopPlatform])。
  ///
  /// 只在测试里用: widget 测试跑在 Linux 宿主机上, 若要验「手机端仍显示队列排位」
  /// 就必须能把平台钉成非桌面, 否则同一份断言只能取一头。
  final bool? desktopPlatformOverride;

  /// 没有底部导航时自己吃掉系统手势区(有导航时由 NavigationBar 的 SafeArea 负责)
  final bool absorbBottomInset;

  /// 播放条上的紧凑图标按钮: 高 **48** + 宽 `min([size], 槽位宽)` + 无内边距。
  ///
  /// 高度 48 是 2026-11-26 安卓交互审计 P2#4 定下的(34/38dp 的方形命中区单手/走路时
  /// 极容易点空)。不能只改 `constraints`: visualDensity.compact 会把最小尺寸再减 8、
  /// `tapTargetSize.padded` 会把命中区撑成 48×48(宽度一起变), 所以这里显式关掉这两条,
  /// 让尺寸**只**由 [size] 与 48 决定。
  ///
  /// [maxWidth] 是窄档的**槽位宽**(中/宽档传 null = 不限)。为什么要限: 一排 7 个
  /// 等宽槽位在 300dp 上只有 41.7dp, 而按钮本体写死 34/38 ⇒ 6×34+38 = 242 > 6×41.7
  /// = 250.3 时不溢出, 但**再窄一点**的屏(240dp: 槽 33.7 < 34)就会整行横向溢出,
  /// 而 Row 的溢出不会自动缩 —— 它把后面的子件整段**往左挤**, 于是播放键看着就偏了
  /// (实测 240~300dp 这一段上播放键中心比槽位中心偏 1~10dp, 用户看到的就是“播放键
  /// 偏右”)。传上限后按钮宽 = `min(size, 槽宽)`, 永远装得下。
  ///
  /// 300dp 上 `41.7 > 38 ≥ 34` ⇒ 宽度与改动前完全一致(34/38), 零视觉变化。
  Widget _barIcon({
    required String tooltip,
    required Widget icon,
    required VoidCallback? onPressed,
    double size = 34,
    double? maxWidth,
  }) {
    // `size` 既是图标边长也是按钮盒宽(图标 38 时**恰好**装满 —— 见下面 `width`)。
    // 必须夹到槽宽以内: 38 的图标装在宽 38 的盒里会上报**图标行高**那么宽
    // (pause_circle 的 advance ≈ 48.6), Row 于是从这一槽开始把后面的槽整体右推,
    // 播放键看着就「偏右」(实测 300dp 上偏 41.7dp)。上限是**布局**宽度, Material 把
    // 盒夹到 41.7 后再居中那颗 48.6 的 glyph, 视觉尺寸仍是 38。
    final width = maxWidth == null || maxWidth > size ? size : maxWidth;
    return IconButton(
      tooltip: tooltip,
      // 图标自己钉成 size × size: Icon 会按**字形 advance** 上报宽度(pause_circle
      // 38 号字上报 ≈48.6), 那一槽就会把后面的槽整体右推 ⇒ 「播放键偏右」。
      icon: SizedBox(width: size, height: size, child: icon),
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.standard,
      style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      constraints: BoxConstraints.tightFor(width: width, height: 48),
    );
  }

  /// 窄档(手机竖屏)的一个**等宽槽位**: `Expanded(flex: 1)` + 内容居中。
  ///
  /// 口径(2026-11-26 用户反馈「封面与按钮之间一大片空白、播放键偏右」):
  /// 整行 = 7 个等宽槽位, 槽宽 = (可用宽 - 左右留白) / 7, 元素在各自槽位里**水平
  /// 居中** ⇒ 相邻元素中心间距全等(= 槽宽), 播放键是第 4 个 ⇒ 中心严格落在播放条
  /// 水平中心。槽内不再插任何 `Spacer` / `SizedBox` 间隔 —— 间隔由「均分」本身
  /// 给出, 这才叫均匀等距。
  ///
  /// **槽宽必须传下去**: 子件不能比槽宽(否则 Row 溢出、后续子件整体左移, 居中就
  /// 假了), 所以这里用 LayoutBuilder 把实测槽宽交给按钮([_barIcon] 的 `maxWidth`)
  /// 与封面([playerBarCoverSize])。居中显式写 [Alignment.center] —— [Align] 的
  /// `alignment` **默认是 centerLeft**, 不写就等于“靠左”。
  Widget _barSlot({required Widget Function(double slotWidth) builder}) =>
      Expanded(
        flex: 1,
        child: LayoutBuilder(
          builder: (context, c) =>
              Align(alignment: Alignment.center, child: builder(c.maxWidth)),
        ),
      );

  /// 窄档槽位里的**可点内容**: 撑满整槽宽的透明手势层(封面用)。
  ///
  /// 为什么不能像中/宽档那样只给 `CoverArt` 套一层 `Padding`:
  /// 窄档槽位只有 (300 - 2×[kPlayerBarEdgeInset]) / 7 ≈ 41.7dp, 而旧的封面命中盒是
  /// 8+40+4 = 52dp 宽, 塞不进去(要么溢出、要么被压扁)。改成「把槽宽当布局约束传下
  /// 去 + 图形按槽位算」后(见 [playerBarCoverSize]):
  ///   · 手势盒 = 整槽宽 × [kBarIconHitHeight] 高、且**占满整槽**(`HitTestBehavior
  ///     .translucent` 让落在封面圆角外的透明区也算命中 —— 命中带是**真**的);
  ///   · 图形在槽位里**居中**(与 6 个图标按钮同一口径) —— 7 个元素全部居中于各自
  ///     等宽槽位, 中心间距才全等于槽宽。旧的窄档封面靠 `Padding fromLTRB(8,4,4,4)`
  ///     偏左, 那 8dp 左内边距就是「封面与按钮之间一大片空白」的一半来源, 已随之取消;
  ///   · 图形本体 = `min(40, 槽宽)` ⇒ 300dp 上仍是 40(视觉零变化), 240dp 极窄屏
  ///     上自动降到≈ 33.7,**永远不裁切**;
  ///   · 尺寸自己**不往行里上报**(高度由 `tightFor` 定、宽度由子件在约束内取),
  ///     所以极端窄屏上“槽宽 < 40”只会让图形变小, 不会报 overflow;
  ///   · 代价: 封面的**中心**比槽位中心偏左最多约 10dp(旧实现本来就靠 `Padding
  ///     fromLTRB(8,4,4,4)` 故意偏左), 所以封面中心不参与「中心间距全等」那条断言。
  Widget _tapSlot({
    required VoidCallback? onTap,
    required VoidCallback? onSecondaryTap,
    required Widget Function(double slotWidth) builder,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final slotWidth = constraints.maxWidth;
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onTap,
            onSecondaryTap: onSecondaryTap,
            behavior: HitTestBehavior.translucent,
            child: ConstrainedBox(
              // 整槽宽 × 一整行高就是命中盒;高度向上取整到 48, 不裁切内容。
              constraints: BoxConstraints.tightFor(
                width: slotWidth,
                height: kBarIconHitHeight,
              ),
              child: Padding(
                // 命中高度靠这一点呼吸带(40 + 2×4 = 48);横向不加内边距
                // (整槽宽就是命中宽)。
                padding: const EdgeInsets.symmetric(vertical: kCoverHitPadding),
                child: _SlotCentered(slotWidth: slotWidth, builder: builder),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 红心(喜欢/取消喜欢)。图标尺寸与颜色是既有口径, 抽出来只为让窄/宽两档
  /// 共用同一份定义(顺序重排时不会改一处漏一处)。
  Widget _likeButton(
    BuildContext context, {
    required bool liked,
    double? maxWidth,
  }) => _barIcon(
    tooltip: liked ? tr('取消喜欢') : tr('喜欢'),
    icon: Icon(
      liked ? Icons.favorite : Icons.favorite_border,
      size: 22,
      color: liked ? Theme.of(context).colorScheme.primary : null,
    ),
    onPressed: isLocalAudioTrackId(data.current?.id)
        ? null
        : actions.onToggleLike,
    maxWidth: maxWidth,
  );

  /// 播放顺序轮转按钮(含心动/私人FM 引导态的专属图标与文案)。
  Widget _modeButton(BuildContext context, {double? maxWidth}) => _barIcon(
    tooltip: data.fmActive
        ? tr('私人FM(点击返回列表循环)')
        : data.heartActive
        ? tr('心动模式(点击返回列表循环)')
        : trArgs('播放顺序: {0}', <Object?>[playModeLabels[data.mode] ?? '']),
    icon: Icon(
      // 全 App 统一: 心动 = local_fire_department(与推荐页入口同图),
      // 私人FM = radio(与推荐页「私人FM」卡片同图)。
      // auto_awesome 归「每日推荐」独占, 不再两种语义共用一个图标。
      data.fmActive
          ? Icons.radio
          : data.heartActive
          ? Icons.local_fire_department
          : (playModeIcons[data.mode] ?? Icons.repeat),
      size: 22,
    ),
    onPressed: actions.onCycleMode,
    maxWidth: maxWidth,
  );

  /// 播放/暂停。**触感是既有行为**, 不能在新顺序里弄丢(仅 Android)。
  Widget _playButton(BuildContext context, {double? maxWidth}) => _barIcon(
    tooltip: data.player.playing ? tr('暂停') : tr('播放'),
    icon: Icon(
      data.player.playing ? Icons.pause_circle : Icons.play_circle,
      size: 38,
    ),
    // 播放/暂停是全条最高频的触摸动作: 按下时给一次轻触感
    // (仅 Android; 桌面不震动, 也不该假装有 —— 见 isAndroidPlatform)
    onPressed: () {
      if (isAndroidPlatform) HapticFeedback.selectionClick();
      actions.onToggle();
    },
    size: 38,
    maxWidth: maxWidth,
  );

  /// 上一首 / 下一首(同一对入口, 按 [next] 取一侧)。
  Widget _skipButton({required bool next, double? maxWidth}) => _barIcon(
    tooltip: next ? tr('下一首') : tr('上一首'),
    icon: Icon(next ? Icons.skip_next : Icons.skip_previous, size: 26),
    onPressed: next ? actions.onNext : actions.onPrevious,
    maxWidth: maxWidth,
  );

  @override
  Widget build(BuildContext context) {
    // 宽度用**实测可用宽**, 不是窗口宽: 宽档 Rail 在场时播放条挂在右列,
    // 实际宽 = 窗口宽 - kRailWidth —— 用窗口宽会在 900~980 之间错判档位
    // (窗口 950: 窗口宽算宽档, 播放条实际只有 870 = 中档)。
    // 取不到有限宽(被塞进横滑容器)时才回落到窗口宽。
    return LayoutBuilder(
      builder: (context, constraints) => _buildBar(
        context,
        constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width,
      ),
    );
  }

  Widget _buildBar(BuildContext context, double width) {
    final player = data.player;
    final current = data.current;
    final liked = data.liked;
    final dur = player.durationMs.toDouble();
    // 拖动中冻结量程: 自动续播会让 duration 突跳
    final maxMs = data.dragMax ?? (dur <= 0 ? 1.0 : dur);
    // 拇指位置优先级: 正在拖 → 已登记的待跳点(P-10 方案 B: 缓存完成后会跳到这里) → 当前进度。
    // 少了中间这档, 渐进期排队后拇指会继续跟着旧解码器往前走, 看起来像「没接受这次跳转」。
    final pos =
        (data.dragMs ??
                data.pendingSeekMs?.toDouble() ??
                player.positionMs.toDouble())
            .clamp(0.0, maxMs);
    // 待跳位置(信息行「已排队→mm:ss」用; null = 没有挂起的跳转)
    final queued = data.pendingSeekMs;
    // 留白按宽度分两档(口径与理由见 layout.dart「常驻播放条的横向口径」):
    // 窄屏沿用手机预算的留白 [kPlayerBarEdgeInset](改成 12 在 300dp 上会把信息行
    // 挤到 0); 宽屏(桌面窗口/平板)用 [kPagePadding], 否则控件会转成一坨贴在窗口
    // 右下角(2026-11-18 用户反馈)。
    // 文案与留白共用同一套档位口径(layout.dart: 窄 < 600 <= 中 < 900 <= 宽),
    // 不再自造阈值。
    final tier = layoutTierFor(width);
    final compact = tier == LayoutTier.compact;
    // roomy 与 compact 同界(kPlayerBarRoomyWidth == kCompactMaxWidth), 但语义不同:
    // roomy 只管留白/控件间隔, 档位管文案。两者都从 width 算, 不会再分叉。
    final roomy = width >= kPlayerBarRoomyWidth;
    final edge = roomy ? kPagePadding : kPlayerBarEdgeInset;
    // 控件间隔只在**中/宽档**用; 窄档不插间隔(行是 7 个等宽槽位, 见 [_barSlot])。
    // 0 = 不加占位(SizedBox 宽度 0 会留一个无意义的 RenderBox)
    final gap = roomy ? kRowTitleGap : 0.0;
    // 队列排位只给手机端(判据与理由见 [playerBarShowsQueueIndex])。
    final showQueueIndex = playerBarShowsQueueIndex(
      isDesktop: desktopPlatformOverride ?? isDesktopPlatform,
    );
    // 窄档的等宽槽位(顺序 = 封面/红心/上一首/播放/下一首/播放顺序/队列 [+ 宽档音量])。
    // 音量**只在宽档**渲染(见下方控件区的口径), 而宽档不排槽位 ⇒ 槽位数恒为 7(奇数),
    // 播放键又是第 4 个 ⇒ 它的中心**就是**播放条的水平中心(见 [_barSlot])。
    //
    // 为什么不是「红心/播放顺序/上一首/播放/下一首/队列」那种直觉顺序: 那样左边有
    // 4 个元素、右边只有 2 个, 播放键会落在第 5 个槽位(偏右一整槽 ≈ 41.7dp)。用户
    // 口径是「播放键居中, 左右是切歌, 最右是播放列表」, 所以把**多出来的两个按钮**
    // (红心放左边、播放顺序放队列前面)拆到两侧: 左 = 封面 + 红心 + 上一首,
    // 右 = 下一首 + 播放顺序 + 队列(2026-11-26 用户明确允许移动这两个的排位)。
    final compactSlots = compact
        ? <Widget>[
            _barSlot(
              builder: (slotWidth) => _tapSlot(
                onTap: actions.onOpenDetail,
                onSecondaryTap: actions.onMenu,
                builder: (w) => CoverArt(
                  url: current?.coverUrl,
                  size: playerBarCoverSize(w),
                  radius: 6,
                ),
              ),
            ),
            _barSlot(
              builder: (slotWidth) =>
                  _likeButton(context, liked: liked, maxWidth: slotWidth),
            ),
            _barSlot(
              builder: (slotWidth) =>
                  _skipButton(next: false, maxWidth: slotWidth),
            ),
            _barSlot(
              builder: (slotWidth) => _playButton(context, maxWidth: slotWidth),
            ),
            _barSlot(
              builder: (slotWidth) =>
                  _skipButton(next: true, maxWidth: slotWidth),
            ),
            _barSlot(
              builder: (slotWidth) => _modeButton(context, maxWidth: slotWidth),
            ),
            _barSlot(
              builder: (slotWidth) => _barIcon(
                tooltip: tr('播放队列'),
                icon: const Icon(Icons.queue_music, size: 22),
                onPressed: actions.onOpenQueue,
                maxWidth: slotWidth,
              ),
            ),
          ]
        : const <Widget>[];
    return Material(
      // 8 → 4(2026-12-03): 播放条与底部导航现在是**相邻**的两块(不再是漂浮在一条
      // 大留白上的孤岛), 原来 8 那一档阴影会把两者之间刻出一道深沟, 观感就是
      // 「悬浮」。4 仍高于下方导航栏的默认 3(M3 NavigationBar), 层次还在但不像浮岛。
      elevation: 4,
      // 有底部导航时, 底部的系统安全区由 NavigationBar 自己的 SafeArea 负责,
      // 这里再吃一次 bottom inset 会在播放条与底栏之间留出一条空白(R4);
      // 二级页上没有导航栏, 就得自己吃掉这块(否则被系统手势条压住一条)。
      child: SafeArea(
        // top: false —— 这一条是回归根因: 播放条现在挂根布局上(Navigator 之外),
        // 根 MediaQuery.padding.top 还是状态栏高度; 若 SafeArea 默认 top: true,
        // 播放条顶部会多出一条等于状态栏高度的空白带(bar 变高 ⇒ 挤压内容区)。
        // 状态栏安全区由页面自己的 AppBar/body Padding 负责。
        top: false,
        bottom: absorbBottomInset,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: edge),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 进度条: 用户反馈"占的高度远大于视觉高度"。视觉仍只有 2dp 轨道 + 10dp 拇指,
              // 命中带 = 外层盒高 = [kProgressHitHeight](为什么能从 48 降到 32,
              // 以及为什么命中带必须是真轨道而不是 `Slider.padding` 撑的空白,
              // 见 [_ProgressSlider] 的注释)。
              // token-ok: 盒高走常量, 不直写数字
              SizedBox(
                height: kProgressHitHeight,
                child: _ProgressSlider(
                  value: pos,
                  max: maxMs,
                  label: formatDurationClock(BigInt.from(pos.round())),
                  onChangeStart: data.canSeek ? actions.onSeekStart : null,
                  onChanged: data.canSeek ? actions.onSeekChanging : null,
                  onChangeEnd: data.canSeek ? actions.onSeekEnd : null,
                ),
              ),
              // 歌曲信息与播放控制同排(用户明确要求合并)。
              //
              // 横向排版按档位分**两套**, 顺序两套相同(左→右): 封面 → 红心 → 上一首
              // → 播放/暂停 → 下一首 → 播放顺序 → 播放队列(队列永远最右), 宽档末尾再追加
              // 音量(2026-11-26 用户口径: 「播放键居中, 左右是切歌, 最右是播放列表」;
              // 多出来的红心/播放顺序被拆到播放键两侧, 见 compactSlots 的注释):
              //   · 窄档(手机竖屏): [kBarIconHitHeight] 高的一行 = 7 个**等宽槽位**,
              //     槽内居中 ⇒ 均匀等距 + 播放键严格居中, 见 [_barSlot];
              //   · 中/宽档: 保留信息块(Expanded), 按钮接在后面, 间隔 [kRowTitleGap]、
              //     留白 [kPagePadding]。信息块占左侧 ⇒ 播放键**不要求**绝对居中。
              // 窄屏/大字号下文本块只会变短不会溢出(文本一律 maxLines:1 + ellipsis)。
              Row(
                children: [
                  // 窄档: 整行就是上面那 7 个等宽槽位, 下面直接 return 之前的分支即可
                  // (信息块与音量都不参与)。槽位的口径与取舍见 [_barSlot] / [_tapSlot]。
                  if (compact)
                    for (final slot in compactSlots) slot
                  else ...[
                    // 封面: 点开播放详情(歌词页)。专辑入口在歌曲"..."菜单里
                    // MouseRegion: 桌面悬停给手型(2026-11-26 审计 #4 —— 同一排里
                    // 图标按钮有手型+高亮, 封面却是箭头, 用户只能靠试)
                    // 右键(桌面) = 现有「歌曲操作」sheet(见文件头契约, 回调由 HomePage 接)
                    // 命中高度 48: 封面图形仍 40dp, 上下各多 4dp 纯命中带
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: actions.onOpenDetail,
                        onSecondaryTap: actions.onMenu,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
                          child: CoverArt(
                            url: current?.coverUrl,
                            size: 40,
                            radius: 6,
                          ),
                        ),
                      ),
                    ),
                    // 播放条文案按档位分三种(2026-11-18 用户口径「竖屏只留封面 icon;
                    // 横屏(平板/电脑)显示歌名 + 艺人 + 空间够时的专辑名」):
                    //   · 窄(< kCompactMaxWidth): 只留封面图形 icon —— 无封面/加载失败时
                    //     CoverArt 自带中性占位图标(music_note), 不会是一片空白;
                    //   · 中(kCompactMaxWidth ~ kWideMinWidth): 歌名 + 艺人;
                    //   · 宽(>= kWideMinWidth): 歌名 + 艺人 + 空间够时专辑名。
                    // 时间/队列序号是既有信息(进度与 P-10 方案 B 的「已排队」状态靠它),
                    // 中/宽档放第二行; 窄档整块不渲染 —— 300dp 上那几个字本来就会被挤成
                    // 省略号, 不如把宽度还给封面与控件(也不留 `Spacer`: 7 个槽位已经把
                    // 整行分完, 再插一个 Spacer 会把槽位挤出去、整行溢出)。
                    Expanded(
                      child: InkWell(
                        // 点信息区仍是「展开歌词」(既有行为, 不顺手改成详情页);
                        // 点封面 = 播放详情, 两个入口都保留。
                        onTap: actions.onToggleLyrics,
                        // 桌面右键 = 现有「歌曲操作」sheet(与列表行同一入口)
                        onSecondaryTap: actions.onMenu,
                        child: LayoutBuilder(
                          builder: (context, info) {
                            // 「空间还有」的口径见 layout.dart 的 kPlayerBarAlbumMinWidth
                            final showAlbum =
                                playerBarShowsAlbum(
                                  tier: tier,
                                  infoWidth: info.maxWidth,
                                ) &&
                                (current?.album.isNotEmpty ?? false);
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(12, 0, 6, 2),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // 第一行: 歌名。VIP/付费做成行首彩色前缀 —— 独立徽标
                                  // (≈54dp)在窄信息区会直接溢出, 单行 ellipsis 天然
                                  // 不越界, 且前缀永远先显示(用户反馈过"没有 VIP 标记")。
                                  Text.rich(
                                    TextSpan(
                                      children: [
                                        if (current?.vip == true)
                                          TextSpan(
                                            text: 'VIP  ',
                                            style: TextStyle(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .primary,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        if (current?.paid == true &&
                                            current?.vip != true)
                                          TextSpan(
                                            text: tr('付费  '),
                                            style: TextStyle(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .tertiary,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        TextSpan(
                                          text:
                                              (current?.name.isNotEmpty ??
                                                  false)
                                              ? current!.name
                                              : tr('未在播放'),
                                        ),
                                      ],
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleSmall,
                                  ),
                                  // 第二行: 取链提示 + 艺人(· 专辑) + 位置/时长 (+ 队列序号, 仅手机端)
                                  //
                                  // 行首的「试听 00:45 / 已降级 极高」是方案 A 的信息无损展示:
                                  // 上游 freeTrialInfo 与 level 以前整块丢掉, 45s 试听片段被当
                                  // 整曲播。单行 ellipsis 天然不越界; 窄档(< kCompactMaxWidth)
                                  // 本来就没有文字块, 这条提示也就不显示(要更细的提示见详情页)。
                                  ValueListenableBuilder<
                                    ({BigInt trackId, StreamNote note})?
                                  >(
                                    valueListenable: currentStreamNote,
                                    builder: (context, slot, _) {
                                      final noteLabel =
                                          slot != null &&
                                              current != null &&
                                              slot.trackId == current.id
                                          ? slot.note.label
                                          : null;
                                      return Text.rich(
                                        TextSpan(
                                          children: [
                                            if (noteLabel != null)
                                              TextSpan(
                                                text: noteLabel,
                                                style: TextStyle(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .primary,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            // 渐进期已登记待跳(P-10 方案 B): 必须说出来,
                                            // 否则用户拖完等了几十秒不知道到底跳了没有。
                                            if (queued != null)
                                              TextSpan(
                                                text: trArgs(
                                                  '已排队→{0}  ',
                                                  <Object?>[
                                                    formatDurationClock(queued),
                                                  ],
                                                ),
                                                style: TextStyle(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .primary,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            if (current?.artist.isNotEmpty ??
                                                false)
                                              TextSpan(text: current!.artist),
                                            if (showAlbum)
                                              TextSpan(
                                                text: ' · ${current!.album}',
                                              ),
                                            // 位置/时长是既有信息, 任何平台都留;
                                            // 队列排位只在手机端追加(桌面版用户口径)
                                            TextSpan(
                                              text:
                                                  '  ${formatDurationClock(player.positionMs)} / ${formatDurationClock(player.durationMs)}'
                                                  '${showQueueIndex ? '  ${data.queueIndex}/${data.queueLength}' : ''}',
                                            ),
                                          ],
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      );
                                    },
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    // 中/宽档的控件区(顺序与窄档那 7 个槽位完全相同):
                    // 红心 → 上一首 → 播放/暂停 → 下一首 → 播放顺序 → 播放队列(最右),
                    // 末尾再追加宽档独有的音量。间隔用 [kRowTitleGap]。
                    //
                    // 播放顺序为什么在「下一首」右边: 窄档要靠它凑出「播放键第 4 个 / 共 7 个」
                    // 才严格居中(见 compactSlots 的注释); 两档共用**同一个顺序**, 不搞两套
                    // 记忆负担。它紧挨着队列入口, 与「播放模式属于队列范畴」的心智一致。
                    _likeButton(context, liked: liked),
                    SizedBox(width: gap),
                    _skipButton(next: false),
                    SizedBox(width: gap),
                    _playButton(context),
                    SizedBox(width: gap),
                    _skipButton(next: true),
                    SizedBox(width: gap),
                    // 播放条顺序按钮。
                    //
                    // 引导态(私人FM/心动模式)下这个按钮显示对应的专属图标, 语义变成
                    // "退出引导回到列表循环"(2026-11-19 用户反馈 5/6: 以前 FM 和心动
                    // 都挤在播放顺序轮转里, 图标也不说明当前在哪个引导态)。
                    _modeButton(context),
                    // 队列入口与歌曲信息同一行右侧(用户要求), 且永远是这一排**最后一个**
                    // 普通控件(音量是宽档独有的额外入口, 窄/中档队列就是最右)。
                    SizedBox(width: gap),
                    _barIcon(
                      tooltip: tr('播放队列'),
                      icon: const Icon(Icons.queue_music, size: 22),
                      onPressed: actions.onOpenQueue,
                    ),
                    // 音量入口(2026-11-26 用户口径: 桌面/平板等宽屏设备要能直接在
                    // 播放条上调「精细音量」)。它与设置页是同一个值(AppSettings.volumeGainDb),
                    // 控件自己订阅 playback 域, 这里只负责放进行内。
                    //
                    // **只在宽档渲染**: 窄/中档(手机竖屏/小横屏)没有位置 —— 那一排
                    // 6 个控件在 300dp 上已经是紧预算(见 [_barIcon] 注释); 窄档也不能
                    // 多这一槽, 否则槽数变成偶数, 播放键就不再落在正中间。
                    //
                    // 宽度预算(最紧的宽档 900dp):
                    //   左右留白 2×kPagePadding = 24
                    //   封面命中盒 8+40+4 = 52
                    //   右侧控件 7 个 = 34×6 + 38 = 242
                    //   控件间隔 7×kRowTitleGap = 56
                    //   ⇒ 信息块还剩 900 - 24 - 52 - 242 - 56 = 526dp,
                    //   远大于 kPlayerBarAlbumMinWidth(120), 加这一个不会把宽档的
                    //   专辑名挤出局, 也不影响窄/中档的任何数字。
                    SizedBox(width: gap),
                    if (tier == LayoutTier.wide) const PlayerVolumeButton(),
                  ],
                ],
              ),
              // 播放条与底部导航之间只留 2dp: 之前 8dp 加上导航栏自带内边距,
              // 视觉上是一条明显的空缝(用户要求把播放条/进度条往下挪、收掉缝隙).
              const SizedBox(height: 2),
            ],
          ),
        ),
      ),
    );
  }
}

/// seek **真的**被拒时给用户的统一提示文案(播放条与测试共用一份口径)。
///
/// 什么时候会看到它: 桌面渐进播放期 seek 是**排队**不是拒绝(P-10 方案 B), 排队成功不进这里;
/// 只有下载失败(`GrowingFailed`)等硬不可跳的源, Rust 才会把原因写进 `PlayerState::seek_error`,
/// 页面据此 toast。旧的「缓存中, 暂不可跳转」闸门已随方案 B 撤掉。
/// 常驻播放条的进度条: 视觉瘦、命中厚、能看见目标时间。
///
/// 四件事(对应两份审计的 P2#4/#8 与 2026-11-26 的“进度条占高过大”反馈):
/// 1. **命中带 = 盒高 = [kProgressHitHeight](32)**: 外层盒就是这个高, Slider
///    **不加**垂直 `padding` —— 手势挂在“轨道矩形”那一层 render object 上
///    (`_RenderSlider.hitTestSelf` 对整个盒返回 true, 但只有落在 `_trackRect`
///    里才发起 seek), 用 `Slider.padding` 把盒子撑高、再把轨道挤回顶部, 撑出来的
///    空白是**点不到**的(实测 `bottom: 32` 时点在那 32dp 里 `onChanged` 一次都不
///    触发)。所以这里让轨道落在盒的垂直中心: 拇指/轨道仍是 2dp+10dp, 上下各 15dp
///    是真的命中带(点在那个高度也算点进度条)。
///    为什么 48 可以降到 32: 那 48 是 Material 的**默认轨道内缩**(overlay 半径 24)
///    逆出来的, 不是真的需要 48dp 可点高度 —— 轨道本体只有 2dp, 用户量出来“目测
///    高度只有占用高度的 1/3”, 上下各 19dp 看着全是浪费的留白。32 仍然是“上下
///    各 15dp 真可点”, 并且把播放条总高从 98 收回 82。
/// 2. **轨道横向贴满盒宽**(见 [_FullWidthTrackShape]): 命中既然只看轨道矩形,
///    那轨道两端的内缩就是两条点不到的死区; 盒高降到 32 后 overlay 撑的那份自动
///    没了, 剩拇指直径那一份由 [_FullWidthTrackShape] 去掉。
/// 3. **拖动时显示目标时间**: 原来全程"盲拖"(值指示器被关掉), 现在拖动中弹气泡、
///    松手即收 —— 常显会遮住上方内容。文案由父层算好传进来([label] 就是当前
///    目标时间), 不在这里再读一次播放状态。
/// 4. **悬停拇指放大** 5 → 8: 桌面鼠标悬停时给一个"这条能拖"的可点提示。
///
/// 悬停时的**时间气泡**没做: Slider 不对外暴露 trackRect, 要在外面按 padding +
/// 拇指尺寸重算一遍落点, 近似值会让气泡时间与真实落点差几秒(200s 的曲子上就是
/// 好几秒), 比没有更误导; 拖动气泡给的才是精确值。
class _ProgressSlider extends StatefulWidget {
  const _ProgressSlider({
    required this.value,
    required this.max,
    required this.label,
    this.onChangeStart,
    this.onChanged,
    this.onChangeEnd,
  });

  final double value;
  final double max;

  /// 拖动气泡里的文案(目标时间 mm:ss)。
  final String label;

  final void Function(double ms)? onChangeStart;
  final void Function(double ms)? onChanged;
  final void Function(double ms)? onChangeEnd;

  @override
  State<_ProgressSlider> createState() => _ProgressSliderState();
}

class _ProgressSliderState extends State<_ProgressSlider> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 2,
          thumbShape: RoundSliderThumbShape(
            enabledThumbRadius: _hovering ? 8 : 5,
          ),
          overlayShape: SliderComponentShape.noOverlay,
          // 轨道矩形横向铺满盒宽(只受下面 `Slider.padding` 的左右 8 影响)。
          // 为什么必须手动去: 默认轨道形状两端各留 max(overlay 半径, 拇指宽度),
          // 而 seek 的命中范围就是这条轨道矩形 —— 内缩部分是点不到的死区。
          // 盒高降到 [kProgressHitHeight] 后 overlay 那一份被 Flutter 自己归零了
          // ((盒高 - 拇指直径)/2 < 0), 但「拇指宽度」那一份仍在, 不去掉的话
          // 300dp 窄屏两端各有≈22dp 点不动的空白。
          trackShape: const _FullWidthTrackShape(),
          // 只在拖动中弹目标时间; 平时一点都不占视觉
          showValueIndicator: ShowValueIndicator.onDrag,
        ),
        // 不可 seek 期(桌面边下边播)不再换成「只提示不跳转」的轨道:
        // P-10 方案 B 落地后 Rust 会把这次跳转**排队**, 所以拖动照常回调;
        // 排队状态由拇指位置与信息行的「已排队→mm:ss」体现。
        // 真正不可跳(下载失败)时 seek 会回传 seek_error, 由页面 toast 如实告知。
        child: Slider(
          // 只留左右贴边留白; **不要**加垂直 padding(那条命中带点不到, 见类注释)
          padding: const EdgeInsets.symmetric(horizontal: kRowTitleGap),
          value: widget.value,
          max: widget.max,
          label: widget.label,
          onChangeStart: widget.onChangeStart,
          onChanged: widget.onChanged,
          onChangeEnd: widget.onChangeEnd,
        ),
      ),
    );
  }
}

/// 轨道矩形横向铺满 Slider 盒(只受 `Slider.padding` 影响)的 track shape。
///
/// 存在的唯一理由: seek 的命中范围 = 轨道矩形(见 [_ProgressSlider] 类注释), 而
/// Flutter 默认的轨道形状会在两端各留 `max(overlay 半径, 拇指宽度)` 的内缩 ——
/// 那是给“轨道端点外还要画 overlay 圆”留的, 但我们把 overlay 关掉了, 这份内缩
/// 就纯粹变成点不到的死区。本类只改 `getPreferredRect`, **不**改 `paint`
/// (沿用默认的圆角轨道画法, 视觉一像素不变)。
class _FullWidthTrackShape extends RoundedRectSliderTrackShape {
  const _FullWidthTrackShape();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final trackHeight = sliderTheme.trackHeight ?? 0;
    final top = offset.dy + (parentBox.size.height - trackHeight) / 2;
    // 父层 `Slider.padding` 已经把左右各留了 kRowTitleGap, 这里不再额外内缩。
    return Rect.fromLTWH(offset.dx, top, parentBox.size.width, trackHeight);
  }
}
