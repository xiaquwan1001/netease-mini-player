import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, immutable;
import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';

// ───────────────────────────────────────────────────────────────────────────
// 横向留白栅格(lane/ui-layout / 需求 10)
//
// 全仓只允许**两级**横向留白, 任何页面都不再自造第三种数字:
//
//   [屏幕边缘] ─ kPagePadding(12) ─ [卡片/区块左边缘]
//                                    ─ kCardRowInset(4) ─ [行内内容]
//
// 叠加后的目标「距屏」值(从左边缘算起, 单位 dp):
//
//   · 卡片 / 区块外边缘 ............ 12  = kPagePadding
//   · 区块标题(纯文本) ............ 12  = kPagePadding(SectionHeader 自己不带左右 padding)
//   · 卡片内行内容(封面/图标) ..... 16  = kPagePadding + kCardRowInset
//   · 整页铺满的歌曲行 ...........  12  = 页面 padding 0 + kPageRowPadding 左边 12(右边 4)
//   · 行内标题与 leading 的间距 ....  8  = kRowTitleGap(Material 默认 16, 白吃 8dp)
//
// 反面案例(2026-11 用户反馈「左右空隙大」的根因, 不要再出现):
//   页面 12 + 列表 12 + ListTile 16 = 44 三重叠加;
//   Card 用默认 margin 4 或 all(12) 叠在页面 padding 上 = 16 / 24;
//   同一页里 8/4、12/4、12/12、不设(16/16)、0/0 五种行留白并存。
// ───────────────────────────────────────────────────────────────────────────

/// 页面级水平留白(卡片、区块、区块标题的外边缘都对齐这条线)。
const double kPagePadding = 12;

/// 整页滚动列表底部的呼吸量(不含系统手势区, 见 [listBottomPadding])。
const double kListBottomBreathing = 24;

/// 可滚动页面的标准 padding: 左 12 / 右 12, 顶部 8, 底部 [kListBottomBreathing]。
///
/// 底部的 24 **只是呼吸量**, 不含系统手势区 —— 手势区由根布局的常驻底部条吃
/// (见 [listBottomPadding])。页面自己的 `ListView` 用它时要改成
/// `kPageInsets.copyWith(bottom: listBottomPadding(context))`。
const EdgeInsets kPageInsets = EdgeInsets.fromLTRB(
  kPagePadding,
  8,
  kPagePadding,
  kListBottomBreathing,
);

/// 整页滚动列表的底部留白: 呼吸量 + **本页还没被吃掉的**系统手势区。
///
/// 底部 inset 的归属只有一处(2026-11-28 页面内相互作用审计 P2-7): 屏幕底边的系统
/// 手势区由根布局的常驻底部条(播放条 / 底部导航)吃 —— `app_shell.dart` 的
/// `_PlayerBarChrome` 在底部条在场时把 body 的底部 inset 剥掉(`MediaQuery`
/// removePadding), 于是这里读到的 `viewPaddingOf().bottom` 就是「页面还得自己留
/// 多少」:
///   · 底部条在场(= 有歌在播) ⇒ 0 ⇒ 留 [kListBottomBreathing] 的呼吸量;
///   · 没有底部条(冷启动没播歌 / 键盘弹起 / 宽档只有左侧 Rail) ⇒ 手势区高度,
///     三键导航(48)下最后一行也不会被系统按钮压住。
///
/// 不要再往页面里散写 `24 + MediaQuery.viewPaddingOf(context).bottom`(本函数出现前
/// 手抄了 13 处): 底部条在场时它与播放条自己吃掉的那份双算, 列表底部白多一条。
double listBottomPadding(BuildContext context) =>
    kListBottomBreathing + MediaQuery.viewPaddingOf(context).bottom;

// ───────────────────────────────────────────────────────────────────────────
// 底部导航栏的高度与系统手势区归属(2026-12-03 用户口径)
//
// 症状: 播放条看起来「悬浮」在一条大空白上, 底部导航栏离屏幕底边也还有一截。
// 两笔冗余叠在一起:
//   · Material 3 `NavigationBar` 默认内容高 80 —— 指示器 32 + 标签行(12sp ≈ 16,
//     系统字号上限 1.3 倍时 ≈ 21) + 标签间距 4, 实际只用到约 57, 余下 ~23 全是空白;
//   · 2026-11-13 为了消「底部留白过大」把导航的 bottom inset 夹到 8(手势条本体
//     只有 ~4dp 高的 pill), 于是导航栏又整体离屏幕底边 8dp。
// 现在导航高收到 [kBottomNavHeight], 手势区按 [bottomChromeInset] 让 —— 手势机只留
// 4dp 视觉呼吸, 导航栏贴住屏幕底边。
// ───────────────────────────────────────────────────────────────────────────

/// 底部导航栏(Material 3 `NavigationBar`)的**内容高度**, 不含系统 inset。
///
/// M3 默认 80(spec 也是 80)。取 64 的依据: 指示器(固定 32) + 标签间距
/// [kBottomNavLabelPadding](2) + 标签行(12sp × 1.33 ≈ 16, 系统字号被 NavigationBar
/// 自己夹到 1.3 倍时 ≈ 21) ≈ 55, 上下各剩 ~4.5dp 呼吸 —— 再矮(60)在 1.3 倍字号下
/// 就只剩 2dp, 一改字号就贴边。**整条导航的点击目标是这一整高**(InkWell 撑满
/// 每个 destination), 64 >= 48 的触控下限, 比 M3 的 80 只少一圈纯空白。
const double kBottomNavHeight = 64;

/// 底部导航标签行与指示器之间的间距(NavigationBar 默认 `only(top: 4)`)。
///
/// 高度收到 64 之后标签也要跟着收紧, 否则「指示器 + 4 + 标签」会把呼吸量吃光。
const double kBottomNavLabelPadding = 2;

/// 手势条口径下, 底部导航自己吃掉多少系统 inset(见 [bottomChromeInset])。
///
/// 4 = 手势条 pill 的高度量级: 让出这一点是为了让 pill 不压在导航标签的方框上,
/// 多让就是白给一条空白。
const double kBottomNavGestureInsetCap = 4;

/// 三键导航 inset 的下界: 到这里就当成**实体按钮区**(典型 48), 整条让出去。
///
/// 与手势条的分界: 手势条 inset 实测 16~28(24 最常见), 三键导航固定 48; 32 落在
/// 两者之间的空档里, 归到按钮区(宁可多让一点, 也不要让图标被实体按钮盖住)。
const double kBottomNavButtonInsetMin = 32;

/// 底部导航栏给屏幕底边的系统 inset 让出多少(dp) —— 纯函数, 可直接单测。
///
/// 手势机口径(2026-12-03 用户裁决): **手势条不与底部导航的点击槽位冲突** ——
/// 手势条只有屏底一条 ~4dp 的 pill, 上方的滑动判定由系统按方向与普通点击分流,
/// 实测点导航不会误触发返回桌面/多任务。所以只留 [kBottomNavGestureInsetCap] 的
/// 视觉呼吸, 让导航栏贴住屏幕底边(旧的 `clamp(0, 8)` 让整条底栏浮起 8dp, 正是
/// 「播放条悬浮在一条空白上」的观感来源之一)。
///
/// 三键导航(inset >= [kBottomNavButtonInsetMin])是另一回事: 那里是 48dp 高的**真
/// 按钮**, 只让 4dp 等于把导航图标和标签塞到系统按钮底下(点不到), 所以**原样让出
/// 整条**, 与手势机不同口径。
///
/// 非理想输入(与 [layoutTierFor] 的保守口径同源): NaN / 负值 ⇒ 0; 无限大 ⇒ 当成
/// 手势机取上限(NavigationBar 不能因为一个错误的 MediaQuery 就消失半屏)。
double bottomChromeInset(double systemBottomInset) {
  if (systemBottomInset.isNaN || systemBottomInset <= 0) return 0;
  if (!systemBottomInset.isFinite) return kBottomNavGestureInsetCap;
  if (systemBottomInset >= kBottomNavButtonInsetMin) return systemBottomInset;
  return math.min(systemBottomInset, kBottomNavGestureInsetCap);
}

