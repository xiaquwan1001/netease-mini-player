import 'dart:async';

import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:material_ui/material_ui.dart';

import '../adaptive_text.dart';
import '../app_settings.dart';
import '../app_sheet.dart';
import '../async_view.dart';
import '../cloud_page.dart' show showCloudPage;
import '../cover_row.dart';
import '../digital_album_page.dart';
import '../layout.dart';
import '../library_view.dart' show LikedPreview;
import '../messages_page.dart';
import 'my_collections_page.dart';
import '../net_retry.dart';
import '../platform.dart'
    show PlatformBridge, kAnnualReportUrl, kAnnualReportYear;
import '../playback_bridge.dart';
import '../profile_header.dart';
import '../ranking_view.dart';
import '../recent_order.dart';
import '../rust/api_all.dart' as rust;
import '../section_header.dart';
import '../user_page.dart' show showUserPage;
import '../song_actions.dart';
import '../song_tile.dart' show SongRow;
import '../toast.dart' show showToast;
import '../i18n/i18n.dart';

/// "我的": 个人资料卡 / 我的主页入口 / 简介(可编辑) /
/// 我喜欢 / 收藏歌单 / 收藏专辑 / 收藏播客 / 最近听过 / 听歌排行.
/// 关注艺人 + 关注动态都在独立的"关注"底部 tab(艺人分类在那边横向展示)。
/// 所有区块独立加载; 未登录时只显示登录引导.
///
/// 2026-11 需求 1/2: 资料卡下面这几块与「其他用户主页」对齐 —— 简介空时也给文案,
/// 「我的主页」跳到同一个 [UserPage], 不再为"自己"另写一份资料页。
/// 整页下拉刷新会重拉资料并把各区块换 key 重挂载。
///
/// 用户反馈 15(2026-11): **本页不再单独展示「我的动态」** —— 动态只有一处入口,
/// 就是「我的主页」的「动态」tab(资料卡下方那个整行按钮), 少一份预览就少一处
/// 不一致(预览只显示 3 条、点进详情还要跳两层)。
///
/// 排序口径(用户 2026-11): 最近有交互的优先展示 ——
/// 收藏专辑默认在收藏播客之前, 但两个区块谁最近被打开/播放过谁在前;
/// 区块内条目(歌单/专辑/播客)也按最近一次交互倒序(规则见 [sortByRecentInteraction])。
class MineView extends StatefulWidget {
  const MineView({
    super.key,
    required this.loggedIn,
    required this.onLogin,
    required this.onOpenAccounts,
    required this.onOpenPlaylist,
    required this.onOpenPodcast,
    required this.onOpenAlbum,
    required this.onOpenRecent,
    required this.onOpenFollows,
    required this.onOpenFolloweds,
    required this.onOpenLiked,
    this.onOpenMessages,
    this.onOpenMedals,
    this.onOpenVip,
    this.loadMessageCounts,
    this.likedPlaylistId,
    this.loadLiked,
    this.loadPlaylists,
    this.loadPodcasts,
    this.loadProfile,
    this.loadRecent,
    this.loadRanking,
    this.loadAlbums,
    this.saveSignature,
  });

  final bool loggedIn;
  final VoidCallback onLogin;
  final VoidCallback onOpenAccounts;
  final void Function(rust.Playlist playlist) onOpenPlaylist;
  final void Function(rust.PodcastRadio radio) onOpenPodcast;
  final void Function(rust.AlbumItem album) onOpenAlbum;
  final VoidCallback onOpenRecent;

  /// 资料卡上的"关注 N" / "粉丝 N"
  /// 返回 Future: 列表页 pop 后资料卡要重拉一次, 让关注/取关后的数字立即更新。
  final Future<void> Function() onOpenFollows;
  final Future<void> Function() onOpenFolloweds;

  /// 打开"我喜欢的音乐"详情页
  final VoidCallback onOpenLiked;

  /// 打开消息中心(不传就不显示入口)
  final VoidCallback? onOpenMessages;

  /// 等级/勋章墙入口(未登录或未接线时不显示)
  final VoidCallback? onOpenMedals;

  /// 黑胶会员入口(审查 P1-7.9: 会员是账号资产, 从设置搬到「我的」;
  /// 不传则不显示该行)
  final VoidCallback? onOpenVip;

  /// 未读计数(缺省走 rust.messageCounts)
  final MessageCountsLoader? loadMessageCounts;

  /// "我喜欢的音乐"歌单 id(可为 null = 尚未解析出来): 点播该区块的曲目时
  /// 作为队列来源标记传给 [PlaybackBridge.playSongs], 详情页"定位正在播放"才有依据。
  final BigInt? likedPlaylistId;

  final Future<List<rust.SongDto>> Function()? loadLiked;
  final Future<List<rust.Playlist>> Function()? loadPlaylists;
  final Future<List<rust.PodcastRadio>> Function()? loadPodcasts;
  final Future<rust.ProfileDetail> Function()? loadProfile;
  final Future<List<rust.SongDto>> Function()? loadRecent;

