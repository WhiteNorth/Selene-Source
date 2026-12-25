import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/play_record.dart';
import '../services/api_service.dart';
import '../services/download/download_manager.dart';
import '../services/download/download_task.dart';
import '../utils/device_utils.dart';
import '../widgets/video_player_surface.dart';
import '../widgets/video_player_widget.dart';

/// 离线缓存播放器：不依赖网络与登录态，直接通过本地回环 HTTP 服务播放已缓存的 HLS
class OfflinePlayerScreen extends StatefulWidget {
  final List<DownloadTask> episodes;
  final int initialIndex;

  const OfflinePlayerScreen({
    super.key,
    required this.episodes,
    this.initialIndex = 0,
  });

  @override
  State<OfflinePlayerScreen> createState() => _OfflinePlayerScreenState();
}

class _OfflinePlayerScreenState extends State<OfflinePlayerScreen>
    with WidgetsBindingObserver {
  static const Duration _saveProgressInterval = Duration(seconds: 10);

  late SystemUiOverlayStyle _originalStyle;
  bool _initialized = false;
  late bool _isTablet;
  late bool _isPortraitTablet;

  late int _currentIndex;
  VideoPlayerWidgetController? _controller;
  String? _errorMessage;
  bool _isResolving = true;

  DateTime? _lastSaveTime;
  int? _lastSavePosition;
  Duration? _resumeStartAt;
  int _loadGeneration = 0;

  DownloadTask get _currentTask => widget.episodes[_currentIndex];

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.episodes.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.episodes.length - 1);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _isTablet = DeviceUtils.isTablet(context);
      _isPortraitTablet = DeviceUtils.isPortraitTablet(context);
      if (!_isTablet) {
        _setPortraitOrientation();
      }
      final theme = Theme.of(context);
      final isDarkMode = theme.brightness == Brightness.dark;
      _originalStyle = SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness:
            isDarkMode ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDarkMode ? Brightness.dark : Brightness.light,
        systemNavigationBarColor: theme.scaffoldBackgroundColor,
        systemNavigationBarIconBrightness:
            isDarkMode ? Brightness.light : Brightness.dark,
      );
      _initialized = true;
      if (widget.episodes.isEmpty) {
        _errorMessage = '没有可播放的缓存集数';
        _isResolving = false;
      } else {
        unawaited(_loadEpisode(_currentIndex));
      }
    }
  }

  void _setPortraitOrientation() {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
  }

  void _restoreOrientation() {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  Future<void> _loadEpisode(int index) async {
    final generation = ++_loadGeneration;
    if (index < 0 || index >= widget.episodes.length) return;
    final task = widget.episodes[index];
    setState(() {
      _currentIndex = index;
      _errorMessage = null;
      _isResolving = true;
    });
    _lastSaveTime = null;
    _lastSavePosition = null;

    await DownloadManager.instance.init();
    if (!mounted || generation != _loadGeneration) return;

    if (!DownloadManager.instance.isLocalFileValid(task)) {
      setState(() {
        _isResolving = false;
        _errorMessage = '本地缓存文件不存在或已损坏';
      });
      return;
    }

    try {
      final url = await DownloadManager.instance.playUrl(task);
      if (!mounted || generation != _loadGeneration) return;
      _resumeStartAt = task.lastPosition > 5 &&
              (task.durationSeconds <= 0 ||
                  task.lastPosition < task.durationSeconds - 10)
          ? Duration(seconds: task.lastPosition)
          : null;
      setState(() => _isResolving = false);
      await _controller?.updateDataSource(url, startAt: null);
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _isResolving = false;
        _errorMessage = '无法启动离线播放：$e';
      });
    }
  }

  void _onVideoReady() {
    if (!mounted) return;
    _lastSaveTime = null;
    _controller?.addProgressListener(_onProgressUpdate);
    final resumeAt = _resumeStartAt;
    if (resumeAt != null) {
      _resumeStartAt = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_controller?.seekTo(resumeAt));
        }
      });
    }
  }

  void _onProgressUpdate() {
    _saveProgress();
  }

  void _saveProgress({bool force = false}) {
    if (widget.episodes.isEmpty || _controller == null) return;
    final position = _controller!.currentPosition;
    final duration = _controller!.duration;
    if (position == null || position.inSeconds < 1) return;

    final playTime = position.inSeconds;
    if (!force) {
      final now = DateTime.now();
      if (_lastSaveTime != null &&
          now.difference(_lastSaveTime!) < _saveProgressInterval) {
        return;
      }
      if (_lastSavePosition != null && playTime == _lastSavePosition!) {
        return;
      }
    }

    _lastSaveTime = DateTime.now();
    _lastSavePosition = playTime;

    final task = _currentTask;
    DownloadManager.instance.savePosition(task.taskId, playTime);

    final totalTime = (duration != null && duration.inSeconds > 0)
        ? duration.inSeconds
        : task.durationSeconds.round();
    final record = PlayRecord(
      id: task.videoId,
      source: task.source,
      title: task.title,
      sourceName: task.sourceName,
      year: task.year,
      cover: task.cover,
      index: task.episodeIndex + 1,
      totalEpisodes: task.totalEpisodes,
      playTime: playTime,
      totalTime: totalTime,
      saveTime: DateTime.now().millisecondsSinceEpoch,
      searchTitle: task.searchTitle,
    );
    unawaited(ApiService.savePlayRecordSilently(record));
  }

  void _onNextEpisode() {
    if (_currentIndex >= widget.episodes.length - 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已经是最后一集已缓存视频了')),
      );
      return;
    }
    _saveProgress(force: true);
    unawaited(_loadEpisode(_currentIndex + 1));
  }

  void _onVideoCompleted() {
    if (_currentIndex >= widget.episodes.length - 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('播放完成')),
      );
      return;
    }
    _saveProgress(force: true);
    unawaited(_loadEpisode(_currentIndex + 1));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (DeviceUtils.isPC()) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _saveProgress(force: true);
    } else if (state == AppLifecycleState.resumed) {
      _lastSaveTime = null;
      _lastSavePosition = null;
    }
  }

  @override
  void dispose() {
    _saveProgress(force: true);
    _controller?.removeProgressListener(_onProgressUpdate);
    WidgetsBinding.instance.removeObserver(this);
    _restoreOrientation();
    SystemChrome.setSystemUIOverlayStyle(_originalStyle);
    _controller?.dispose();
    super.dispose();
  }

  Widget _buildPlayer() {
    if (widget.episodes.isEmpty) {
      return Container(
        color: Colors.black,
        child: Center(
          child: Text(
            _errorMessage ?? '没有可播放的视频',
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
    }
    final task = _currentTask;
    return Stack(
      children: [
        VideoPlayerWidget(
          surface: DeviceUtils.isPC()
              ? VideoPlayerSurface.desktop
              : VideoPlayerSurface.mobile,
          url: null,
          onBackPressed: () => Navigator.of(context).maybePop(),
          onControllerCreated: (controller) {
            _controller = controller;
            if (!_isResolving && _errorMessage == null) {
              unawaited(_loadEpisode(_currentIndex));
            }
          },
          onReady: _onVideoReady,
          onNextEpisode: _onNextEpisode,
          onVideoCompleted: _onVideoCompleted,
          onPause: () => _saveProgress(force: true),
          isLastEpisode: _currentIndex >= widget.episodes.length - 1,
          onCastStarted: null,
          videoTitle: task.title,
          currentEpisodeIndex: task.episodeIndex,
          totalEpisodes: task.totalEpisodes,
          sourceName: task.sourceName,
        ),
        if (_isResolving)
          Container(
            color: Colors.black54,
            child: const Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),
          ),
        if (_errorMessage != null)
          Container(
            color: Colors.black87,
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error_outline, color: Colors.white70, size: 42),
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                ),
                const SizedBox(height: 16),
                TextButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('返回'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildInfoSection(ThemeData theme) {
    final isDarkMode = theme.brightness == Brightness.dark;
    if (widget.episodes.isEmpty) return const SizedBox.shrink();
    final task = _currentTask;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            task.title,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.bold,
              color: isDarkMode ? Colors.white : const Color(0xFF2c3e50),
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFF2ecc71).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: const Color(0xFF2ecc71).withValues(alpha: 0.6),
                  ),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.offline_pin, size: 13, color: Color(0xFF2ecc71)),
                    SizedBox(width: 4),
                    Text(
                      '离线播放',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFF2ecc71),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (task.sourceName.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: isDarkMode ? Colors.grey[600]! : Colors.grey[400]!,
                    ),
                  ),
                  child: Text(
                    task.sourceName,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: isDarkMode ? Colors.grey[300] : Colors.black87,
                    ),
                  ),
                ),
              Text(
                task.episodeTitle,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: isDarkMode ? Colors.grey[300] : Colors.grey[700],
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                formatBytes(task.downloadedBytes),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
                ),
              ),
            ],
          ),
          if (widget.episodes.length > 1) ...[
            const SizedBox(height: 20),
            Text(
              '已缓存选集 (${widget.episodes.length})',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: isDarkMode ? Colors.white : const Color(0xFF2c3e50),
              ),
            ),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: _isTablet ? 4 : 3,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: 2.3,
              ),
              itemCount: widget.episodes.length,
              itemBuilder: (context, index) {
                final ep = widget.episodes[index];
                final isCurrent = index == _currentIndex;
                return GestureDetector(
                  onTap: isCurrent
                      ? null
                      : () {
                          _saveProgress(force: true);
                          unawaited(_loadEpisode(index));
                        },
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      color: isCurrent
                          ? const Color(0xFF2ecc71).withValues(alpha: 0.2)
                          : (isDarkMode ? Colors.grey[800] : Colors.grey[200]),
                      borderRadius: BorderRadius.circular(8),
                      border: isCurrent
                          ? Border.all(
                              color: const Color(0xFF2ecc71), width: 1.8)
                          : null,
                    ),
                    child: Text(
                      ep.episodeTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight:
                            isCurrent ? FontWeight.w600 : FontWeight.w400,
                        color: isCurrent
                            ? const Color(0xFF2ecc71)
                            : (isDarkMode ? Colors.white : Colors.black87),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDarkMode = theme.brightness == Brightness.dark;
    final landscapeTablet = _isTablet && !_isPortraitTablet;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.black,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor:
            isDarkMode ? Colors.black : theme.scaffoldBackgroundColor,
        systemNavigationBarIconBrightness:
            isDarkMode ? Brightness.light : Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor:
            isDarkMode ? theme.scaffoldBackgroundColor : const Color(0xFFf4f7f9),
        body: SafeArea(
          bottom: false,
          child: landscapeTablet
              ? Row(
                  children: [
                    Expanded(flex: 3, child: _buildPlayer()),
                    Expanded(flex: 2, child: _buildInfoSection(theme)),
                  ],
                )
              : Column(
                  children: [
                    AspectRatio(aspectRatio: 16 / 9, child: _buildPlayer()),
                    Expanded(child: _buildInfoSection(theme)),
                  ],
                ),
        ),
      ),
    );
  }
}