/// 卡片内的行相对卡片边缘再内缩的量。
/// 目标距屏 = [kPagePadding] + 本值 = 16; 取 4 而不是 0 是为了不被卡片圆角切到。
const double kCardRowInset = 4;

/// 卡片内的行留白(ListTile.contentPadding): 左贴卡片边缘+4, 右边 4 给行尾按钮。
const EdgeInsets kCardRowPadding = EdgeInsets.fromLTRB(
  kCardRowInset,
  0,
  kCardRowInset,
  0,
);

/// 整页铺满列表的行留白: 左 = [kPagePadding](与 SectionHeader、页面标题严格共线),
/// 右 [kCardRowInset] 给行尾按钮。**歌曲行也是它** —— 行首是封面缩略图还是序号/图标,
/// 都不再分岔(见下)。
///
/// 列表行审计 C 级: 同一个「整页铺满」语义此前有 12/0/4、16/16(Material 默认)、
/// 8/0/4 三种数字并存; 2026-11-17 先收敛成「缩略图 8 / 其它 12」两级,**同日用户裁决
/// 取消这个二分**(同一页里封面行与序号行左右边界差 4dp 肉眼可见, 且与页面标题线不
/// 共线): 现在一律 12, 原 `kSongRowPadding`(8/0/4) 已删除, 不要再造第五种数字。
/// 父容器**已经**做了 [kPagePadding] 内缩的, 不要用这个(会叠成 24 = 三重叠加),
/// 用 [kCardRowPadding](叠出 16)或 [kPreviewRowPadding]。
const EdgeInsets kPageRowPadding = EdgeInsets.fromLTRB(
  kPagePadding,
  0,
  kCardRowInset,
  0,
);

/// 父容器已有水平内缩时, 行内不再重复加左右边(0), 上下给 6 的呼吸。
///
/// 艺人推荐单曲 / 他人主页「喜欢的音乐」预览行共用这一个口径
/// (此前两处各写一份 `symmetric(vertical: 6)`)。
const EdgeInsets kPreviewRowPadding = EdgeInsets.symmetric(vertical: 6);

/// 行内标题与 leading(封面/图标/序号)之间的水平间距。
/// Material 默认 16, 在 300dp 屏上等于白吃 5% 宽度。
const double kRowTitleGap = 8;

/// 行尾(trailing)一列最多吃掉行宽的多少 —— **全仓唯一口径**。
///
/// 之前各页各写一套(0.4 / 0.45 / 不设), 不设的那几处(排行 playCount、新歌发行
/// 日期、私信相对时间、关注按钮)行尾宽度完全由内容决定: 字号 1.625 倍或数字位数
/// 一变就把标题区挤扁(列表行审计 B5–B12)。取 0.45 与歌单详情 / song_tile 的既有
/// 口径一致, 与 [SectionHeader] 的 60% 同一思路 —— 标题区永远拿大头。
const double kRowTrailingMaxRatio = 0.45;

/// 给行尾内容加宽度上限: [availableWidth] 传行(或 LayoutBuilder 的
/// constraints.maxWidth)的可用宽。触顶时由行尾自己截断(时长/日期先省略),
/// 标题区不会被压到 0 宽。宽度拿不到上限(无限宽容器)时不套约束。
Widget capRowTrailing(double availableWidth, Widget child) => ConstrainedBox(
  constraints: BoxConstraints(
    maxWidth: availableWidth.isFinite
        ? availableWidth * kRowTrailingMaxRatio
        : double.infinity,
  ),
  child: child,
);

/// 卡片统一外边距 —— 永远不给 Card 留 margin。
/// Material 默认 margin 是 4, 会悄悄叠在页面 padding 上。
const EdgeInsets kCardMargin = EdgeInsets.zero;

/// 区块标题与下文内容的垂直间距。
const double kSectionHeaderGap = 8;

/// 区块标题行自身的 padding(只保留下方间距)。
const EdgeInsets kSectionHeaderPadding = EdgeInsets.only(
  bottom: kSectionHeaderGap,
);

/// 小组标题与下文内容的垂直间距; 历史上散落 6/8 两种, 统一到 8。
const double kSectionTitleGap = 8;

/// 小组标题行自身的 padding(只保留下方间距)。
const EdgeInsets kSectionTitlePadding = EdgeInsets.only(
  bottom: kSectionTitleGap,
);

/// 区块与区块之间的垂直间距(「我的」页里两块卡片/两个区块之间)。
const double kSectionGap = 16;

/// 相邻卡片之间的紧凑垂直间距。
const double kCardGap = 4;

// ───────────────────────────────────────────────────────────────────────────
// 常驻播放条(底部那一条)的横向口径
//
// 播放条是**手机预算**排出来的: 300dp 上「封面 48 + 5×34 + 38 = 256」之后信息行
// 只剩 ~44dp, 所以窄屏的左右留白压到 4、控件之间**零**间隔(任何额外间距都会把
// 歌名挤没)。同一份代码在 1280x720 的桌面窗口上就变成反例: 留白仍只有 4, 六个
// 控件贴成一坨压在右下角, 与左边的歌名之间是一大片没有口径的空白(2026-11-18
// 用户反馈「控件挤在右下角, 间距不自然」)。
//
// 所以播放条**按宽度分两档**, 两档都用本文件的具名常量, 不再自造第三种数字:
//   · 窄屏(<  [kPlayerBarRoomyWidth]): 左右 [kPlayerBarEdgeInset], 行内**不再插任何
//     间隔 widget** —— 封面与 6 个控件排成 7 个等宽槽位(见 `player_bar.dart` 的
//     `MiniPlayerBar._barSlot`), 间隔由「均分」本身给出 ⇒ 均匀等距、播放键居中;
//   · 宽屏(>= [kPlayerBarRoomyWidth]): 左右 [kPagePadding](与 SectionHeader/
//     歌曲行共线), 控件间隔 [kRowTitleGap]。
//
// 两档的**元素顺序相同**(左→右): 封面 → 红心 → 上一首 → 播放/暂停 → 下一首 →
// 播放顺序 → 播放队列(队列永远最右, 宽档末尾再追加音量)。2026-11-26 之前的窄档是
// 「封面 + Spacer + 控件贴右」, 封面与按钮之间是一大片没有口径的空白、播放键偏右。
// 红心/播放顺序的位置是为了凑「7 个元素、播放键第 4 个」才那么排的(见 player_bar.dart
// 的 `compactSlots` 注释), 不是随手换的。
// ───────────────────────────────────────────────────────────────────────────

/// 播放条按「宽屏口径」排版的宽度阈值(桌面窗口/平板)。
///
/// 取 600 而不是 500/720: 手机横屏最宽也就 480~540, 600 之上一定是桌面窗口或
/// 平板, 那时 kPagePadding + kRowTitleGap 这两笔开销(多 16 + 5×8 = 56dp)对
/// 信息行的挤压可以忽略。
const double kPlayerBarRoomyWidth = 600;