  /// 听歌排行("all" 总量 / "week" 当周). 缺省走 rust.playRanking.
  final RankingLoader? loadRanking;

  /// 收藏的专辑(需登录). 缺省走 rust.subscribedAlbums.
  final Future<List<rust.AlbumItem>> Function()? loadAlbums;

  /// 保存简介. 生产入口由 tab_builder 注入真实现(FFI updateSignature);
  /// 为空时只弹输入框并提示"当前入口还没接入后端接口", 不伪造成功。
  final Future<void> Function(String signature)? saveSignature;

  @override
  State<MineView> createState() => _MineViewState();
}

class _MineViewState extends State<MineView> {
  /// 下拉刷新代际: 变一次就让各区块换 key 重挂载(= 真正重拉数据)。
  /// 区块本身开了 keepAlive, 不换 key 的话 setState 只会复用旧数据。
  int _dataGeneration = 0;

  /// 我的资料(简介/等级/uid)。由本层持有: 资料卡、简介区块、动态区块都要用,
  /// 放在这里只发一次请求(之前资料卡自己拉一份, 再加两块就得拉三份)。
  rust.ProfileDetail? _profile;

  @override
  void initState() {
    super.initState();
    if (widget.loggedIn) unawaited(_loadProfile());
  }

  @override
  void didUpdateWidget(covariant MineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.loggedIn && !oldWidget.loggedIn) unawaited(_loadProfile());
    if (!widget.loggedIn && _profile != null) _profile = null;
  }

  Future<void> _loadProfile() async {
    if (!widget.loggedIn) return;
    try {
      final detail = await retryNetwork(
        widget.loadProfile ?? rust.profileDetail,
      );
      if (!mounted) return;
      setState(() => _profile = detail);
    } catch (_) {
      // 资料是锦上添花: 失败只保留默认背景/昵称与「还没填写简介」的空态
    }
  }

  /// 资料卡用的 detail: 简介就展示在昵称下方(用户反馈 6), 原样传。
  rust.ProfileDetail? get _headerDetail => _profile;

  /// 关注/粉丝列表页里可能关注/取关了, 返回后重拉资料卡让数字立即更新。
  Future<void> _openFollowList(Future<void> Function() open) async {
    await open();
    if (!mounted || !widget.loggedIn) return;
    await _loadProfile();
  }

  /// 打开「我对外的主页」—— 与「其他用户主页」是同一个组件([showUserPage]),
  /// 不再另写一份资料卡; 默认落在「动态」tab(用户反馈 15: 动态只在那里看)。
  Future<void> _openSelfPage({String initialTab = '动态'}) async {
    final uid = _profile?.userId;
    if (uid == null) return;
    await showUserPage(
      context,
      userId: uid,
      fallbackNickname: _profile?.nickname,
      initialTab: tr(initialTab),
    );
  }

  /// 编辑简介: 生产入口由 tab_builder 注入 [saveSignature] 走真保存
  /// (FFI updateSignature → Rust /api/user/profile/update)。
  /// 仅在调用方未注入实现时弹安全提示, 不伪造成功。
  Future<void> _editSignature() async {
    final text = await showAppDialog<String>(
      context,
      builder: (_) => _SignatureEditDialog(initial: _profile?.signature ?? ''),
    );
    if (text == null || !mounted) return;
    final save = widget.saveSignature;
    if (save == null) {
      showToast(context, tr('当前入口还没接入后端接口(未注入保存实现), 暂不生效'));
      return;
    }
    try {
      await save(text);
      if (!mounted) return;
      showToast(context, tr('简介已保存'));
      await _loadProfile();
    } catch (e) {
      if (!mounted) return;
      showToast(
        context,
        trArgs('保存失败: {0}', <Object?>[friendlyError(e)]),
        isError: true,
      );
    }
  }

  Future<List<rust.Playlist>> Function() get _playlists => () async {
    final all = await (widget.loadPlaylists ?? rust.myPlaylists)();
    // 「我喜欢的音乐」有独立的「我喜欢」区块, 不再混进「收藏的歌单」列表
    return [
      for (final p in all)
        if (!p.special) p,
    ];
  };
  Future<List<rust.PodcastRadio>> Function() get _podcasts =>
      widget.loadPodcasts ?? (() => rust.subscribedPodcasts(limit: 50));
  Future<List<rust.AlbumItem>> Function() get _albums =>
      widget.loadAlbums ?? (() => rust.subscribedAlbums(limit: 50));

  Future<void> _openAnnualReport() async {
    try {
      await PlatformBridge.openWebPage(url: kAnnualReportUrl);
    } catch (error) {
      if (!mounted) return;
      final message = switch (error) {
        PlatformException(code: 'cancelled') => null,
        PlatformException(code: 'web_page_unavailable') ||
        MissingPluginException() => tr('当前平台暂不支持查看年度听歌报告'),
        _ => tr('年度听歌报告打开失败，请重试或重新登录'),
      };
      if (message != null) showToast(context, message, isError: true);
    }
  }

  /// 播放历史: 云端优先, 未登录/空/失败时的本地回落由 Rust 侧 `recent_songs` 内部做完
  /// (core/crates/ncm-ffi/src/api/search.rs, 返回前调 `local_recent_songs`),
  /// UI 不再重复回落一层; 真异常交给下面 AsyncView 的错误态.
  Future<List<rust.SongDto>> _loadRecent() {
    return retryNetwork(
      widget.loadRecent ?? (() => rust.recentSongs(limit: 20)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.loggedIn) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.account_circle,
                size: 56,
                color: Theme.of(context).colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(tr('登录后查看我喜欢的音乐、收藏歌单/播客和关注艺人')),
              const SizedBox(height: kSectionGap),
              FilledButton(onPressed: widget.onLogin, child: Text(tr('登录'))),
            ],
          ),
        ),
      );
    }
    // 账号资产(黑胶会员/音乐云盘/数字专辑/等级勋章): 只保留原有入口与原文案,
    // 位置统一收进下面的「我的资产」格子(审计 P7)。
    final assetTiles = <Widget>[
      if (widget.onOpenVip != null)
        _AssetTile(
          icon: Icons.workspace_premium_outlined,
          title: tr('黑胶会员'),
          subtitle: tr('每日签到 / 任务 / 成长值'),
          onTap: widget.onOpenVip!,
        ),
      // 年度听歌报告是官方 H5 活动页(非公开 API): Android / 桌面内嵌 WebView
      // 打开前注入 Rust 当前会话 cookie; 仅 Linux / Windows 缺 WebView 时回退到系统浏览器。
      _AssetTile(
        icon: Icons.insights_outlined,
        title: tr('年度听歌报告'),
        subtitle: trArgs('{0} 年 · 官方活动页', <Object?>[kAnnualReportYear]),
        onTap: _openAnnualReport,
      ),
      if (widget.loggedIn)
        _AssetTile(
          icon: Icons.cloud_outlined,
          title: tr('音乐云盘'),
          subtitle: tr('已上传的歌曲 · 播放 / 删除'),
          onTap: () => showCloudPage(
            context,
            onPlay: (song) => PlaybackBridge.instance.playSongs([
              rust.SongDto(
                id: song.songId,
                name: song.name,
                artist: song.artist,
                artistId: BigInt.zero,
                album: song.album,
                albumId: BigInt.zero,
                coverUrl: song.coverUrl,
                durationMs: BigInt.zero,
                fee: 0,
                vip: false,
                paid: false,
                playable: true,
              ),
            ], 0),
          ),
        ),
      if (widget.loggedIn)
        _AssetTile(
          icon: Icons.album_outlined,
          title: tr('数字专辑(只读)'),
          subtitle: tr('已购专辑 / 已购单曲 / 详情销量'),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => const DigitalAlbumPage()),
          ),
        ),
      if (widget.loggedIn && widget.onOpenMedals != null)
        _AssetTile(
          icon: Icons.military_tech_outlined,
          title: tr('等级与勋章'),
          subtitle: tr('等级进度 / 勋章墙(只读)'),
          onTap: widget.onOpenMedals!,
        ),
    ];
    return RefreshIndicator(
      onRefresh: () async {
        setState(() => _dataGeneration += 1);
        await _loadProfile();
      },
      // 横向栅格见 layout.dart: 卡片外边缘距屏 12, 卡片内行内容 12+4 = 16。
      // 之前是「页面 12 + 行 12 = 24 起步」, 再叠 leading 后文字被推到 1/4 屏宽外。
      // 标题与 leading 的间距从 Material 默认 16 收到 kRowTitleGap(8)。
      child: ListTileTheme(
        data: const ListTileThemeData(
          contentPadding: kCardRowPadding,
          horizontalTitleGap: kRowTitleGap,
        ),
        // 非惰性整页滚动(不用 ListView): 本页是固定少数几个区块(资料卡/我喜欢/
        // 歌单/专辑/播客/最近听过/排行/资产), 高度各不相同且异步到达。ListView 按
        // 已构建子项的平均高度估算未构建子项, 快甩时 maxScrollExtent 会先按估算值
        // (实测 1749)跑到某处再塌到真实值(1101) → 位置被纠偏、区块被回收重挂载,
        // keepAlive 的首帧通知还没落下就 dispose 了, 于是每次重挂载重新取数、闪回
        // 加载态(我的页上下抽搐回归)。这里一次性构建整页区块: 滚动区总高第一次
        // 量准后不再变, 滚动期间区块不卸载, 已加载的专辑/播客/歌单/我喜欢/最近/
        // 排行不消失不重拉; 横向 CoverRow 仍是懒构建(只建屏幕上可见的封面卡),
        // 不会额外拉取全部封面, 内存/图片缓存口径不变。
        child: SingleChildScrollView(
          // 底部 = 呼吸量 + 还没被底部条吃掉的手势区(见 listBottomPadding)
          padding: kPageInsets.copyWith(bottom: listBottomPadding(context)),
          child: Column(
            // ListView 的 sliver 会给每个子项紧贴满宽; 这里显式 stretch 保持同一
            // 布局口径(否则未显式撑宽的区块会按内容宽度居中)。
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ProfileHeader(
                detail: _headerDetail,
                fallbackNickname: widget.loggedIn ? tr('我的账号') : null,
                loggedIn: widget.loggedIn,
                onTap: widget.loggedIn ? widget.onOpenAccounts : widget.onLogin,
                onTapFollows: widget.loggedIn
                    ? () => _openFollowList(widget.onOpenFollows)
                    : null,
                onTapFolloweds: widget.loggedIn
                    ? () => _openFollowList(widget.onOpenFolloweds)
                    : null,
                // 简介并进昵称下方(用户反馈 6): 行内「编辑简介」, 不再单独一个区块
                onEditSignature: widget.loggedIn ? _editSignature : null,
              ),
              if (widget.loggedIn) ...[
                const SizedBox(height: kCardGap),
                // 需求 1/2: 「我的」页与「其他用户主页」统一结构 ——
                // 简介(空也给文案 + 编辑入口) / 跳到自己对外的主页形态。
                // 用户反馈 15: 动态并进「我的主页」的「动态」tab, 这里不再单列预览区块;
                // 入口因此升格成整行主按钮(见 [_SelfPageEntry])。
                _SelfPageEntry(
                  key: ValueKey('mine-self-page-$_dataGeneration'),
                  enabled: _profile != null,
                  onOpen: () => _openSelfPage(),
                ),
              ],
              if (widget.onOpenMessages != null) ...[
                const SizedBox(height: kCardGap),
                MessageEntryCard(
                  // 下拉刷新换 key 重挂载 ⇒ 未读数跟着重取(与同页其它区块同一机制)
                  key: ValueKey('mine-msg-$_dataGeneration'),
                  onOpen: widget.onOpenMessages!,
                  load: widget.loadMessageCounts,
                ),
              ],
              const SizedBox(height: kSectionGap),
              _LikedSection(
                key: ValueKey('mine-liked-$_dataGeneration'),
                load: widget.loadLiked,
                likedPlaylistId: widget.likedPlaylistId,
                onOpenAll: widget.onOpenLiked,
              ),
              const SizedBox(height: kSectionGap),
              _PlaylistsSection(
                key: ValueKey('mine-playlists-$_dataGeneration'),
                load: _playlists,
                onOpen: widget.onOpenPlaylist,
                onOpenAll: () => showMyPlaylistsPage(
                  context,
                  load: _playlists,
                  onOpen: widget.onOpenPlaylist,
                ),
              ),
              const SizedBox(height: kSectionGap),
              _AlbumPodcastSections(
                key: ValueKey('mine-album-podcast-$_dataGeneration'),
                loadAlbums: _albums,
                loadPodcasts: _podcasts,
                onOpenAlbum: widget.onOpenAlbum,
                onOpenPodcast: widget.onOpenPodcast,
                onOpenAllAlbums: () => showMyAlbumsPage(
                  context,
                  load: _albums,
                  onOpen: widget.onOpenAlbum,
                ),
                onOpenAllPodcasts: () => showMyPodcastsPage(
                  context,
                  load: _podcasts,
                  onOpen: widget.onOpenPodcast,
                ),
              ),
              const SizedBox(height: kSectionGap),
              _RecentSection(
                key: ValueKey('mine-recent-$_dataGeneration'),
                load: _loadRecent,
                onOpenAll: widget.onOpenRecent,
              ),
              const SizedBox(height: kSectionGap),
              _RankingSection(
                key: ValueKey('mine-ranking-$_dataGeneration'),
                load: widget.loadRanking,
                onOpenAll: () =>
                    showPlayRanking(context, load: widget.loadRanking),
              ),
              if (assetTiles.isNotEmpty) ...[
                const SizedBox(height: kSectionGap),
                // 审计 P7: 四张账号资产卡原先与内容区块平级堆叠, 首屏被资产吃掉。
                // 现在压成 2×2 图标格并降到页面末尾 —— 入口/文案/回调都不变,
                // 只是不再与「我喜欢/收藏」抢首屏。
                SectionTitle(tr('我的资产'), icon: Icons.inventory_2_outlined),
                _AssetGrid(tiles: assetTiles),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- 我的主页 / 简介 ----------------

/// 编辑简介的输入弹窗。
///
/// controller 必须由**弹窗自己**持有并随 State 释放: 之前在调用方的 finally 里
/// dispose, 此时弹窗路由还在做退出动画、TextField 仍在 build, 会抛
/// "A TextEditingController was used after being disposed"。
class _SignatureEditDialog extends StatefulWidget {
  const _SignatureEditDialog({required this.initial});

  /// 当前简介(预填到输入框)
  final String initial;

  @override
  State<_SignatureEditDialog> createState() => _SignatureEditDialogState();
}

class _SignatureEditDialogState extends State<_SignatureEditDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('编辑简介')),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLines: 3,
        maxLength: 60,
        decoration: InputDecoration(hintText: tr('介绍一下自己(最多 60 字)')),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(tr('保存')),
        ),
      ],
    );
  }
}

