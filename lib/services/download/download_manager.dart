import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' show Options, ResponseType;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/search_result.dart';
import '../user_data_service.dart';
import 'download_foreground_service.dart';
import 'download_task.dart';
import 'hls_downloader.dart';
import 'hls_parser.dart';
import 'local_hls_server.dart';

/// 同一部视频的缓存分组
class DownloadVideoGroup {
  final String key;
  final List<DownloadTask> tasks;

  DownloadVideoGroup(this.key, this.tasks);

  DownloadTask get first => tasks.first;
  String get title => first.title;
  String get sourceName => first.sourceName;
  String get source => first.source;
  String get videoId => first.videoId;
  int get completedCount => tasks.where((t) => t.isCompleted).length;
  int get totalBytes => tasks.fold(0, (s, t) => s + t.downloadedBytes);
  bool get hasActive => tasks.any((t) => t.isActive);
  int get latestCreatedAt =>
      tasks.fold(0, (m, t) => t.createdAt > m ? t.createdAt : m);
  List<DownloadTask> get completedTasks =>
      tasks.where((t) => t.isCompleted).toList();
}

/// 离线缓存管理器（单例）
class DownloadManager extends ChangeNotifier {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();

  static const _prefMaxTasks = 'download_max_concurrent_tasks';
  static const _prefSegmentConcurrency = 'download_segment_concurrency';
  static const _prefWifiOnly = 'download_wifi_only';

  Directory? _root;
  final List<DownloadTask> _tasks = [];
  final Map<String, HlsDownloader> _running = {};
  final Map<String, Completer<void>> _runningDone = {};
  final Map<String, int> _bytesSinceTick = {};

  Future<void>? _initFuture;
  bool _initialized = false;

  int _maxConcurrentTasks = 1;
  int _segmentConcurrency = 4;
  bool _wifiOnly = false;

  Timer? _persistTimer;
  Timer? _tickTimer;
  bool _notifyScheduled = false;

  bool get initialized => _initialized;
  int get maxConcurrentTasks => _maxConcurrentTasks;
  int get segmentConcurrency => _segmentConcurrency;
  bool get wifiOnly => _wifiOnly;
  List<DownloadTask> get tasks => List.unmodifiable(_tasks);
  Directory? get rootDir => _root;

  int get activeCount => _tasks.where((t) => t.isActive).length;
  int get totalBytes => _tasks.fold(0, (s, t) => s + t.downloadedBytes);

  // ---------------------------------------------------------------------------
  // 初始化
  // ---------------------------------------------------------------------------

  Future<void> init() {
    return _initFuture ??= _doInit();
  }

  Future<void> _doInit() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _maxConcurrentTasks = prefs.getInt(_prefMaxTasks) ?? 1;
      _segmentConcurrency = prefs.getInt(_prefSegmentConcurrency) ?? 4;
      _wifiOnly = prefs.getBool(_prefWifiOnly) ?? false;

      Directory? base;
      if (Platform.isAndroid) {
        base = await getExternalStorageDirectory();
      }
      base ??= await getApplicationSupportDirectory();
      final root = Directory('${base.path}/downloads');
      await root.create(recursive: true);
      _root = root;