/// 窄屏(手机预算)下播放条的左右留白。
///
/// 不能改成 [kPagePadding]: 300dp 上会再吃掉 16dp, 信息行直接归零(见上面注释)。
const double kPlayerBarEdgeInset = 4;

/// 宽档播放条追加「专辑名」所要求的最小信息块可用宽(dp)。
///
/// 2026-11-18 用户口径: 宽档显示「完整歌名 + 艺人名」, **空间还有**时才加专辑名。
/// 「空间还有」的口径就是这一条: 信息块(封面与右侧控件之间那一段)通过
/// LayoutBuilder 实测到的可用宽 >= 本值才追加, 不看窗口宽 —— 窗口再宽, 若壳层把
/// 播放条塞进窄容器或信息块被挤扁, 也不该硬塞专辑名。
/// 取 120: 一行 14sp 中文大约 6~7 个字, 再短放专辑名就只剩省略号, 反而更乱。
/// 常规桌面窗口(>= [kWideMinWidth] 900)上信息块实际有 500dp 以上, 所以这个闸门
/// 基本只在异常窄容器里生效 —— 那正是它存在的意义。
const double kPlayerBarAlbumMinWidth = 120;

// ───────────────────────────────────────────────────────────────────────────
// 固定行高列表(itemExtent)
//
// `SliverFixedExtentList` / `ListView(itemExtent:)` 的行高是**硬约束**: 内容比它高
// 就会被从下方裁掉并抛 RenderFlex vertical overflow。1.625 字号(系统 1.25 ×
// 应用"特大" 1.3)下「标题 + 2 + 副标题」自然高约 68dp, 塞进 56dp 就竖溢 12dp。
// 所以行高必须随系统字号等比放大, 与 `main.dart` 的歌词行高(`_lyricItemExtent`)
// 同一口径: 基准 × textScaler, 上限 2 倍(再大的字号靠系统层另行处理)。
// ───────────────────────────────────────────────────────────────────────────

/// 列表行基准行高(曲目/节目行, 即 textScaler = 1.0 时的值)。
const double kRowExtent = 56;

/// 播放队列面板的基准行高(**比列表行矮**)。
///
/// 同一个 base=56 在队列面板里显得空: 面板行只有「歌名 + 艺人」两行短文本,
/// 56 会留出一条约 19dp 的空白(用户 2026-11-18: “歌曲之间间距有点大, 有明显空白”)。
/// 收到 48 后行高仍装得下 1.0x 字号下的两行文本(约 34dp), 到 1.625x 时
/// 行高随字号放大到 78dp, 不会竖溢。拖拽/滑删的触控区仍由行高决定(48dp 达标)。
const double kQueueRowExtent = 48;

/// 固定行高列表的实际行高: [base] × 系统字号, 上限 2 倍。
///
/// 只在 `itemExtent` / 需要按行数算滚动偏移的地方用; 普通 `ListView`(不设
/// itemExtent)让行自己撑高即可, 不需要缩放。
double rowExtentFor(BuildContext context, [double base = kRowExtent]) =>
    AppMetrics.of(context).rowExtent(base);

// ───────────────────────────────────────────────────────────────────────────
// 列表行的纵向口径(列表行审计 C 级 · 纵向 pitch, 2026-11-17)
//
// 横向留白收敛到具名常量之后, 纵向还留着几套隐式规则: 同一套 SongRow 在不同页面
// 实测落在**四个**高度(2026-11-17 探针, 360dp 宽, textScaler 1.0 / 1.3 / 1.625):
//
//   SongRow(tile 臂, 默认)                      64 / 63 / 76
//   SongRow(tile 臂, visualDensity.compact)     53 / 63 / 76
//   SongRow(tile 臂, kPreviewRowPadding 6/6)    76 / 75 / 88
//   SongRow(plain 臂, 无 itemExtent 时)         40 / 49 / 61   (只有封面高)
//   裸 ListTile(title+subtitle, Material 默认)  72 / 73 / 88
//
// 这些数不是色值猜测, 而是 ListTile 的 dense / minHeight / minVerticalPadding 与
// visualDensity 四条隐式规则叠加的结果 —— 谁调了其中一个, 整页 pitch 就变。
// 现在统一成一条:**行高 = [rowExtentFor], 行内纵向留白 = 0**。
// 唯一例外是父容器**已经**做过水平内缩的预览行([kPreviewRowPadding], 上下各 6):
// 那 6 是行内呼吸, 不参与行高计算(盒子仍按 [rowExtentFor] 定高)。
// ───────────────────────────────────────────────────────────────────────────

/// 给列表行一个确定的行高盒: 行高 = [rowExtentFor](基准 56 × 系统字号, 上限 2 倍)。
///
/// 用它包住 [ListTile] / 自绘行, 行高就不再由 ListTile 的 dense/minHeight/
/// visualDensity 决定(同一条行在不同页面会跑出 53/64/72/76 四个高度)。
/// 纵向留白仍由行内的 padding 决定(歌曲行 = 0, 预览行 = [kPreviewRowPadding]);
/// 盒子的高度已经包含它, 不要在外面再叠 SizedBox 间隔。
Widget rowHeightBox(BuildContext context, Widget child) =>
    SizedBox(height: rowExtentFor(context), child: child);

// ───────────────────────────────────────────────────────────────────────────
// 定高横滑条(艺人筛选条 / 最近联系人条)
//
// 两条都是 `SizedBox(height: 84)` + 横滑 `ListView`, 结构相同: 头像(40/44) +
// 间距 + 一行 11sp 标签。写死 84 时 1.625 字号下标签行高变高, 整条**竖向溢出 4dp**;
// 所以只放大文字那一段, 头像与内边距保持原值。
// ───────────────────────────────────────────────────────────────────────────

/// 头像横滑条的基准高度(textScaler = 1.0 时的值)。
const double kAvatarStripHeight = 84;

/// 头像横滑条的实际高度: 固定部分(头像/内边距/间距) + 按字号放大的 11sp 标签行。
double avatarStripHeightFor(BuildContext context) {
  final label = MediaQuery.textScalerOf(context).scale(11) * 1.45;
  // -16 = 1.0 时的单行标签高, 保证 1.0 下仍是 84(既有几何不动)
  return kAvatarStripHeight - 16 + label;
}

// ───────────────────────────────────────────────────────────────────────────
// 「头像 + 文字」列表行(裸 ListTile)在**大字号**下的真实行高
//
// 面板高度按行数算时不能直接用 [rowExtentFor]: 它把**整行**乘字号, 而 ListTile 里
// 左侧头像(40dp)与上下内边距是不缩放的 —— 2.0 字号下双行行高被算成 144, 实测
// 只有 104 ⇒ 面板底部每行多 40dp 死白(2026-12-11 存量 backlog: 全部艺人面板
// 2.0 字号约 56dp 死白)。口径同 [avatarStripHeightFor]: **只放大文字那一段**。
// ───────────────────────────────────────────────────────────────────────────

/// 头像行里 ListTile 自身的上下内边距之和(1.0 字号实测: 单行 56 − 文字段 24 − 头像占位)。
const double kAvatarTileVerticalPadding = 16;