/// 「我的主页」入口: 我对外可见的那一版(与「其他用户主页」是同一个页面组件).
///
/// 用户反馈 15: 本页的「我的动态」区块已删除, 动态统一在主页的「动态」tab 里看 ——
/// 所以这个入口从"一行小字"升格成资料卡下方的**整行主按钮**(FilledButton.tonalIcon
/// 铺满整行), 默认直达「动态」tab。
///
/// 资料还没落地(uid 未知)时禁用而不是隐藏 —— 用户能提前看到"这里有一扇门",
/// 点击无效果比整块时有时无更不迷惑。
class _SelfPageEntry extends StatelessWidget {
  const _SelfPageEntry({
    super.key,
    required this.enabled,
    required this.onOpen,
  });

  final bool enabled;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: kCardMargin,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(kPagePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton.tonalIcon(
              onPressed: enabled ? onOpen : null,
              icon: const Icon(Icons.badge_outlined),
              label: Text(tr('我的主页')),
            ),
            const SizedBox(height: 8),
            Text(
              tr('动态 / 公开歌单 / 资料都在这里(动态已并入主页的「动态」tab)'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------- 账号资产(我的资产) ----------------

/// 「我的资产」格子: 两列图标行, 行间用 [Divider] 分隔(审计 P7)。
///
/// 原来四张资产卡(黑胶会员/音乐云盘/数字专辑/等级勋章)与内容区块平级堆叠,
/// 首屏被资产吃掉; 压成 2×2 后同样的入口与文案仍在一屏可见, 但只占两张卡的高度。
/// 单数项时右列留空(不把最后一项拉满整行, 否则与上一行错位)。
class _AssetGrid extends StatelessWidget {
  const _AssetGrid({required this.tiles});

  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: kCardMargin,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < tiles.length; i += 2) ...[
            if (i > 0) const Divider(height: 1),
            Row(
              children: [
                Expanded(child: tiles[i]),
                Expanded(
                  child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox(),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 资产格子里的一格: 图标 + 名称 + 一句说明(与原来资产卡的副标题同文)。
///
/// 文字不写死行数: 名称走 [AdaptiveText] 的单行 ellipsis 形态, 说明同口径,
/// 300dp + 大字号下只截断不溢出。
class _AssetTile extends StatelessWidget {
  const _AssetTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: kPagePadding,
          vertical: kSectionHeaderGap,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: theme.colorScheme.primary),
            const SizedBox(height: kSectionTitleGap),
            AdaptiveText(
              title,
              mode: AdaptiveTextMode.ellipsis,
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: kCardGap),
            AdaptiveText(
              subtitle,
              mode: AdaptiveTextMode.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------- 我喜欢 ----------------

class _LikedSection extends StatelessWidget {
  const _LikedSection({
    super.key,
    required this.load,
    required this.likedPlaylistId,
    required this.onOpenAll,
  });

  final Future<List<rust.SongDto>> Function()? load;

  /// 队列来源标记(我喜欢的音乐歌单 id); null = 尚未解析出来
  final BigInt? likedPlaylistId;
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: tr('我喜欢的音乐'),
          icon: Icons.favorite_outline,
          trailing: SectionSeeAllButton(label: tr('查看全部'), onTap: onOpenAll),
        ),
        AsyncView<LikedPreview?>(
          load: () => LikedPreview.load(load),
          emptyText: tr('还没有喜欢的歌曲'),
          // 收敛: 四态(加载/错误/空/数据)统一交给 AsyncView, 不再各页一份私有实现。
          keepAlive: true,
          builder: (context, page, reload) {
            final songs = page!.songs;
            final playable = [
              for (final s in songs)
                if (s.playable) s,
            ];
            final preview = songs.take(8).toList();
            return Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < preview.length; i++)
                    SongRow.cardPreview(
                      song: preview[i],
                      // 与同页入口行同一栅格: 卡片边缘 12 + 行内 4 = 16
                      padding: kCardRowPadding,
                      // 行尾「…」+ 更多按钮封顶 45%(列表行审计 B9)
                      capTrailing: true,
                      // 「我喜欢」里的曲目天然已喜欢: 不画红心标记, 不走宿主回落
                      showLike: false,
                      // 行尾 "..." = 统一歌曲菜单(我喜欢按歌单来源)
                      menuSource: SongActionSource.playlist,
                      // 正在播放那首的高亮由 SongRow 读全局 nowPlayingSongId
                      tapOnlyWhenPlayable: true,
                      onTap: () {
                        final index = playable.indexWhere(
                          (s) => s.id == preview[i].id,
                        );
                        PlaybackBridge.instance.playSongs(
                          playable,
                          index < 0 ? 0 : index,
                          playlistId: likedPlaylistId,
                          loadMore: page.continuation(),
                        );
                      },
                    ),
                  // 预览被截断时在卡片末尾单独一行给出总数(不塞进最后一首的行尾)
                  if (page.total > preview.length)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      child: SizedBox(
                        width: double.infinity,
                        child: Text(
                          trArgs('共 {0} 首', <Object?>[page.total]),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

// ---------------- 歌单 / 播客 ----------------

class _PlaylistsSection extends StatelessWidget {
  const _PlaylistsSection({
    super.key,
    required this.load,
    required this.onOpen,
    required this.onOpenAll,
  });

  final Future<List<rust.Playlist>> Function() load;
  final void Function(rust.Playlist playlist) onOpen;

  /// 二级整页("查看全部")
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    // 交互记录变了要重排, 所以按域订阅(数据由 AsyncView 持有,
    // rebuild 只重算顺序, 不会重新取数)。音量滑块等其它域的通知不重建本页。
    return AppSettingsScopedBuilder(
      domains: const {
        AppSettingsDomain.appearance,
        AppSettingsDomain.interactions,
      },
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: tr('收藏的歌单'),
            icon: Icons.queue_music_outlined,
            trailing: SectionSeeAllButton(label: tr('查看全部'), onTap: onOpenAll),
          ),
          AsyncView<List<rust.Playlist>>(
            load: load,
            emptyText: tr('还没有收藏歌单'),
            keepAlive: true,
            // 高度交给 CoverRow(按系统字号自适应), 不再写死 176 ——
            // 1.625 字号下两行文字会顶出固定的 176 高度。
            // 用户反馈 16: 设置里的「一排 / 两排」也作用于这里(不只推荐页)。
            builder: (context, lists, reload) => CoverRow(
              rows: AppSettings.instance.coverRows,
              children: [
                for (final pl in sortByRecentInteraction(
                  lists,
                  (pl) => pl.id,
                  (id) =>
                      AppSettings.instance.lastInteractionMs('playlist', id),
                ))
                  CoverCard(
                    coverUrl: pl.coverUrl,
                    title: pl.special ? tr('我喜欢的音乐') : pl.name,
                    subtitle: trArgs('{0} 首', <Object?>[pl.trackCount]),
                    onTap: () => onOpen(pl),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PodcastsSection extends StatelessWidget {
  const _PodcastsSection({
    super.key,
    required this.load,
    required this.onOpen,
    required this.onOpenAll,
  });

  final Future<List<rust.PodcastRadio>> Function() load;
  final void Function(rust.PodcastRadio radio) onOpen;

  /// 二级整页("查看全部")
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: tr('收藏的播客'),
          icon: Icons.podcasts_outlined,
          trailing: SectionSeeAllButton(label: tr('查看全部'), onTap: onOpenAll),
        ),
        AsyncView<List<rust.PodcastRadio>>(
          load: load,
          emptyText: tr('还没有收藏播客'),
          keepAlive: true,
          builder: (context, radios, reload) => CoverRow(
            // 用户反馈 16: 一排 / 两排同样作用于「收藏的播客」
            rows: AppSettings.instance.coverRows,
            children: [
              // 最近播放/打开过的播客排在前面(无记录保持后端顺序)
              for (final r in sortByRecentInteraction(
                radios,
                (r) => r.id,
                (id) => AppSettings.instance.lastInteractionMs('podcast', id),
              ))
                CoverCard(
                  coverUrl: r.coverUrl,
                  title: r.name,
                  subtitle: [
                    if (r.djName.isNotEmpty) r.djName,
                    if (r.programCount > BigInt.zero)
                      trArgs('{0} 集', <Object?>[r.programCount]),
                  ].join(' · '),
                  onTap: () => onOpen(r),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------- 收藏的专辑 ----------------

class _AlbumsSection extends StatelessWidget {
  const _AlbumsSection({
    super.key,
    required this.load,
    required this.onOpen,
    required this.onOpenAll,
  });

  final Future<List<rust.AlbumItem>> Function() load;
  final void Function(rust.AlbumItem album) onOpen;

  /// 二级整页("查看全部")
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: tr('收藏的专辑'),
          icon: Icons.album_outlined,
          trailing: SectionSeeAllButton(label: tr('查看全部'), onTap: onOpenAll),
        ),
        AsyncView<List<rust.AlbumItem>>(
          load: load,
          emptyText: tr('还没有收藏专辑(在专辑页点收藏)'),
          keepAlive: true,
          builder: (context, albums, reload) => CoverRow(
            // 用户反馈 16: 一排 / 两排同样作用于「收藏的专辑」
            rows: AppSettings.instance.coverRows,
            children: [
              // 最近播放/打开过的专辑排在前面(无记录保持后端顺序)
              for (final a in sortByRecentInteraction(
                albums,
                (a) => a.id,
                (id) => AppSettings.instance.lastInteractionMs('album', id),
              ))
                CoverCard(
                  coverUrl: a.coverUrl,
                  title: a.name,
                  subtitle: [
                    if (a.artist.isNotEmpty) a.artist,
                    if (a.trackCount > BigInt.zero)
                      trArgs('{0} 首', <Object?>[a.trackCount]),
                  ].join(' · '),
                  onTap: () => onOpen(a),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------- 收藏的专辑 / 收藏的播客(按最近交互互换前后) ----------------

/// 把"收藏的专辑"和"收藏的播客"两个区块按最近交互决定前后位置.
///
/// 口径(见 [compareSectionsByRecent]):
/// - 默认顺序: 收藏专辑 → 收藏播客;
/// - 谁最近被交互过(取该区块内最新一条的时间戳)谁在前, 持平时按默认顺序.
///
/// 为什么由本组件(父层)持有数据: 区块间次序要同时拿到两边的列表才能算, 单个区块
/// 自己的 AsyncView 拿不到对方. 这里统一发起一次请求(仍用调用方注入的 loader),
/// 再把同一个 future 交给下面的 AsyncView 去渲染四态 —— 不会重复取数;
/// 取数失败时只影响排序(按默认顺序), 错误态仍由 AsyncView 展示。
class _AlbumPodcastSections extends StatefulWidget {
  const _AlbumPodcastSections({
    super.key,
    required this.loadAlbums,
    required this.loadPodcasts,
    required this.onOpenAlbum,
    required this.onOpenPodcast,
    required this.onOpenAllAlbums,
    required this.onOpenAllPodcasts,
  });

  final Future<List<rust.AlbumItem>> Function() loadAlbums;
  final Future<List<rust.PodcastRadio>> Function() loadPodcasts;
  final void Function(rust.AlbumItem album) onOpenAlbum;
  final void Function(rust.PodcastRadio radio) onOpenPodcast;
  final VoidCallback onOpenAllAlbums;
  final VoidCallback onOpenAllPodcasts;

  @override
  State<_AlbumPodcastSections> createState() => _AlbumPodcastSectionsState();
}

class _AlbumPodcastSectionsState extends State<_AlbumPodcastSections> {
  /// 已取到的数据, 只用来算区块间次序; 未完成/失败时保持 null(= 按默认顺序)。
  List<rust.AlbumItem>? _albums;
  List<rust.PodcastRadio>? _podcasts;

  Future<List<rust.AlbumItem>> _loadAlbums() {
    final future = widget.loadAlbums();
    unawaited(
      future.then(
        (list) {
          if (!mounted) return;
          setState(() => _albums = list);
        },
        onError: (Object _) {
          // 错误态由 AsyncView 渲染, 这里只需要"没有数据可排序"
        },
      ),
    );
    return future;
  }

  Future<List<rust.PodcastRadio>> _loadPodcasts() {
    final future = widget.loadPodcasts();
    unawaited(
      future.then((list) {
        if (!mounted) return;
        setState(() => _podcasts = list);
      }, onError: (Object _) {}),
    );
    return future;
  }

  @override
  Widget build(BuildContext context) {
    // 交互记录变化(打开过某个专辑/播客)要立刻换位置: 挂在 AppSettings 上重建。
    return AppSettingsScopedBuilder(
      domains: const {
        AppSettingsDomain.appearance,
        AppSettingsDomain.interactions,
      },
      builder: (context) {
        final settings = AppSettings.instance;
        final albumLatest = latestInteractionMs(
          _albums,
          (a) => a.id,
          (id) => settings.lastInteractionMs('album', id),
        );
        final podcastLatest = latestInteractionMs(
          _podcasts,
          (r) => r.id,
          (id) => settings.lastInteractionMs('podcast', id),
        );
        // >= 0 时专辑在前: 也包括"两边一样新/都没有记录"时的默认顺序
        final albumFirst =
            compareSectionsByRecent(albumLatest, podcastLatest) >= 0;
        final albums = _AlbumsSection(
          key: const ValueKey('mine-albums'),
          load: _loadAlbums,
          onOpen: widget.onOpenAlbum,
          onOpenAll: widget.onOpenAllAlbums,
        );
        final podcasts = _PodcastsSection(
          key: const ValueKey('mine-podcasts'),
          load: _loadPodcasts,
          onOpen: widget.onOpenPodcast,
          onOpenAll: widget.onOpenAllPodcasts,
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: albumFirst
              ? [albums, const SizedBox(height: kSectionGap), podcasts]
              : [podcasts, const SizedBox(height: kSectionGap), albums],
        );
      },
    );
  }
}

// ---------------- 听歌排行 ----------------

/// "我的"页下方的听歌排行: 总排行/当周切换 + 前 5 条 + 查看全部.
class _RankingSection extends StatelessWidget {
  const _RankingSection({
    super.key,
    required this.load,
    required this.onOpenAll,
  });

  final RankingLoader? load;
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(title: tr('听歌排行'), icon: Icons.leaderboard_outlined),
        PlayRankingView(load: load, compact: true, onOpenAll: onOpenAll),
      ],
    );
  }
}

// ---------------- 最近听过 ----------------

class _RecentSection extends StatelessWidget {
  const _RecentSection({
    super.key,
    required this.load,
    required this.onOpenAll,
  });

  final Future<List<rust.SongDto>> Function() load;
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: tr('最近听过'),
          icon: Icons.history,
          trailing: SectionSeeAllButton(label: tr('查看全部'), onTap: onOpenAll),
        ),
        AsyncView<List<rust.SongDto>>(
          load: load,
          emptyText: tr('还没有播放记录'),
          keepAlive: true,
          builder: (context, songs, reload) {
            final preview = songs.take(5).toList();
            return Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < preview.length; i++)
                    SongRow.cardPreview(
                      song: preview[i],
                      // 与同页入口行同一栅格: 卡片边缘 12 + 行内 4 = 16
                      padding: kCardRowPadding,
                      capTrailing: true,
                      // 行尾 "..." = 统一歌曲菜单(最近听过按歌单来源)
                      menuSource: SongActionSource.playlist,
                      // 正在播放那首的高亮由 SongRow 读全局 nowPlayingSongId,
                      // 页面不再自己包一层 NowPlayingHighlight
                      onTap: () => PlaybackBridge.instance.playSongs(songs, i),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

// ---------------- 消息中心入口 ----------------

/// "我的"页的消息入口: 未读数合计 + 分项摘要。
/// 载入失败(未登录/网络)时退化成只有标题, 不报错。
///
/// 未读数会随"消息中心里读完了"变化, 而 [onOpen] 是外部传入的 `VoidCallback`
/// (tab_builder 里就是一次 `Navigator.push`), 拿不到路由的 Future。所以返回后重取
/// 改成看本页所在路由的 [ModalRoute.secondaryAnimation]: 被上层页面盖住(push)后
/// 回到 dismissed(pop 回来)就重取一次 —— 否则读完消息回来还是旧数字, 要杀进程。
class MessageEntryCard extends StatefulWidget {
  const MessageEntryCard({super.key, required this.onOpen, this.load});

  final VoidCallback onOpen;
  final MessageCountsLoader? load;

  @override
  State<MessageEntryCard> createState() => _MessageEntryCardState();
}

class _MessageEntryCardState extends State<MessageEntryCard>
    with AutomaticKeepAliveClientMixin<MessageEntryCard> {
  rust.MessageCountsDto? _counts;

  /// 点开消息中心后置 true: 回到本页时重取一次。
  bool _refreshOnReturn = false;

  /// 本页路由是否被上层页面盖住(push 进来过)。
  bool _covered = false;

  ModalRoute<dynamic>? _route;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      _route?.secondaryAnimation?.removeStatusListener(_onCoverStatus);
      _route = route;
      route?.secondaryAnimation?.addStatusListener(_onCoverStatus);
    }
  }

  @override
  void dispose() {
    _route?.secondaryAnimation?.removeStatusListener(_onCoverStatus);
    super.dispose();
  }

  void _onCoverStatus(AnimationStatus status) {
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.completed) {
      _covered = true;
      return;
    }
    if (status != AnimationStatus.dismissed) return;
    final wasCovered = _covered;
    _covered = false;
    if (!wasCovered || !_refreshOnReturn) return;
    _refreshOnReturn = false;
    unawaited(_load());
  }

  void _open() {
    _refreshOnReturn = true;
    widget.onOpen();
  }

  Future<void> _load() async {
    try {
      final counts = await retryNetwork(widget.load ?? rust.messageCounts);
      if (!mounted) return;
      setState(() => _counts = counts);
    } catch (_) {
      // 静默: 入口仍可点开, 页内各自报错
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final counts = _counts;
    final theme = Theme.of(context);
    // 未读数改成「文字展示」: 不再用红色数字角标压在图标上(用户要求),
    // 分项计数直接写进副标题, @我 也算一项。
    final detail = counts == null
        ? tr('私信 / 通知 / 评论 / @我')
        : [
            if (counts.private > 0) trArgs('私信 {0}', <Object?>[counts.private]),
            if (counts.notices > 0) trArgs('通知 {0}', <Object?>[counts.notices]),
            if (counts.comments > 0)
              trArgs('评论 {0}', <Object?>[counts.comments]),
            if (counts.forwards > 0)
              trArgs('@我 {0}', <Object?>[counts.forwards]),
          ].join(' · ');
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        dense: true,
        leading: Icon(
          Icons.forum_outlined,
          color: (counts?.total ?? 0) > 0
              ? Theme.of(context).colorScheme.primary
              : null,
        ),
        title: Text(tr('消息中心')),
        subtitle: Text(
          detail.isEmpty ? tr('暂无未读') : detail,
          style: theme.textTheme.bodySmall,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: _open,
      ),
    );
  }
}
