import 'package:flutter/material.dart';

import '../models/search_result.dart';
import '../screens/downloads_screen.dart';
import '../services/download/download_manager.dart';
import '../services/download/download_task.dart';
import '../utils/device_utils.dart';

/// 选择需要离线缓存的集数（底部弹窗）
class DownloadEpisodesSheet extends StatefulWidget {
  final SearchResult detail;
  final String searchTitle;

  const DownloadEpisodesSheet({
    super.key,
    required this.detail,
    this.searchTitle = '',
  });

  static Future<void> show(
    BuildContext context, {
    required SearchResult detail,
    String searchTitle = '',
  }) {
    final screenHeight = MediaQuery.of(context).size.height;
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => SizedBox(
        height: screenHeight * 0.72,
        child: DownloadEpisodesSheet(
          detail: detail,
          searchTitle: searchTitle,
        ),
      ),
    );
  }

  @override
  State<DownloadEpisodesSheet> createState() => _DownloadEpisodesSheetState();
}

class _DownloadEpisodesSheetState extends State<DownloadEpisodesSheet> {
  final Set<int> _selected = {};
  bool _submitting = false;

  bool _isSelectable(DownloadTask? task) {
    if (task == null) return true;
    return task.status == DownloadStatus.paused ||
        task.status == DownloadStatus.failed;
  }

  String _episodeLabel(int index) {
    final titles = widget.detail.episodesTitles;
    if (index < titles.length && titles[index].trim().isNotEmpty) {
      return titles[index].trim();
    }
    return '第${index + 1}集';
  }

  void _selectAllUncached(DownloadManager manager) {
    setState(() {
      _selected.clear();
      for (var i = 0; i < widget.detail.episodes.length; i++) {
        final task = manager.taskFor(widget.detail.source, widget.detail.id, i);
        if (_isSelectable(task)) {
          _selected.add(i);
        }
      }
    });
  }

  void _invertSelection(DownloadManager manager) {
    setState(() {
      for (var i = 0; i < widget.detail.episodes.length; i++) {
        final task = manager.taskFor(widget.detail.source, widget.detail.id, i);
        if (!_isSelectable(task)) continue;
        if (_selected.contains(i)) {
          _selected.remove(i);
        } else {
          _selected.add(i);
        }
      }
    });
  }