/// 11sp 小标题(区块标题 / 空态文案)的单行高: 1.0 字号下 16(既有几何不动),
/// 大字号下按 `scale(11) × 1.45` 放大(与 [avatarStripHeightFor] 同一系数)。
double smallLabelLineHeightFor(BuildContext context) {
  final scaled = MediaQuery.textScalerOf(context).scale(11) * 1.45;
  return scaled < 16 ? 16 : scaled;
}

/// 「左侧头像 + 右侧文字」的 ListTile 行高: 行高 = max([minExtent], 内边距 + 文字段)。
///
/// [lines] 按行内从上到下的文字顺序传 `(字号, 行高系数, 行数)` —— Material 3 的
/// `bodyLarge` / `bodyMedium` 是 16 × 1.5 / 14 × 1.43(ListTile 标题/副标题)。
/// [minExtent] 是 1.0 字号下 M3 ListTile 的最小行高: 单行 56、双行 72、三行 88;
/// 文字段超过它才继续长高(实测 1.625 单行仍 56 / 双行 88, 2.0 单行 64 / 双行 104)。
///
/// 参数化而不是写死行高: 面板是**内容驱动**的, 行高与内容高必须同一口径,
/// 否则底部要么死白、要么最后一行被裁(见 `docs/PROGRESS.md` 2026-12-11)。
double avatarTileRowExtentFor(
  BuildContext context, {
  required List<(double, double, int)> lines,
  double minExtent = kRowExtent,
}) {
  final scaler = MediaQuery.textScalerOf(context);
  var text = 0.0;
  for (final (size, lineHeight, count) in lines) {
    text += scaler.scale(size) * lineHeight * count;
  }
  final extent = text + kAvatarTileVerticalPadding;
  return extent < minExtent ? minExtent : extent;
}

// ───────────────────────────────────────────────────────────────────────────
// 定高横滑条: chip 条 / 封面卡片条(2026-11-28 · 定高横滑条几何收敛)
//
// 这两类条都是「SizedBox(height: 写死数字) + 横滑 ListView」, 写死的高度只在
// 1.0 字号下成立:
//   · chip 条 40: 1.625 字号下标签行 32.5 + chip 内边距 16 = 48.5, 条高不够时
//     chip **不抛** overflow, 只是被压扁(纵向 padding 被吃掉) —— 只能靠 rect 量;
//   · 卡片条 150/176: 1.625 字号下「封面 + 两行文字」实测 156 / 180.5, 卡片里的
//     Column 直接竖溢(黄黑条)。
// 所以两类条的高度都由「内容实测高 × 系统字号」算出来, 页面只传内容参数。
// ───────────────────────────────────────────────────────────────────────────

/// chip 标签的字号(Material 3 `labelLarge`, chip 只允许这一个字号)。
const double kChipLabelFontSize = 14;

/// chip 标签的行高系数(Material 3 `labelLarge` 的 height = 1.43)。
const double kChipLabelLineHeight = 1.43;

/// chip 自身的上下内边距之和(Material 3 chip 内容 padding 8 + 8)。
const double kChipVerticalPadding = 16;

/// chip 的视觉高度下限(Material 3 chip 40dp)。
const double kChipMinHeight = 40;

/// chip 条(SizedBox + 横滑 ListView + FilterChip/ChoiceChip)的高度:
///
///     条高 = max([kChipMinHeight], scale(14) × 1.43 + 16) + verticalPadding × 2
///
/// `scale(14) × 1.43` = 标签行高, `16` = chip 上下内边距, [verticalPadding] 传条内
/// ListView 自己的 vertical padding(没有就传 0, 不能把它藏进常数里 ——
/// 新碟页地区胶囊是 4, 电台页胶囊条是 0)。
/// 1.0 下仍是 40(既有几何不动), 1.625 下 48.5(= 32.5 + 16): 此前写死 40 时
/// chip 的上下内边距被吃掉 8.5dp。
double chipStripHeightFor(BuildContext context, {double verticalPadding = 0}) {
  final label =
      MediaQuery.textScalerOf(context).scale(kChipLabelFontSize) *
      kChipLabelLineHeight;
  final chip = math.max(kChipMinHeight, label + kChipVerticalPadding);
  return chip + verticalPadding * 2;
}

/// 封面卡片条(封面 + 若干行文字)的高度:
///
///     条高 = cover + gap + Σ(scale(字号) × 1.5 × 行数) + slack
///
/// [lines] 按卡片里从上到下的文字顺序传 `(字号, 行数)`; 行高系数 1.5 与
/// [coverGridDelegate] 同一口径(宁可多留 1~2dp, 也不要竖直溢出); [slack] 是
/// 「行高不是整 dp」的余量(同上)。条内 ListView 若自带 vertical padding, 由调用方
/// 加在返回值上(见 search_exact_bar.dart 的算式)。
double coverCardStripHeight(
  BuildContext context, {
  required double cover,
  required List<(double, int)> lines,
  double gap = 4,
  double slack = 2,
}) {
  final scaler = MediaQuery.textScalerOf(context);
  var height = cover + gap + slack;
  for (final (size, count) in lines) {
    height += scaler.scale(size) * 1.5 * count;
  }
  return height;
}

// ───────────────────────────────────────────────────────────────────────────
// 方格网格(专辑 / 猜你喜欢 / 新碟 / 歌单广场)统一 delegate
//
// 之前三处各写一份 `SliverGridDelegateWithMaxCrossAxisExtent(max:160/180,
// childAspectRatio:0.72)`:
//   · 列数随屏宽漂移, 用户无法决定每行几张;
//   · 0.72 这个 aspect 是按 160dp 列宽手算的估值, 真实列宽变了以后高度不再贴合,
//     于是封面下方留出一条随屏幕宽度变化的空隙;
//   · 艺人页还用 `Expanded(CoverArt)` 去填这块高度, 结果方图被压成细长条。
// 现在: 列数由设置项 [AppSettings.gridColumns] 决定(2-4), 高度 = 正方形封面 +
// 间距 + 两行文字实测高(按 textScaler 放大), 末端不再有空隙。
// ───────────────────────────────────────────────────────────────────────────

/// 方格网格的横向间距(列与列之间)。全仓网格统一用它, 不再一处 10 一处 12。
const double kGridCrossSpacing = 10;

/// 方格网格的纵向间距(行与行之间)。
const double kGridMainSpacing = 12;

/// 搜索结果 / 收藏 / 网格页的统一内边距: 左 [kPagePadding] / 右 [kPagePadding],
/// 顶部 4(紧接分类条), 底部 [kListBottomBreathing] 的呼吸量(手势区归属见
/// [listBottomPadding]: 页面自己滚到底时要把它叠加进来)。
const EdgeInsets kGridInsets = EdgeInsets.fromLTRB(
  kPagePadding,
  4,
  kPagePadding,
  kListBottomBreathing,
);

/// 单个网格格子的宽度。
///
/// [availableWidth] 是**网格真实能拿到的横向宽度**(视口/容器宽 - 页面左右 padding),
/// 由 [LayoutBuilder]/SliverConstraints 给出。以前这里用
/// `MediaQuery.sizeOf(context).width`(整屏宽)再减 2×[kPagePadding]:
/// 只要网格不在「满屏 - 12/12」的位置(嵌在 tab/卡片里、容器自带 padding、
/// 窄视口下还有固定尺寸的子组件), 格子宽就被高估, 格子高跟着偏大,
/// 固定宽度的封面(CoverArt)还会溢出格子右边 —— 肉眼看就是「3 列只剩 2 列」。
double coverTileWidth(
  double availableWidth,
  int columns, {
  double crossAxisSpacing = kGridCrossSpacing,
}) {
  final cols = columns < 1 ? 1 : columns;
  final usable = availableWidth - (cols - 1) * crossAxisSpacing;
  return usable <= 0 ? 0 : usable / cols;
}

