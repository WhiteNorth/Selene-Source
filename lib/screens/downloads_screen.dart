import 'package:flutter/material.dart';

import '../services/download/download_manager.dart';
import '../services/download/download_task.dart';
import 'offline_player_screen.dart';

/// 离线缓存管理页面（在线、断网状态下均可使用）
class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  int? _availableBytes;
  bool _selecting = false;
  final Set<String> _selectedGroupKeys = {};

  @override
  void initState() {
    super.initState();
    _initAndLoadStorage();
  }

  Future<void> _initAndLoadStorage() async {
    await DownloadManager.instance.init();
    await _refreshStorage();
  }

  Future<void> _refreshStorage() async {
    final free = await DownloadManager.instance.getAvailableStorageBytes();
    if (mounted) {
      setState(() => _availableBytes = free);
    }
  }

  void _toggleSelecting() {
    setState(() {
      _selecting = !_selecting;
      _selectedGroupKeys.clear();
    });
  }

  Future<void> _deleteSelectedGroups() async {
    if (_selectedGroupKeys.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除缓存'),
        content: Text('确定删除选中的 ${_selectedGroupKeys.length} 部视频及其所有已缓存剧集吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final keys = List<String>.from(_selectedGroupKeys);
    setState(() {
      _selecting = false;
      _selectedGroupKeys.clear();
    });
    for (final key in keys) {
      await DownloadManager.instance.deleteGroup(key);
    }
    await _refreshStorage();
  }

  void _showSettingsSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final isDarkMode = theme.brightness == Brightness.dark;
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
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '缓存设置',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '同时缓存集数',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [1, 2, 3].map((v) {
                          return ChoiceChip(
                            label: Text('$v 集'),
                            selected: manager.maxConcurrentTasks == v,
                            onSelected: (_) => manager.setMaxConcurrentTasks(v),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '分片并发数',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [2, 4, 6, 8].map((v) {
                          return ChoiceChip(
                            label: Text('$v'),
                            selected: manager.segmentConcurrency == v,
                            onSelected: (_) =>
                                manager.setSegmentConcurrency(v),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('仅 Wi-Fi 缓存'),
                        subtitle: const Text('使用移动数据时自动暂停'),
                        value: manager.wifiOnly,
                        onChanged: (v) => manager.setWifiOnly(v),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDarkMode = theme.brightness == Brightness.dark;

    return ListenableBuilder(
      listenable: DownloadManager.instance,
      builder: (context, _) {
        final manager = DownloadManager.instance;
        final completedGroups =
            manager.groups.where((g) => g.completedCount > 0).toList();
        final activeTasks = manager.tasks.where((t) => !t.isCompleted).toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

        final freeText = _availableBytes != null
            ? ' · 手机剩余 ${formatBytes(_availableBytes!)}'
            : '';

        return DefaultTabController(
          length: 2,
          child: Scaffold(
            backgroundColor:
                isDarkMode ? const Color(0xFF000000) : const Color(0xFFf4f7f9),
            appBar: AppBar(
              title: Text(_selecting ? '已选 ${_selectedGroupKeys.length} 部' : '离线缓存'),
              backgroundColor:
                  isDarkMode ? const Color(0xFF1c1c1e) : Colors.white,
              foregroundColor:
                  isDarkMode ? Colors.white : const Color(0xFF2c3e50),
              elevation: 0,
              actions: [
                if (completedGroups.isNotEmpty)
                  TextButton(
                    onPressed: _toggleSelecting,
                    child: Text(_selecting ? '取消' : '管理'),
                  ),
                IconButton(
                  icon: const Icon(Icons.settings_outlined),
                  tooltip: '缓存设置',
                  onPressed: _showSettingsSheet,
                ),
              ],
              bottom: TabBar(
                labelColor: const Color(0xFF2ecc71),
                unselectedLabelColor:
                    isDarkMode ? Colors.grey[400] : Colors.grey[600],
                indicatorColor: const Color(0xFF2ecc71),
                tabs: [
                  Tab(text: '已缓存 (${completedGroups.length})'),
                  Tab(text: '下载中 (${activeTasks.length})'),
                ],
              ),
            ),
            body: Column(
              children: [
                // 存储空间摘要栏
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  color: isDarkMode
                      ? const Color(0xFF141416)
                      : const Color(0xFFeaeff3),
                  child: Text(
                    '已缓存 ${formatBytes(manager.totalBytes)}$freeText',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: isDarkMode ? Colors.grey[400] : Colors.grey[700],
                    ),
                  ),
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      _buildCompletedTab(
                        context,
                        manager,
                        completedGroups,
                        isDarkMode,
                      ),
                      _buildActiveTab(
                        context,
                        manager,
                        activeTasks,
                        isDarkMode,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            bottomNavigationBar: _selecting
                ? SafeArea(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      color:
                          isDarkMode ? const Color(0xFF1c1c1e) : Colors.white,
                      child: ElevatedButton.icon(
                        onPressed: _selectedGroupKeys.isEmpty
                            ? null
                            : _deleteSelectedGroups,
                        icon: const Icon(Icons.delete_outline),
                        label: Text('删除所选 (${_selectedGroupKeys.length})'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.redAccent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                  )
                : null,
          ),
        );
      },
    );
  }

  Widget _buildCompletedTab(
    BuildContext context,
    DownloadManager manager,
    List<DownloadVideoGroup> groups,
    bool isDarkMode,
  ) {
    if (groups.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.download_for_offline_outlined,
              size: 56,
              color: isDarkMode ? Colors.grey[700] : Colors.grey[400],
            ),
            const SizedBox(height: 12),
            Text(
              '暂无已缓存的视频',
              style: TextStyle(
                color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
              ),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: groups.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final group = groups[index];
        final completed = group.completedTasks;
        final coverFile = manager.coverFileFor(group.key);
        final hasCover = coverFile != null && coverFile.existsSync();
        final selected = _selectedGroupKeys.contains(group.key);
        final completedBytes =
            completed.fold(0, (sum, t) => sum + t.downloadedBytes);

        return Material(
          color: isDarkMode ? const Color(0xFF1c1c1e) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              if (_selecting) {
                setState(() {
                  if (selected) {
                    _selectedGroupKeys.remove(group.key);
                  } else {
                    _selectedGroupKeys.add(group.key);
                  }
                });
                return;
              }
              if (completed.length == 1) {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => OfflinePlayerScreen(
                      episodes: completed,
                      initialIndex: 0,
                    ),
                  ),
                );
              } else {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        _DownloadGroupDetailScreen(videoKey: group.key),
                  ),
                );
              }
            },
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  if (_selecting)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Checkbox(
                        value: selected,
                        activeColor: const Color(0xFF2ecc71),
                        onChanged: (_) {
                          setState(() {
                            if (selected) {
                              _selectedGroupKeys.remove(group.key);
                            } else {
                              _selectedGroupKeys.add(group.key);
                            }
                          });
                        },
                      ),
                    ),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 64,
                      height: 88,
                      child: hasCover
                          ? Image(
                              image: FileImage(coverFile),
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  _CoverPlaceholder(isDarkMode: isDarkMode),
                            )
                          : _CoverPlaceholder(isDarkMode: isDarkMode),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          group.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                            color: isDarkMode
                                ? Colors.white
                                : const Color(0xFF2c3e50),
                          ),
                        ),
                        const SizedBox(height: 6),
                        if (group.sourceName.isNotEmpty)
                          Text(
                            group.sourceName,
                            style: TextStyle(
                              fontSize: 12,
                              color: isDarkMode
                                  ? Colors.grey[400]
                                  : Colors.grey[600],
                            ),
                          ),
                        const SizedBox(height: 4),
                        Text(
                          '已缓存 ${completed.length} 集 · ${formatBytes(completedBytes)}',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: isDarkMode
                                ? Colors.grey[400]
                                : Colors.grey[600],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_selecting)
                    Icon(
                      Icons.chevron_right,
                      color: isDarkMode ? Colors.grey[600] : Colors.grey[400],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildActiveTab(
    BuildContext context,
    DownloadManager manager,
    List<DownloadTask> tasks,
    bool isDarkMode,
  ) {
    if (tasks.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.downloading_outlined,
              size: 56,
              color: isDarkMode ? Colors.grey[700] : Colors.grey[400],
            ),
            const SizedBox(height: 12),
            Text(
              '没有正在进行的缓存任务',
              style: TextStyle(
                color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(
            children: [
              OutlinedButton.icon(
                onPressed: manager.activeCount > 0 ? manager.pauseAll : null,
                icon: const Icon(Icons.pause, size: 18),
                label: const Text('全部暂停'),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: tasks.any((t) =>
                        t.status == DownloadStatus.paused ||
                        t.status == DownloadStatus.failed)
                    ? manager.resumeAll
                    : null,
                icon: const Icon(Icons.play_arrow, size: 18),
                label: const Text('全部继续'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(12),
            itemCount: tasks.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final task = tasks[index];
              final pct = (task.progress * 100).toStringAsFixed(0);
              String statusLine;
              Color statusColor =
                  isDarkMode ? Colors.grey[400]! : Colors.grey[600]!;

              switch (task.status) {
                case DownloadStatus.downloading:
                  final segText = task.totalSegments > 0
                      ? ' · ${task.completedSegments}/${task.totalSegments}片'
                      : '';
                  statusLine = '$pct% · ${formatBytes(task.speed)}/s$segText';
                  statusColor = const Color(0xFF3b82f6);
                  break;
                case DownloadStatus.waiting:
                  statusLine = '等待中';
                  break;
                case DownloadStatus.paused:
                  statusLine = task.error != null
                      ? '已暂停 · ${task.error}'
                      : '已暂停 $pct%';
                  statusColor = Colors.orange;
                  break;
                case DownloadStatus.failed:
                  statusLine = task.error ?? '缓存失败';
                  statusColor = Colors.redAccent;
                  break;
                case DownloadStatus.completed:
                  statusLine = '已完成';
                  statusColor = const Color(0xFF2ecc71);
                  break;
              }

              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDarkMode ? const Color(0xFF1c1c1e) : Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${task.title} · ${task.episodeTitle}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: isDarkMode
                                      ? Colors.white
                                      : const Color(0xFF2c3e50),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                statusLine,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: statusColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: task.isActive ? '暂停' : '继续',
                          icon: Icon(
                            task.isActive
                                ? Icons.pause_circle_outline
                                : (task.status == DownloadStatus.failed
                                    ? Icons.refresh
                                    : Icons.play_circle_outline),
                            color: task.isActive
                                ? const Color(0xFF3b82f6)
                                : const Color(0xFF2ecc71),
                          ),
                          onPressed: () {
                            if (task.isActive) {
                              manager.pause(task.taskId);
                            } else {
                              manager.resume(task.taskId);
                            }
                          },
                        ),
                        IconButton(
                          tooltip: '删除',
                          icon: Icon(
                            Icons.delete_outline,
                            color: isDarkMode
                                ? Colors.grey[400]
                                : Colors.grey[600],
                          ),
                          onPressed: () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('删除任务'),
                                content: Text(
                                    '确定删除「${task.title} ${task.episodeTitle}」的缓存吗？'),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('取消'),
                                  ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    style: TextButton.styleFrom(
                                      foregroundColor: Colors.redAccent,
                                    ),
                                    child: const Text('删除'),
                                  ),
                                ],
                              ),
                            );
                            if (ok == true) {
                              await manager.delete(task.taskId);
                              await _refreshStorage();
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        minHeight: 5,
                        value: task.status == DownloadStatus.downloading &&
                                task.totalSegments == 0
                            ? null
                            : task.progress,
                        backgroundColor:
                            isDarkMode ? Colors.grey[800] : Colors.grey[200],
                        valueColor: AlwaysStoppedAnimation<Color>(
                          task.status == DownloadStatus.failed
                              ? Colors.redAccent
                              : (task.status == DownloadStatus.paused
                                  ? Colors.orange
                                  : const Color(0xFF2ecc71)),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _DownloadGroupDetailScreen extends StatefulWidget {
  final String videoKey;

  const _DownloadGroupDetailScreen({required this.videoKey});

  @override
  State<_DownloadGroupDetailScreen> createState() =>
      _DownloadGroupDetailScreenState();
}

class _DownloadGroupDetailScreenState
    extends State<_DownloadGroupDetailScreen> {
  bool _selecting = false;
  final Set<String> _selectedIds = {};

  String _formatDuration(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除缓存'),
        content: Text('确定删除选中的 ${_selectedIds.length} 集缓存吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final ids = List<String>.from(_selectedIds);
    setState(() {
      _selecting = false;
      _selectedIds.clear();
    });
    await DownloadManager.instance.deleteTasks(ids);
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    return ListenableBuilder(
      listenable: DownloadManager.instance,
      builder: (context, _) {
        final manager = DownloadManager.instance;
        final group = manager.groupFor(widget.videoKey);
        final completed = group?.completedTasks ?? [];

        return Scaffold(
          backgroundColor:
              isDarkMode ? const Color(0xFF000000) : const Color(0xFFf4f7f9),
          appBar: AppBar(
            title: Text(group?.title ?? '已缓存剧集'),
            backgroundColor:
                isDarkMode ? const Color(0xFF1c1c1e) : Colors.white,
            foregroundColor:
                isDarkMode ? Colors.white : const Color(0xFF2c3e50),
            elevation: 0,
            actions: [
              if (completed.isNotEmpty)
                TextButton(
                  onPressed: () {
                    setState(() {
                      _selecting = !_selecting;
                      _selectedIds.clear();
                    });
                  },
                  child: Text(_selecting ? '取消' : '管理'),
                ),
            ],
          ),
          body: completed.isEmpty
              ? Center(
                  child: Text(
                    '暂无已缓存剧集',
                    style: TextStyle(
                      color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: completed.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final task = completed[index];
                    final selected = _selectedIds.contains(task.taskId);
                    final progressText = task.lastPosition > 5
                        ? ' · 上次看到 ${_formatDuration(task.lastPosition)}'
                        : '';
                    return Material(
                      color:
                          isDarkMode ? const Color(0xFF1c1c1e) : Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          if (_selecting) {
                            setState(() {
                              if (selected) {
                                _selectedIds.remove(task.taskId);
                              } else {
                                _selectedIds.add(task.taskId);
                              }
                            });
                            return;
                          }
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => OfflinePlayerScreen(
                                episodes: completed,
                                initialIndex: index,
                              ),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 12),
                          child: Row(
                            children: [
                              if (_selecting)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: Checkbox(
                                    value: selected,
                                    activeColor: const Color(0xFF2ecc71),
                                    onChanged: (_) {
                                      setState(() {
                                        if (selected) {
                                          _selectedIds.remove(task.taskId);
                                        } else {
                                          _selectedIds.add(task.taskId);
                                        }
                                      });
                                    },
                                  ),
                                ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      task.episodeTitle,
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w500,
                                        color: isDarkMode
                                            ? Colors.white
                                            : const Color(0xFF2c3e50),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${formatBytes(task.downloadedBytes)}$progressText',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: isDarkMode
                                            ? Colors.grey[400]
                                            : Colors.grey[600],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (!_selecting) ...[
                                IconButton(
                                  tooltip: '删除',
                                  icon: Icon(
                                    Icons.delete_outline,
                                    color: isDarkMode
                                        ? Colors.grey[400]
                                        : Colors.grey[600],
                                  ),
                                  onPressed: () async {
                                    final ok = await showDialog<bool>(
                                      context: context,
                                      builder: (ctx) => AlertDialog(
                                        title: const Text('删除缓存'),
                                        content: Text(
                                            '确定删除「${task.episodeTitle}」的缓存吗？'),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(ctx, false),
                                            child: const Text('取消'),
                                          ),
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(ctx, true),
                                            style: TextButton.styleFrom(
                                              foregroundColor: Colors.redAccent,
                                            ),
                                            child: const Text('删除'),
                                          ),
                                        ],
                                      ),
                                    );
                                    if (ok == true) {
                                      await manager.delete(task.taskId);
                                    }
                                  },
                                ),
                                const Icon(
                                  Icons.play_circle_fill,
                                  color: Color(0xFF2ecc71),
                                  size: 28,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
          bottomNavigationBar: _selecting
              ? SafeArea(
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    color: isDarkMode ? const Color(0xFF1c1c1e) : Colors.white,
                    child: ElevatedButton.icon(
                      onPressed:
                          _selectedIds.isEmpty ? null : _deleteSelected,
                      icon: const Icon(Icons.delete_outline),
                      label: Text('删除所选 (${_selectedIds.length})'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                )
              : null,
        );
      },
    );
  }
}

class _CoverPlaceholder extends StatelessWidget {
  final bool isDarkMode;

  const _CoverPlaceholder({required this.isDarkMode});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: isDarkMode ? const Color(0xFF2c2c2e) : const Color(0xFFdfe6ec),
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          color: isDarkMode ? Colors.grey[500] : Colors.grey[600],
          size: 28,
        ),
      ),
    );
  }
}