  Future<void> _submit() async {
    if (_selected.isEmpty || _submitting) return;
    setState(() => _submitting = true);
    final sorted = _selected.toList()..sort();
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final added = await DownloadManager.instance.enqueue(
      detail: widget.detail,
      episodeIndexes: sorted,
      searchTitle: widget.searchTitle,
    );
    if (!mounted) return;
    navigator.pop();
    if (added > 0) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('已添加 $added 集到缓存队列'),
          action: SnackBarAction(
            label: '查看',
            onPressed: () {
              navigator.push(
                MaterialPageRoute(builder: (_) => const DownloadsScreen()),
              );
            },
          ),
        ),
      );
    } else {
      messenger.showSnackBar(
        const SnackBar(content: Text('所选集数已在缓存中')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDarkMode = theme.brightness == Brightness.dark;
    final isTablet = DeviceUtils.isTablet(context);
    final crossAxisCount = isTablet ? 5 : 3;

    return Container(
      decoration: BoxDecoration(
        color: isDarkMode ? const Color(0xFF1c1c1e) : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      ),
      child: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: DownloadManager.instance,
          builder: (context, _) {
            final manager = DownloadManager.instance;
            // 移除状态已变为不可选的项
            _selected.removeWhere((i) =>
                !_isSelectable(manager.taskFor(widget.detail.source, widget.detail.id, i)));

            return Column(
              children: [
                // 标题栏
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '选择缓存集数',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: isDarkMode
                                ? Colors.white
                                : const Color(0xFF2c3e50),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          final nav = Navigator.of(context);
                          nav.pop();
                          nav.push(
                            MaterialPageRoute(
                              builder: (_) => const DownloadsScreen(),
                            ),
                          );
                        },
                        child: const Text('离线缓存'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                // 快捷操作栏
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: () => _selectAllUncached(manager),
                        child: const Text('全选未缓存'),
                      ),
                      TextButton(
                        onPressed: () => _invertSelection(manager),
                        child: const Text('反选'),
                      ),
                      TextButton(
                        onPressed: _selected.isEmpty
                            ? null
                            : () => setState(() => _selected.clear()),
                        child: const Text('清空'),
                      ),
                      const Spacer(),
                      Text(
                        '已选 ${_selected.length} 集',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // 集数网格
                Expanded(
                  child: GridView.builder(
                    padding: const EdgeInsets.all(16),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                      childAspectRatio: 2.2,
                    ),
                    itemCount: widget.detail.episodes.length,
                    itemBuilder: (context, index) {
                      final task = manager.taskFor(
                        widget.detail.source,
                        widget.detail.id,
                        index,
                      );
                      final selectable = _isSelectable(task);
                      final selected = _selected.contains(index);
                      return _EpisodeSelectTile(
                        label: _episodeLabel(index),
                        task: task,
                        selected: selected,
                        isDarkMode: isDarkMode,
                        onTap: selectable
                            ? () {
                                setState(() {
                                  if (selected) {
                                    _selected.remove(index);
                                  } else {
                                    _selected.add(index);
                                  }
                                });
                              }
                            : null,
                      );
                    },
                  ),
                ),
                // 确认按钮
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed:
                          (_selected.isEmpty || _submitting) ? null : _submit,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF2ecc71),
                        foregroundColor: Colors.white,
                        disabledBackgroundColor:
                            isDarkMode ? Colors.grey[800] : Colors.grey[300],
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 0,
                      ),
                      child: Text(
                        _submitting
                            ? '正在加入队列...'
                            : '开始缓存 (${_selected.length} 集)',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _EpisodeSelectTile extends StatelessWidget {
  final String label;
  final DownloadTask? task;
  final bool selected;
  final bool isDarkMode;
  final VoidCallback? onTap;

  const _EpisodeSelectTile({
    required this.label,
    required this.task,
    required this.selected,
    required this.isDarkMode,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final status = task?.status;
    Color bgColor;
    Color textColor;
    Border? border;
    String? badge;
    Color? badgeColor;
    IconData? badgeIcon;

    if (status == DownloadStatus.completed) {
      bgColor = const Color(0xFF2ecc71).withValues(alpha: 0.14);
      textColor = isDarkMode ? Colors.grey[300]! : Colors.grey[700]!;
      border = Border.all(
        color: const Color(0xFF2ecc71).withValues(alpha: 0.5),
        width: 1,
      );
      badge = '已缓存';
      badgeColor = const Color(0xFF2ecc71);
      badgeIcon = Icons.check_circle;
    } else if (status == DownloadStatus.downloading ||
        status == DownloadStatus.waiting) {
      bgColor = const Color(0xFF3b82f6).withValues(alpha: 0.14);
      textColor = isDarkMode ? Colors.grey[200]! : Colors.grey[800]!;
      border = Border.all(
        color: const Color(0xFF3b82f6).withValues(alpha: 0.5),
        width: 1,
      );
      badge = status == DownloadStatus.waiting
          ? '排队'
          : '${((task?.progress ?? 0) * 100).round()}%';
      badgeColor = const Color(0xFF3b82f6);
    } else if (selected) {
      bgColor = const Color(0xFF2ecc71).withValues(alpha: 0.22);
      textColor = isDarkMode ? Colors.white : const Color(0xFF1b5e20);
      border = Border.all(color: const Color(0xFF2ecc71), width: 1.8);
    } else {
      bgColor = isDarkMode ? Colors.grey[800]! : Colors.grey[200]!;
      textColor = isDarkMode ? Colors.white : const Color(0xFF2c3e50);
      if (status == DownloadStatus.paused) {
        badge = '暂停';
        badgeColor = Colors.orange;
      } else if (status == DownloadStatus.failed) {
        badge = '失败';
        badgeColor = Colors.redAccent;
      }
    }

    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(8),
          border: border,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Stack(
          children: [
            Center(
              child: Padding(
                padding: EdgeInsets.only(top: badge != null ? 8 : 0),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: textColor,
                  ),
                ),
              ),
            ),
            if (badge != null)
              Positioned(
                top: 0,
                right: 0,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (badgeIcon != null) ...[
                      Icon(badgeIcon, size: 11, color: badgeColor),
                      const SizedBox(width: 2),
                    ],
                    Text(
                      badge,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                        color: badgeColor,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