/// 方块网格 delegate: 列数固定、格子高 = 封面 + 两行文字(不再拍死 aspect)。
///
/// 调用方一律从 `PagedListView.gridDelegateBuilder` 拿 [availableWidth]
/// (SliverConstraints.crossAxisExtent - 页面左右 padding), 不要自己用整屏宽算。
SliverGridDelegate coverGridDelegate(
  double availableWidth, {
  required int columns,
  double crossAxisSpacing = kGridCrossSpacing,
  double mainAxisSpacing = kGridMainSpacing,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  final cols = columns < 1 ? 1 : columns;
  final tileWidth = coverTileWidth(
    availableWidth,
    cols,
    crossAxisSpacing: crossAxisSpacing,
  );
  final scaler = textScaler;
  // 封面下的两行文字: 名字(labelMedium 12) + 副标题(labelSmall 11)。
  // 行高按 1.5 估 + 2dp 余量: 实测 1.4 时 300dp/大字下会溢出 3.8px
  // (GridView 的格子是硬约束, 溢出就是黄黑条), 宁可多留 2dp。
  final textHeight = 4 + scaler.scale(12) * 1.5 + scaler.scale(11) * 1.5 + 2;
  final tileHeight = tileWidth + textHeight;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: cols,
    mainAxisSpacing: mainAxisSpacing,
    crossAxisSpacing: crossAxisSpacing,
    childAspectRatio: tileHeight <= 0 ? 1 : tileWidth / tileHeight,
  );
}

// ───────────────────────────────────────────────────────────────────────────
// 共享方格网格构建器(需求 8: 列的 n 只部分生效 / 搜索结果右侧留白)
//
// 以前每处网格各自写一份: 搜索结果用「固定 118dp 卡片 + Wrap」(列数与设置项
// AppSettings.gridColumns 无关, 窄屏排不下就右侧空一大片), 新碟/歌单广场用
// maxCrossAxisExtent(列数随屏宽漂移)。现在统一走 [CoverGrid]:
//   · 列数 = AppSettings.gridColumns(2-4, 设置一变立即重建);
//   · 格子宽 = (真实可用宽度 - (n-1) × [crossAxisSpacing]) / n, 每行正好 n 个,
//     右侧**没有**固定留白(只剩最后不足一行时右侧空白, 且末行左对齐);
//   · 格子高 = 正方形封面 + 两行文字实测高(见 [coverGridDelegate])。
// ───────────────────────────────────────────────────────────────────────────

/// 等宽方格网格: 列数固定、格子宽均分、末行左对齐。
///
/// [itemBuilder] 会拿到**真实格子宽**([tileWidth]), 封面请直接用它当边长
/// (不要写死 size: 118), 否则一改列数/字号就会溢出或右侧留白。
///
/// 默认是可滚动整页网格; 需要嵌在别的滚动容器里时传 [shrinkWrap]。
class CoverGrid extends StatelessWidget {
  const CoverGrid({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.padding = kGridInsets,
    this.columns,
    this.crossAxisSpacing = kGridCrossSpacing,
    this.mainAxisSpacing = kGridMainSpacing,
    this.shrinkWrap = false,
    this.physics,
    this.controller,
  });

  final int itemCount;

  /// (context, index, 真实格子宽)
  final Widget Function(BuildContext context, int index, double tileWidth)
  itemBuilder;

  final EdgeInsetsGeometry padding;

  /// 列数; 传 null 用 [AppSettings.gridColumns](设置项改动实时生效)。
  final int? columns;

  final double crossAxisSpacing;
  final double mainAxisSpacing;
  final bool shrinkWrap;
  final ScrollPhysics? physics;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final cols = (columns ?? AppSettings.instance.gridColumns).clamp(1, 12);
    return LayoutBuilder(
      builder: (context, box) {
        final horizontal = padding
            .resolve(Directionality.of(context))
            .horizontal;
        // 嵌在横滑容器里时 maxWidth 是无限的, 退化成整屏宽(再减自身 padding)。
        final width = box.maxWidth.isFinite
            ? box.maxWidth
            : MediaQuery.sizeOf(context).width;
        final available = width - horizontal;
        final tileWidth = coverTileWidth(
          available,
          cols,
          crossAxisSpacing: crossAxisSpacing,
        );
        return GridView.builder(
          controller: controller,
          padding: padding,
          // 末行左对齐是 GridView 的默认行为(不像 Wrap 里居中的 center 对齐);
          // 这里显式用 start, 避免外层全局对齐方式把网格改成居中。
          physics:
              physics ??
              (shrinkWrap
                  ? const NeverScrollableScrollPhysics()
                  : const AlwaysScrollableScrollPhysics()),
          shrinkWrap: shrinkWrap,
          gridDelegate: coverGridDelegate(
            available,
            columns: cols,
            crossAxisSpacing: crossAxisSpacing,
            mainAxisSpacing: mainAxisSpacing,
            textScaler: MediaQuery.textScalerOf(context),
          ),
          itemCount: itemCount,
          itemBuilder: (context, i) => itemBuilder(context, i, tileWidth),
        );
      },
    );
  }
}

// ───────────────────────────────────────────────────────────────────────────
// 布局档位(横屏/宽屏响应式, 2026-11-18 · lane/ui-adaptive)
//
// 「宽屏怎么排」是**壳层**决策, 页面只返回内容 widget:
//   · 档位只由**实际可用宽度**决定(壳层 LayoutBuilder 的 constraints.maxWidth /
//     MediaQuery.sizeOf(context).width), **不看设备类型** —— 同一台手机横过来
//     就是宽屏, 桌面窗口缩窄就是窄屏;
//   · 三档: 窄(< [kCompactMaxWidth]) / 中([kCompactMaxWidth] ~ [kWideMinWidth])
//     / 宽(>= [kWideMinWidth]);
//   · 全仓的**宽度**阈值只有本节的常量、[kPlayerBarRoomyWidth](播放条内部排版
//     口径, 与档位无关, 不要混用)以及下面的「页内双列」阈值(见
//     [kTwoColumnMinWidth]) —— 不要在校验函数之外再造第五个数字。
// ───────────────────────────────────────────────────────────────────────────

/// 布局档位(窄 / 中 / 宽)。壳层按它决定导航位置与内容限宽。
enum LayoutTier {
  /// 手机竖屏(< 600): 底部导航 + 内容铺满。
  compact,

  /// 小平板 / 手机横屏 / 窄桌面窗口(600 ~ 900): 仍是底部导航, 内容限宽。
  medium,

  /// 桌面窗口 / 大平板(>= 900): 左侧 NavigationRail + 内容限宽居中。
  wide,
}

/// 窄档上界(**不含**): 可用宽 < 本值 ⇒ [LayoutTier.compact]。
///
/// 取 600 与 [kPlayerBarRoomyWidth] 一致: 手机竖屏最宽也就 480~540。
const double kCompactMaxWidth = 600;

/// 宽档下界(**含**): 可用宽 >= 本值 ⇒ [LayoutTier.wide]。
///
/// 900 是「窗口够宽、左侧塞一条 80dp 的导航栏之后内容仍然 >= 820」的分界。
const double kWideMinWidth = 900;