      final indexFile = File('${root.path}/tasks.json');
      if (await indexFile.exists()) {
        final raw = jsonDecode(await indexFile.readAsString());
        if (raw is List) {
          for (final item in raw) {
            try {
              final task = DownloadTask.fromJson(Map<String, dynamic>.from(item));
              // 上次未完成的任务恢复为暂停，等待用户手动继续
              if (task.isActive) task.status = DownloadStatus.paused;
              _tasks.add(task);
            } catch (_) {}
          }
        }
      }
    } catch (e) {
      debugPrint('DownloadManager init failed: $e');
    }
    _initialized = true;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // 查询
  // ---------------------------------------------------------------------------

  static String buildTaskId(String source, String videoId, int episodeIndex) {
    final digest = md5.convert(utf8.encode('$source|$videoId|$episodeIndex'));
    return digest.toString().substring(0, 20);
  }

  Directory taskDir(String taskId) => Directory('${_root!.path}/$taskId');

  File? coverFileFor(String videoKey) {
    final root = _root;
    if (root == null) return null;
    final name = md5.convert(utf8.encode(videoKey)).toString().substring(0, 16);
    return File('${root.path}/covers/$name.jpg');
  }

  /// 检查本地 index.m3u8 是否仍存在
  bool isLocalFileValid(DownloadTask task) {
    if (_root == null) return false;
    return File('${taskDir(task.taskId).path}/${HlsDownloader.indexFileName}')
        .existsSync();
  }

  DownloadTask? taskFor(String source, String videoId, int episodeIndex) {
    final id = buildTaskId(source, videoId, episodeIndex);
    for (final t in _tasks) {
      if (t.taskId == id) return t;
    }
    return null;
  }

  /// 查找已完成的缓存；传入 [url] 时要求地址一致，避免源更新后错配
  DownloadTask? completedTaskFor(String source, String videoId, int episodeIndex,
      {String? url}) {
    final t = taskFor(source, videoId, episodeIndex);
    if (t == null || !t.isCompleted || !isLocalFileValid(t)) return null;
    if (url != null && url.isNotEmpty && t.url != url) return null;
    return t;
  }

  List<DownloadVideoGroup> get groups {
    final map = <String, List<DownloadTask>>{};
    for (final t in _tasks) {
      map.putIfAbsent(t.videoKey, () => []).add(t);
    }
    final result = map.entries.map((e) {
      final list = e.value..sort((a, b) => a.episodeIndex.compareTo(b.episodeIndex));
      return DownloadVideoGroup(e.key, list);
    }).toList()
      ..sort((a, b) => b.latestCreatedAt.compareTo(a.latestCreatedAt));
    return result;
  }

  DownloadVideoGroup? groupFor(String videoKey) {
    for (final g in groups) {
      if (g.key == videoKey) return g;
    }
    return null;
  }

  /// 获取可用存储空间（字节）
  Future<int?> getAvailableStorageBytes() async {
    await init();
    final root = _root;
    if (root == null) return null;
    return DownloadForegroundService.getAvailableStorageBytes(root.path);
  }

  /// 获取本地播放地址
  Future<String> playUrl(DownloadTask task) async {
    await init();
    return LocalHlsServer.instance
        .playUrl(_root!, task.taskId, HlsDownloader.indexFileName);
  }

  // ---------------------------------------------------------------------------
  // 任务操作
  // ---------------------------------------------------------------------------

  /// 将指定集数加入下载队列，返回新增（或重新开始）的任务数
  Future<int> enqueue({
    required SearchResult detail,
    required List<int> episodeIndexes,
    String searchTitle = '',
  }) async {
    await init();
    if (_root == null) return 0;
    var added = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final index in episodeIndexes) {
      if (index < 0 || index >= detail.episodes.length) continue;
      final existing = taskFor(detail.source, detail.id, index);
      if (existing != null) {
        if (existing.status == DownloadStatus.paused ||
            existing.status == DownloadStatus.failed) {
          existing.status = DownloadStatus.waiting;
          existing.error = null;
          added++;
        }
        continue;
      }
      final episodeTitle = index < detail.episodesTitles.length &&
              detail.episodesTitles[index].trim().isNotEmpty
          ? detail.episodesTitles[index]
          : '第${index + 1}集';
      _tasks.add(DownloadTask(
        taskId: buildTaskId(detail.source, detail.id, index),
        source: detail.source,
        videoId: detail.id,
        episodeIndex: index,
        totalEpisodes: detail.episodes.length,
        title: detail.title,
        episodeTitle: episodeTitle,
        sourceName: detail.sourceName,
        year: detail.year,
        cover: detail.poster,
        searchTitle: searchTitle,
        url: detail.episodes[index],
        createdAt: now + index, // 保证同批次顺序稳定
      ));
      added++;
    }
    if (added > 0) {
      unawaited(_downloadCover(
          '${detail.source}+${detail.id}', detail.poster));
      await DownloadForegroundService.requestPermissionIfNeeded();
      unawaited(_persist());
      notifyListeners();
      _schedule();
    }
    return added;
  }

  void pause(String taskId) {
    final task = _find(taskId);
    if (task == null || !task.isActive) return;
    task.status = DownloadStatus.paused;
    task.speed = 0;
    _running[taskId]?.cancel();
    unawaited(_persist());
    notifyListeners();
    _schedule();
  }

  void resume(String taskId) {
    final task = _find(taskId);
    if (task == null) return;
    if (task.status == DownloadStatus.paused ||
        task.status == DownloadStatus.failed) {
      task.status = DownloadStatus.waiting;
      task.error = null;
      unawaited(DownloadForegroundService.requestPermissionIfNeeded());
      unawaited(_persist());
      notifyListeners();
      _schedule();
    }
  }

  void pauseAll() {
    for (final t in _tasks) {
      if (t.isActive) {
        t.status = DownloadStatus.paused;
        t.speed = 0;
        _running[t.taskId]?.cancel();
      }
    }
    unawaited(_persist());
    notifyListeners();
    _schedule();
  }

  void resumeAll() {
    var resumed = false;
    for (final t in _tasks) {
      if (t.status == DownloadStatus.paused ||
          t.status == DownloadStatus.failed) {
        t.status = DownloadStatus.waiting;
        t.error = null;
        resumed = true;
      }
    }
    if (resumed) {
      unawaited(DownloadForegroundService.requestPermissionIfNeeded());
    }
    unawaited(_persist());
    notifyListeners();
    _schedule();
  }

  Future<void> delete(String taskId) async {
    final task = _find(taskId);
    if (task == null) return;
    _tasks.remove(task);
    _running[taskId]?.cancel();
    notifyListeners();
    final done = _runningDone[taskId];
    if (done != null) {
      await done.future.timeout(const Duration(seconds: 10), onTimeout: () {});
    }
    try {
      final dir = taskDir(taskId);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      debugPrint('删除缓存目录失败: $e');
    }
    // 该视频已无任何任务时删除封面
    if (!_tasks.any((t) => t.videoKey == task.videoKey)) {
      try {
        final cover = coverFileFor(task.videoKey);
        if (cover != null && await cover.exists()) await cover.delete();
      } catch (_) {}
    }
    unawaited(_persist());
    _schedule();
  }

  Future<void> deleteTasks(List<String> taskIds) async {
    for (final id in List<String>.from(taskIds)) {
      await delete(id);
    }
  }

  Future<void> deleteGroup(String videoKey) async {
    final ids = _tasks
        .where((t) => t.videoKey == videoKey)
        .map((t) => t.taskId)
        .toList();
    await deleteTasks(ids);
  }

  /// 保存本地播放进度
  void savePosition(String taskId, int seconds) {
    final task = _find(taskId);
    if (task == null) return;
    task.lastPosition = seconds;
    _persistSoon();
  }

  Future<void> setMaxConcurrentTasks(int value) async {
    _maxConcurrentTasks = value.clamp(1, 3);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefMaxTasks, _maxConcurrentTasks);
    notifyListeners();
    _schedule();
  }

  Future<void> setSegmentConcurrency(int value) async {
    _segmentConcurrency = value.clamp(1, 16);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefSegmentConcurrency, _segmentConcurrency);
    notifyListeners();
  }

  Future<void> setWifiOnly(bool value) async {
    _wifiOnly = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefWifiOnly, _wifiOnly);
    notifyListeners();
    if (value && activeCount > 0 && Platform.isAndroid) {
      final onWifi = await DownloadForegroundService.isOnWifi();
      if (!onWifi) {
        _pauseActiveForWifiOnly();
      }
    }
  }

  void _pauseActiveForWifiOnly() {
    for (final t in _tasks) {
      if (t.isActive) {
        t.status = DownloadStatus.paused;
        t.speed = 0;
        t.error = '仅 Wi-Fi 缓存，当前非 Wi-Fi 网络';
        _running[t.taskId]?.cancel();
      }
    }
    unawaited(_persist());
    notifyListeners();
    _updateTicker();
  }

  // ---------------------------------------------------------------------------
  // 调度与执行
  // ---------------------------------------------------------------------------

  DownloadTask? _find(String taskId) {
    for (final t in _tasks) {
      if (t.taskId == taskId) return t;
    }
    return null;
  }

  void _schedule() {
    if (_root == null) return;
    final waiting = _tasks
        .where((t) =>
            t.status == DownloadStatus.waiting && !_running.containsKey(t.taskId))
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    var slots = _maxConcurrentTasks - _running.length;
    for (final task in waiting) {
      if (slots <= 0) break;
      slots--;
      unawaited(_runTask(task));
    }
    _updateTicker();
  }

  Future<void> _runTask(DownloadTask task) async {
    final taskId = task.taskId;
    if (_wifiOnly && Platform.isAndroid) {
      final onWifi = await DownloadForegroundService.isOnWifi();
      if (!onWifi) {
        if (!_tasks.contains(task) || !task.isActive) return;
        _pauseActiveForWifiOnly();
        return;
      }
    }
    if (!_tasks.contains(task) || task.status != DownloadStatus.waiting) {
      return;
    }

    task.status = DownloadStatus.downloading;
    task.error = null;
    task.speed = 0;
    notifyListeners();

    var url = task.url;
    try {
      final proxy = await UserDataService.getM3u8ProxyUrl();
      if (proxy.isNotEmpty) url = '$proxy${Uri.encodeComponent(task.url)}';
    } catch (_) {}

    final downloader = HlsDownloader(
      url: url,
      dir: taskDir(taskId),
      concurrency: _segmentConcurrency,
    );
    _running[taskId] = downloader;
    final done = Completer<void>();
    _runningDone[taskId] = done;
    _bytesSinceTick[taskId] = 0;
    _updateTicker();

    try {
      await downloader.run(
        onPlaylist: (total, completed, existingBytes, duration) {
          task.totalSegments = total;
          task.completedSegments = completed;
          task.downloadedBytes = existingBytes;
          task.durationSeconds = duration;
          _notifyThrottled();
        },
        onSegment: (bytes) {
          task.completedSegments++;
          task.downloadedBytes += bytes;
          _bytesSinceTick[taskId] = (_bytesSinceTick[taskId] ?? 0) + bytes;
          _notifyThrottled();
        },
      );
      if (_tasks.contains(task) && !downloader.isCancelled) {
        task.status = DownloadStatus.completed;
        task.completedSegments = task.totalSegments;
        task.completedAt = DateTime.now().millisecondsSinceEpoch;
      }
    } on DownloadCancelledException {
      // 暂停 / 删除，状态已由调用方设置
    } catch (e) {
      if (!downloader.isCancelled && _tasks.contains(task)) {
        task.status = DownloadStatus.failed;
        task.error = _friendlyError(e);
        debugPrint('缓存失败 ${task.title} ${task.episodeTitle}: $e');
      }
    } finally {
      task.speed = 0;
      _running.remove(taskId);
      _runningDone.remove(taskId);
      _bytesSinceTick.remove(taskId);
      done.complete();
      unawaited(_persist());
      notifyListeners();
      _schedule();
    }
  }

  String _friendlyError(Object e) {
    if (e is HlsFormatException) return e.message;
    if (e is FileSystemException) {
      return '写入失败：${e.osError?.message ?? e.message}（存储空间不足？）';
    }
    final s = e.toString();
    if (s.contains('DioException')) {
      final code = RegExp(r'status code of (\d+)').firstMatch(s)?.group(1);
      if (code != null) return '网络错误（HTTP $code）';
      if (s.contains('timeout')) return '网络超时';
      return '网络错误，请检查网络后重试';
    }
    return s.length > 120 ? s.substring(0, 120) : s;
  }

  /// 每秒统计速度、刷新前台通知
  void _updateTicker() {
    final hasWork = _running.isNotEmpty ||
        _tasks.any((t) => t.status == DownloadStatus.waiting);
    if (hasWork) {
      _tickTimer ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      _tick();
    } else {
      _tickTimer?.cancel();
      _tickTimer = null;
      unawaited(DownloadForegroundService.stop());
    }
  }

  void _tick() {
    var totalSpeed = 0;
    for (final entry in _bytesSinceTick.entries) {
      final task = _find(entry.key);
      if (task != null) {
        task.speed = entry.value;
        totalSpeed += entry.value;
      }
      _bytesSinceTick[entry.key] = 0;
    }
    final running = _tasks
        .where((t) => t.status == DownloadStatus.downloading)
        .toList();
    final waiting =
        _tasks.where((t) => t.status == DownloadStatus.waiting).length;
    if (running.isNotEmpty || waiting > 0) {
      final title = running.isNotEmpty
          ? '正在缓存 ${running.first.title} ${running.first.episodeTitle}'
          : '等待缓存…';
      final progress = running.isNotEmpty && running.first.totalSegments > 0
          ? (running.first.progress * 100).round().clamp(0, 100)
          : -1;
      final percent = running.isNotEmpty
          ? '${(running.first.progress * 100).toStringAsFixed(0)}%'
          : '';
      final parts = <String>[
        if (percent.isNotEmpty) percent,
        '${formatBytes(totalSpeed)}/s',
        if (running.length + waiting > 1) '剩余 ${running.length + waiting} 个任务',
      ];
      unawaited(DownloadForegroundService.update(
        title,
        parts.join(' · '),
        progress: progress,
      ));
    }
    notifyListeners();
  }

  void _notifyThrottled() {
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    Timer(const Duration(milliseconds: 400), () {
      _notifyScheduled = false;
      notifyListeners();
    });
    _persistSoon();
  }

  void _persistSoon() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(seconds: 2), _persist);
  }

  Future<void> _persist() async {
    final root = _root;
    if (root == null) return;
    try {
      final file = File('${root.path}/tasks.json');
      final tmp = File('${root.path}/tasks.json.tmp');
      await tmp.writeAsString(jsonEncode(_tasks.map((t) => t.toJson()).toList()),
          flush: true);
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('保存缓存任务失败: $e');
    }
  }

  Future<void> _downloadCover(String videoKey, String url) async {
    if (url.isEmpty || _root == null) return;
    final dio = HlsDownloader.createDio();
    try {
      final file = coverFileFor(videoKey);
      if (file == null || await file.exists()) return;
      await file.parent.create(recursive: true);
      final response = await dio.get<List<int>>(url,
          options: Options(responseType: ResponseType.bytes));
      final data = response.data;
      if (data != null && data.isNotEmpty) {
        await file.writeAsBytes(data, flush: true);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('缓存封面失败: $e');
    } finally {
      dio.close();
    }
  }
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : (value >= 100 ? 0 : 1))} ${units[unit]}';
}
