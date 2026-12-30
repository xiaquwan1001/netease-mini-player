import 'package:material_ui/material_ui.dart';

import '../adaptive_text.dart';
import '../app_meta.dart';
import '../i18n/i18n.dart';
import '../layout.dart';
import '../release_notes.dart';
import '../section_header.dart';
import '../state_views.dart';
import '../update_dialog.dart' show ReleaseNoteItem;

/// 本机版本及之前的更新记录。日志随应用提供，查看或搜索都不发起更新检查。
class ChangelogPage extends StatefulWidget {
  const ChangelogPage({super.key});

  @override
  State<ChangelogPage> createState() => _ChangelogPageState();
}

class _ChangelogPageState extends State<ChangelogPage> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final history = releaseHistory(kAppVersion);
    return Scaffold(
      appBar: AppBar(title: Text(tr('更新日志'))),
      body: ValueListenableBuilder(
        valueListenable: _search,
        builder: (context, value, _) {
          final query = value.text.trim().toLowerCase();
          final results = query.isEmpty
              ? history
              : history
                    .where(
                      (entry) =>
                          entry.key.contains(query) ||
                          entry.value.any(
                            (note) => note.toLowerCase().contains(query),
                          ),
                    )
                    .toList();
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: kPagePadding,
                  vertical: 8,
                ),
                child: TextField(
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: tr('搜索版本号或关键词'),
                    prefixIcon: const Icon(Icons.search),
                    border: const OutlineInputBorder(),
                    suffixIcon: value.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: tr('清空搜索'),
                            onPressed: _search.clear,
                            icon: const Icon(Icons.clear),
                          ),
                  ),
                ),
              ),
              Expanded(
                child: results.isEmpty
                    ? EmptyView(
                        title: trArgs('「{0}」没有匹配结果', [value.text.trim()]),
                      )
                    : ListView.builder(
                        key: ValueKey(query),
                        padding: kPageInsets.copyWith(
                          bottom: listBottomPadding(context),
                        ),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        itemCount: results.length,
                        itemBuilder: (context, index) =>
                            _ReleaseCard(results[index]),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ReleaseCard extends StatelessWidget {
  const _ReleaseCard(this.release);

  final MapEntry<String, List<String>> release;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = compareVersionKeys(release.key, kAppVersion) == 0;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(kPagePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionTitle(
              release.key,
              trailing: current
                  ? AdaptiveText(
                      tr('当前版本'),
                      mode: AdaptiveTextMode.wrap,
                      maxLines: 2,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    )
                  : null,
            ),
            for (final note in release.value) ReleaseNoteItem(note),
          ],
        ),
      ),
    );
  }
}