/// 宽档内容区最大宽度: 超过就居中限宽, 两侧留白。
///
/// 840 是常见正文可读宽度(约 100 个 14sp 字符); 再宽歌单行/信息卡会拉成一整屏,
/// 视线要在左右两端来回跳。要调就改这一个数(测试按它算, 不会变红)。
const double kContentMaxWidth = 840;

/// 左侧导航栏(NavigationRail)的宽度。
///
/// 80 = Material 3 NavigationRail 默认 minWidth(72) + 8, 给文字标签留出余量;
/// 只在 [LayoutTier.wide] 使用。
const double kRailWidth = 80;

/// 按可用宽度取布局档位。
///
/// 边界口径(**测试锁死**): 599 ⇒ compact / 600 ⇒ medium / 899 ⇒ medium /
/// 900 ⇒ wide。非有限宽度(窗口被放进横滑容器等)按宽档处理 —— 无限宽**永远
/// 不该**落进窄档; NaN 只能来自错误的约束传参, 退回窄档(最保守的排版)。
LayoutTier layoutTierFor(double width) {
  if (width.isNaN) return LayoutTier.compact;
  if (!width.isFinite) return LayoutTier.wide;
  if (width < kCompactMaxWidth) return LayoutTier.compact;
  if (width >= kWideMinWidth) return LayoutTier.wide;
  return LayoutTier.medium;
}

// ───────────────────────────────────────────────────────────────────────────
// 页内双列(wide two-column, 2026-11-18 · 方案 A)
//
// 「横屏把页面做成左右两列」用**页内双列**实现: 页面自己把 body 切成左右两栏,
// 不新增路由、不新增全局槽位 ⇒ pageDepth / 返回键 / dismissAllPopups 全不涉及
// (评估见 docs/archive/plans-2026-11/wide-two-column-eval-2026-11-18.md)。
//
// 空间口径(**只能这么算**): 宽档内容区被壳层限宽到 [kContentMaxWidth]=840
// (ContentWidthLimit), 所以两栏是 **840 内切分**: 左 [kTwoColumnListWidth]=300 /
// 间距 [kTwoColumnGap]=12 / 右 528(≈5:8)。想更宽必须先动壳层(方案 C, 不做)。
//
// 判据为什么同时看**高度**: 手机横屏(780x360)宽度不够、高度更不够 —— 高度不足时
// 两条独立滚动各只看得到 3 行, 比单列更难用 ⇒ 宽和高都达标才双列。
// ───────────────────────────────────────────────────────────────────────────

/// 页内双列的最小**可用宽**(沿用 [kWideMinWidth] 的数字: 宽档下界, 不造第四个阈值)。
///
/// 注意判据的入参是**窗口逻辑宽**(`MediaQuery.sizeOf`), 不是页面 body 的实测宽:
/// 壳层限宽后 body 宽永远 <= [kContentMaxWidth]=840, 拿它比 900 永远为假 ——
/// 双列就成死代码。窗口 >= 900 时 body 恰好是 840 = 300 + 12 + 528, 两栏不需要
/// 挤压, 这正是 900 这个界的含义。
const double kTwoColumnMinWidth = 900;

/// 页内双列的最小**可用高**。取 560: 1280x720 桌面默认窗口(AppBar 与播放条之后
/// body 约 600)够用; 手机横屏 780x360 不够, 那时双列每列只看 3 行。
const double kTwoColumnMinHeight = 560;

/// 双列时左栏(歌单信息)的固定宽。
///
/// 300 = 封面 120 + 卡片内留白与文字列的最小可读宽; 与 [kContentMaxWidth] 组合后
/// 右栏 = 840 - 300 - 12 = 528, 是既有 840 内容宽内的 5:8 切分。
const double kTwoColumnListWidth = 300;

/// 双列时两栏之间的间距。数值与 [kPagePadding] 相同(12)但**具名独立**: 它是栅格
/// 切分间距, 不是页面留白, 以后要调只改这一处。
const double kTwoColumnGap = 12;

/// **主从分栏**(方案 B · S4)里右栏详情(详情 pane)的固定宽。
///
/// 与页内双列同一套 840 口径, 但**切分比例相反**: 主从分栏左侧是"列表"(要铺网格),
/// 右侧是"详情正文"(与窄档手机页同量级即可), 所以 840 切成
/// 左 408 / 间距 12 / 右 420(≈1:1)。页内双列仍是左 300 / 右 528 —— 两个常量
/// 各自独立, 不要互相套用: 改一个不会牵动另一个的测试。
const double kDetailPaneWidth = 420;

/// 是否该用页内双列排版。
///
/// 边界口径(**测试锁死**, 见 test/two_column_breakpoints_test.dart):
/// 900x560 ⇒ true / 899 宽或 559 高 ⇒ false / 780x360(横屏手机) ⇒ false /
/// 840x800(内容限宽本身) ⇒ false。
///
/// 非有限值的保守口径(与 [layoutTierFor] 一致): 无限宽/无限高视为**满足**该维度
/// (被放进横滑/无限高容器时不该退化), NaN(错误约束传参)一律 false。
bool twoColumnFor(Size size) {
  if (size.width.isNaN || size.height.isNaN) return false;
  return size.width >= kTwoColumnMinWidth && size.height >= kTwoColumnMinHeight;
}

/// 弹层打开时两侧留白的压暗色(`Colors.black54` 的 ARGB), 与 `ModalBarrier`
/// 的默认遮罩同源。
///
/// 为什么需要它: 限宽盒包在 Navigator **外面**, 于是 `showDialog`/`showModalBottomSheet`
/// 的 `ModalBarrier` 也只有 840 宽 —— 1280 窗口下遮罩只盖中间一条, 两侧留白是亮的,
/// 看起来像「遮罩破了两条」。这里在弹层在场时把留白按同一颜色压暗, 视觉上与遮罩连续
/// (底色取 `scaffoldBackgroundColor`, 与页面的 Scaffold 同源)。
/// **已知边界**: 留白只是「看起来被压暗」, 并不拦截点击; 底部导航/播放条本来就在
/// Navigator 之外(改动前也是这样), 弹层期间仍可点。
const Color kContentGapBarrierColor = Color(0x8A000000);

/// 壳层内容限宽盒: 可用宽 > [kContentMaxWidth] 时**居中并限宽**, 否则原样返回。
///
/// 挂载点只有一个 —— `app_shell.dart` 的 `_PlayerBarChrome` 里包住 Navigator
/// (body)。这样 150+ 个页面不用各写一份 ConstrainedBox: 页面仍然拿「可用宽」
/// 排版, 只是这个「可用宽」被壳层收窄到 [kContentMaxWidth]。窄屏/中屏
/// (<= 840) 时**完全不插入任何 widget**, 几何零变化。
///
/// 两侧留白用 [ThemeData.scaffoldBackgroundColor] 填充: 页面自己的 Scaffold
/// 也是这个底色, 所以宽屏下看不到「两条杠」, 换主题/OLED 自动跟随。
class ContentWidthLimit extends StatelessWidget {
  const ContentWidthLimit({super.key, required this.child, this.dimmedGaps});

  final Widget child;

