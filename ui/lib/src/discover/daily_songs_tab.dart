import 'package:material_ui/material_ui.dart';

import '../async_view.dart';
import '../daily_cache.dart' show DailySongsCache;
import '../daily_refresh.dart' show DailyRefresh;
import '../error_views.dart' show FullError;
import '../layout.dart' show rowExtentFor;
import '../net_retry.dart' show friendlyError;
import '../playback_bridge.dart';
import '../rust/api_all.dart' as rust;
import '../song_actions.dart';
import '../state_views.dart';
import '../song_tile.dart' show SongRow;
import 'discover_types.dart';
import '../i18n/i18n.dart';

/// 「推荐歌曲」页签: 一次全量返回, 点歌只换队列、不退出日推页.
///
/// 整页四态收敛到 [AsyncView](与 VIP/勋章墙/专辑页同一口径):
/// 加载 = 整页 LoadingView, 出错 = 整页 FullError(文案走 friendlyError),
/// 空 = 带图标的 EmptyView; keepAlive 保住"切走页签再回来不重新取数"。
class DailySongsTab extends StatelessWidget {
  const DailySongsTab({super.key, required this.load});

  final SongListLoader load;

  @override
  Widget build(BuildContext context) {
    return AsyncView<List<rust.SongDto>>(
      load: load,
      // 跨天/「不感兴趣」后重新取一次(磁盘缓存按当天文件读, 不需手动清缓存)
      refreshOn: DailyRefresh.tick,
      keepAlive: true,
      emptyText: tr('今天没有推荐歌曲'),
      loadingBuilder: (_) => const LoadingView(),
      emptyBuilder: (_) =>
          EmptyView(icon: Icons.music_note_outlined, title: tr('今天没有推荐歌曲')),
      errorBuilder: (_, error, retry) =>
          FullError(message: friendlyError(error), onRetry: retry),
      // 非分页: 每日推荐歌曲一次全量返回, 接口无分页
      //
      // 下拉刷新必须真的联网(用户 2026-12-03 反馈「刷了还是旧清单」):
      // 先发一个一次性刷新信号让缓存旁路, 再走 [AsyncView] 的 reload。
      // reload 只换 future 不重挂载, 旧列表保留到新结果到达 ⇒ 不闪加载态。
      builder: (context, songs, reload) => RefreshIndicator(
        onRefresh: () {
          DailySongsCache.requestFreshFetch();
          // reload 只换 future, 旧列表保留到新结果到达; 新结果自己到达时更新。
          reload();
          return Future<void>.value();
        },
        child: ListView.builder(
          // 行是定高 SongRow(rowHeightBox = 56 × 系统字号): 给 itemExtent 让
          // sliver 直接算总高, 不必逐行实测/估算滚动范围。
          itemExtent: rowExtentFor(context),
          itemCount: songs.length,
          itemBuilder: (context, i) {
            final s = songs[i];
            return SongRow.pageIndexed(
              song: s,
              indexText: '${i + 1}',
              // 每日推荐 tab: "..."菜单同样允许"不感兴趣"
              menuSource: SongActionSource.dailyRecommend,
              // 点歌只开始播放, 不退出日推页(与歌单详情页一致)。
              // 点播走全局 PlaybackBridge; 队列来源标记为每日推荐
              // (歌曲菜单据此决定"不感兴趣"走哪条接口)
              onTap: s.playable
                  ? () => PlaybackBridge.instance.playSongs(
                      songs,
                      i,
                      source: SongActionSource.dailyRecommend,
                    )
                  : null,
            );
          },
        ),
      ),
    );
  }
}