  /// 两侧留白是否要跟着弹层遮罩一起压暗(null = 永不压暗)。
  ///
  /// 传 `app_shell.dart` 的 `modalRouteOpen`(NavigatorObserver 维护的弹层在场标记);
  /// 纯几何测试可以直接给一个 `ValueNotifier<bool>`。
  final ValueListenable<bool>? dimmedGaps;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        // 取不到有限宽(被塞进横滑容器)时不做任何事, 保持既有行为
        if (!available.isFinite || available <= kContentMaxWidth) return child;
        final base = Theme.of(context).scaffoldBackgroundColor;
        final limited = Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kContentMaxWidth),
            child: child,
          ),
        );
        final dim = dimmedGaps;
        if (dim == null) return ColoredBox(color: base, child: limited);
        return ValueListenableBuilder<bool>(
          valueListenable: dim,
          builder: (context, barrierOpen, _) => ColoredBox(
            color: barrierOpen
                ? Color.alphaBlend(kContentGapBarrierColor, base)
                : base,
            child: limited,
          ),
        );
      },
    );
  }
}

// ───────────────────────────────────────────────────────────────────────────
// 设置页「界面字号」滑块的端点几何(2026-11-18)
//
// 用户反馈「滑块落点与两端的 A 标签不共线」的根因不是标签写错了位置, 而是
// Material Slider 自己把轨道两端内缩了:
//
//   轨道起点 = Slider 盒左边 + max(overlay 半径, thumb 半径)
//   极端落点 = 轨道起点 + 轨道高度/2   (圆角轨道 + 离散刻度会再留半个轨高)
//
// 默认值下这个内缩是 24 + 2 = 26dp, 而标签是 Row 里的普通文本, 于是
// value=min/max 时 thumb 中心与标签中心实测差 33.7dp / 36.1dp
// (360dp + 1.25 字号, 回归在 ui/test/text_scale_slider_geometry_test.dart)。
//
// 修法: 标签不再跟 Slider 抢 Row 的横向空间, 而是叠在 Slider 上面、
// 以「极端落点」为盒中心摆放(见 settings_view.dart 的 _TextScaleSetting)。
// Slider 自己那份内缩由 SliderTheme 显式写死成本文件的三个常量 —— 不跟随
// Flutter 默认值改版; 标签盒宽 = 2 × 端内缩, 所以标签中心与落点恒等。
// ───────────────────────────────────────────────────────────────────────────

/// 字号滑块轨道两端的内缩基数(overlay 半径)。旧版 Material 圆形 overlay 的
/// 默认半径就是 24, 写死它是为了让「落点位置」有唯一来源。
const double kTextScaleSliderOverlayRadius = 24;

/// 字号滑块的轨道高度(year2023 口径的圆角轨道, 4 = 改造前的观感)。
///
/// 圆角轨道的离散刻度会额外在两端各留「半轨高」, 所以它同时参与端内缩计算。
const double kTextScaleSliderTrackHeight = 4;

/// 「极端落点」到 Slider 盒边缘的距离(dp)。
///
/// [thumbRadius] 传当前 SliderTheme 里 thumb 的半径 —— 与 Slider 自己的
/// max(overlay 半径, thumb 半径) 口径一致, 换成更大的 thumb 也不会算偏。
/// 返回值同时是两端 'A' 标签盒的半宽: 标签居中 ⇒ 标签中心 == 极端落点。
double textScaleSliderEndInset(double thumbRadius) =>
    math.max(kTextScaleSliderOverlayRadius, thumbRadius) +
    kTextScaleSliderTrackHeight / 2;

// ───────────────────────────────────────────────────────────────────────────
// 自适应留白 AppMetrics(2026-12-02 · 设计稿 `.pi/plans/adaptive-metrics-20261202.md`)
//
// 用户投诉「很多地方黑边上下比视觉元素还多」的根因**不是**页面 padding(顶 8 + 底 24
// 在 362x797 上只占屏高 4%), 而是**按屏高百分比定高的面板族**(`size.height * 0.6/0.75`):
// 内容比百分比短, 多出来的就是一整条黑带, 而且随屏幕变高线性增长 —— 800x1280 平板上
// 6 首队列 `0.6H = 768` 而内容只要 349 ⇒ **419dp 纯黑 = 屏高 33%**。
// 参考项目(PiliPlus)的做法是「内容驱动 + min(可用, 固定上限)」, 所以这里收两个入口:
//   · 面板高度 = [sheetHeightFor](内容高 → 比例上限 → 可用高, 三段夹取);
//   · 页面呼吸量 = 屏高的**亚线性**曲线(sqrt + clamp, 锚点 800dp = 旧常量)。
//
// 呼吸量曲线(改之前先读这段算式):
//
//      scale(H)            = sqrt(max(1, H / 800))          // 锚点 800dp
//      pageTopInset        = clamp(round(8  * scale),  8, 16)
//      listBottomBreathing = clamp(round(24 * scale), 24, 40)
//      sectionGap          = clamp(round(16 * scale), 16, 24)
//
//   · **单向** `max(1, …)`: H < 800 时恒等于旧常量 ⇒ 小屏/窄屏(300dp 审计口径)不被挤,
//     22 张 golden 的视口(360x800 / 300x640 / 1280x720)逐字节不变;
//   · **sqrt 而不是线性**: 「空得慌」是跟**固定 dp 的元素**比出来的, 线性缩放等于等比
//     放大 ⇒ 等于没解决投诉; sqrt 让 1280 屏只涨 26%(24→30)而不是 60%;
//   · **clamp 上限**: 4K 竖屏窗口也不会出现半屏空白。
//
// 取用形状: `final m = AppMetrics.of(context); padding: m.pageInsets`。
// 不做 InheritedWidget —— [MediaQuery.sizeOf] 本身就是 aspect 级依赖, 再包一层只会
// 多一次通知; 纯函数入口 [fromMediaQuery] 让单测/黄金测试不用 pump widget。
//
// **面板一律传已乘过 textScaler 的内容高**(用 [rowExtentFor] 算行高, 不要用基准
// 48/56): 否则 1.625 字号下面板比内容矮, 最后一行被裁掉 —— 不会报 overflow,
// 只是"看不见"(设计稿 ④ 记过这条)。算不出内容高的面板传 `double.infinity`,
// 退回"比例上限与可用高取小"的旧行为。
// ───────────────────────────────────────────────────────────────────────────

/// 面板顶部拖拽条(route 自己画的 `_DragHandle`)占掉的竖向空间。
///
/// 拖拽条在 builder **之外**, 所以面板自己算"能用多高"时必须把它让出来,
/// 否则面板 + 拖拽条会顶出屏幕(实测 sheet 高 = 面板高 + 48)。
const double kSheetDragHandleHeight = 48;

/// 面板可用高最多占屏高的多少(再高就连拖拽条都贴到状态栏了)。
const double kSheetMaxScreenRatio = 0.92;

/// 设备实际尺寸驱动的一组留白/面板高度口径。
///
/// 唯一的取用入口是 [of](或测试里的 [fromMediaQuery]); 内部只依赖
/// `MediaQuery.sizeOf / viewPaddingOf / viewInsetsOf / textScalerOf`。
@immutable
class AppMetrics {
  const AppMetrics._({
    required this.size,
    required this.viewPadding,
    required this.viewInsets,
    required this.textScaler,
  });

  /// 纯函数入口: 单测/黄金测试直接喂 [MediaQueryData], 不需要 pump widget。
  factory AppMetrics.fromMediaQuery(MediaQueryData mq) => AppMetrics._(
    size: mq.size,
    viewPadding: mq.viewPadding,
    viewInsets: mq.viewInsets,
    textScaler: mq.textScaler,
  );

  /// 页面内的唯一取用入口。
  static AppMetrics of(BuildContext context) => AppMetrics._(
    size: MediaQuery.sizeOf(context),
    viewPadding: MediaQuery.viewPaddingOf(context),
    viewInsets: MediaQuery.viewInsetsOf(context),
    textScaler: MediaQuery.textScalerOf(context),
  );

  /// 视口逻辑尺寸。
  final Size size;

  /// 系统竖向内缩(状态栏 / 导航栏 / 手势条), **不随键盘变化**。
  final EdgeInsets viewPadding;

  /// 键盘等屏幕内输入区的内缩(面板要避开它)。
  final EdgeInsets viewInsets;

  /// 当前系统字号(含应用内「界面字号」的乘法叠加)。
  final TextScaler textScaler;

  /// 布局档位(只管"排几栏、导航在哪", 与呼吸量互不调用)。
  LayoutTier get tier => layoutTierFor(size.width);

  /// 屏高的亚线性系数(见类头的三条算式)。
  double get _heightScale {
    final h = size.height;
    // 错误约束(NaN)/ 零高: 退回锚点 ⇒ 几何等于旧常量, 与 [layoutTierFor] 的 NaN 口径同源
    if (h.isNaN || h <= 0) return 1;
    return math.sqrt(math.max(1, h / 800)); // 无限高 ⇒ 无限大, 由各 getter 的 clamp 封顶
  }

  /// `round(base × scale)` 并夹在 `[min, max]`; 非有限输入一律取封顶值。
  double _breathing(double base, double min, double max) {
    final v = base * _heightScale;
    if (!v.isFinite) return max;
    return v.roundToDouble().clamp(min, max);
  }

  /// 页面顶部留白: 8 @797/800, 10 @1280, 8 @640。
  double get pageTopInset => _breathing(8, 8, 16);

  /// 整页列表底部呼吸量(不含系统手势区, 见 [listBottomPadding]): 24 @797/800,
  /// 30 @1280, 24 @640。
  double get listBottomBreathing =>
      _breathing(kListBottomBreathing, kListBottomBreathing, 40);

  /// 区块之间的垂直间距: 16 @797/800, 20 @1280, 16 @640。
  double get sectionGap => _breathing(kSectionGap, kSectionGap, 24);

  /// 可滚动页面的标准 padding(与 [kPageInsets] 同形, 只是顶部/底部跟着屏高走)。
  EdgeInsets get pageInsets => EdgeInsets.fromLTRB(
    kPagePadding,
    pageTopInset,
    kPagePadding,
    listBottomBreathing,
  );

  /// 网格页的内边距(与 [kGridInsets] 同形: 顶部固定 4, 底部是呼吸量)。
  EdgeInsets get gridInsets =>
      EdgeInsets.fromLTRB(kPagePadding, 4, kPagePadding, listBottomBreathing);

  /// 整页列表的底部留白 = 呼吸量 + **本页还没被吃掉的**系统手势区。
  ///
  /// 语义与 [listBottomPadding] 完全相同(底部 inset 的归属见那里的注释), 只是呼吸量
  /// 换成本档的值。新代码优先用这个, 不要手抄 `24 + viewPaddingOf(context).bottom`。
  double listBottomPadding(BuildContext context) =>
      listBottomBreathing + MediaQuery.viewPaddingOf(context).bottom;

  /// 固定行高(与 [rowExtentFor] 同一口径: 基准 × 系统字号, 上限 2 倍)。
  /// 内容高要按行数算时用它, 不要自己乘 textScaler。
  double rowExtent([double base = kRowExtent]) =>
      base * textScaler.scale(1).clamp(1.0, 2.0);

  /// 浮层正文可用的最大高: 屏高 − 系统竖向内缩 − 键盘(不预留拖拽条)。
  ///
  /// 对话框(没有拖拽条)的正文预算用它, 面板用 [sheetAvailHeight]。
  double get screenAvailHeight {
    final h = _heightForSheets;
    if (h <= 0) return 0;
    final avail = h - viewPadding.vertical - _keyboardInset;
    if (!avail.isFinite) return avail > 0 ? avail : 0; // 无限高保持无限, -inf/NaN 当 0
    return math.max(0.0, avail);
  }

  /// 面板能用的最大高: 屏高 − 系统竖向内缩 − 键盘 − 拖拽条, 且 ≤ [kSheetMaxScreenRatio] × 屏高。
  ///
  /// 3 键导航(48)/ 手势条(24)/ 键盘弹起的三种机器都靠这一条兜住: 面板永远不会顶到
  /// 屏幕底边(被系统键压住)也不会被键盘埋掉。
  double get sheetAvailHeight {
    final avail = screenAvailHeight - kSheetDragHandleHeight;
    if (!avail.isFinite) return avail;
    final cap = _heightForSheets * kSheetMaxScreenRatio;
    return math.max(0.0, math.min(avail, cap));
  }

  /// 键盘内缩(负值/NaN 当 0; 无限大当整屏 ⇒ 比例上限归零)。
  double get _keyboardInset {
    final v = viewInsets.bottom;
    if (v.isNaN || v <= 0) return 0;
    return v;
  }

  /// 面板高度(内容驱动 + 双夹), 这是「修黑边」的主入口:
  ///
  ///     比例上限 = ratio × 屏高 − 键盘        (旧代码的 0.6H / 0.75H − 键盘)
  ///     下限     = min(minHeight, 比例上限, 可用高)
  ///     面板高   = clamp( max( min(内容高, 比例上限), 下限 ), 0, 可用高 )
  ///
  /// 也就是「内容驱动 → 比例上限 → 下限 → 可用高」四段, 每一项都只能把高度往小改。
  ///
  /// 取值顺序(改顺序会溢出, 见设计稿 ④ 的横屏例子):
  ///  1. [contentHeight] 先与**比例上限**取小: `ratio × 屏高 − 键盘`, 与旧代码
  ///     `0.6H` / `0.75H − 键盘` 逐 dp 相同 ⇒ 长列表(内容超过比例上限)几何零变化,
  ///     只有短内容收身;
  ///  2. 再与下限取大([minHeight], 但下限本身也不许超过比例上限与可用高 —— 否则
  ///     300dp 高的小窗口上 240 的下限会把面板撑到 80% 屏高);
  ///  3. 最后与 [sheetAvailHeight] 取小(横屏 360 高、3 键导航、键盘都在这一步兜住)。
  ///
  /// [contentHeight] 必须是**已乘 textScaler** 的内容高; 算不出来就传
  /// `double.infinity` ⇒ 结果 = `min(比例上限, 可用高)`, 即"旧行为再夹一道可用高"。
  double sheetHeightFor({
    required double contentHeight,
    double ratio = 0.6,
    double minHeight = 240,
  }) {
    final avail = sheetAvailHeight;
    final h = _heightForSheets;
    final ratioCap = math.max(0.0, ratio * h - _keyboardInset);
    final wanted = contentHeight.isNaN ? double.infinity : contentHeight;
    final floor = math.min(
      minHeight.isFinite ? minHeight : 0.0,
      math.min(ratioCap, avail),
    );
    final target = math.max(math.min(wanted, ratioCap), floor);
    if (!target.isFinite) return avail; // 屏高与内容高都无限: 只能退回可用高
    return target.clamp(0.0, avail);
  }

  /// 面板算式里的"屏高": NaN 退回锚点 800(几何等于旧常量), 零/负高当 0,
  /// 无限高保持无限(由各处的 clamp 封顶)。
  double get _heightForSheets {
    final h = size.height;
    if (h.isNaN) return 800;
    if (h <= 0) return 0;
    return h;
  }
}
