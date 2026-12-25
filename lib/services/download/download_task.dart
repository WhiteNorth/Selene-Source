/// 离线缓存任务模型
enum DownloadStatus {
  waiting, // 排队中
  downloading, // 下载中
  paused, // 已暂停
  completed, // 已完成
  failed, // 失败
}

class DownloadTask {
  /// 任务唯一 ID（同时作为本地目录名）
  final String taskId;

  /// 视频源 key / 视频 id（与后端播放记录一致）
  final String source;
  final String videoId;

  /// 集数索引（从 0 开始）
  final int episodeIndex;

  /// 该视频总集数（用于展示）
  int totalEpisodes;

  final String title;
  final String episodeTitle;
  final String sourceName;
  final String year;
  final String cover;
  final String searchTitle;

  /// 原始播放地址（m3u8）
  final String url;

  DownloadStatus status;

  /// 已完成分片 / 总分片
  int completedSegments;
  int totalSegments;

  /// 已下载字节数（解密后写盘的大小）
  int downloadedBytes;

  /// 视频总时长（秒，来自 m3u8 EXTINF 累加）
  double durationSeconds;

  /// 错误信息
  String? error;

  /// 本地播放进度（秒）
  int lastPosition;

  final int createdAt;
  int? completedAt;

  /// 运行时字段：下载速度（字节/秒），不持久化
  int speed = 0;

  DownloadTask({
    required this.taskId,
    required this.source,
    required this.videoId,
    required this.episodeIndex,
    required this.totalEpisodes,
    required this.title,
    required this.episodeTitle,
    required this.sourceName,
    required this.year,
    required this.cover,
    required this.searchTitle,
    required this.url,
    this.status = DownloadStatus.waiting,
    this.completedSegments = 0,
    this.totalSegments = 0,
    this.downloadedBytes = 0,
    this.durationSeconds = 0,
    this.error,
    this.lastPosition = 0,
    required this.createdAt,
    this.completedAt,
  });

  /// 同一部视频（同源同 id）的分组 key
  String get videoKey => '$source+$videoId';

  double get progress {
    if (status == DownloadStatus.completed) return 1.0;
    if (totalSegments <= 0) return 0.0;
    return (completedSegments / totalSegments).clamp(0.0, 1.0);
  }

  bool get isCompleted => status == DownloadStatus.completed;

  bool get isActive =>
      status == DownloadStatus.waiting || status == DownloadStatus.downloading;

  /// 估算总大小
  int get estimatedTotalBytes {
    if (status == DownloadStatus.completed) return downloadedBytes;
    if (completedSegments <= 0 || totalSegments <= 0) return 0;
    return (downloadedBytes / completedSegments * totalSegments).round();
  }

  String get statusText {
    switch (status) {
      case DownloadStatus.waiting:
        return '等待中';
      case DownloadStatus.downloading:
        return '下载中';
      case DownloadStatus.paused:
        return '已暂停';
      case DownloadStatus.completed:
        return '已完成';
      case DownloadStatus.failed:
        return '失败';
    }
  }

  Map<String, dynamic> toJson() => {
        'taskId': taskId,
        'source': source,
        'videoId': videoId,
        'episodeIndex': episodeIndex,
        'totalEpisodes': totalEpisodes,
        'title': title,
        'episodeTitle': episodeTitle,
        'sourceName': sourceName,
        'year': year,
        'cover': cover,
        'searchTitle': searchTitle,
        'url': url,
        'status': status.name,
        'completedSegments': completedSegments,
        'totalSegments': totalSegments,
        'downloadedBytes': downloadedBytes,
        'durationSeconds': durationSeconds,
        'error': error,
        'lastPosition': lastPosition,
        'createdAt': createdAt,
        'completedAt': completedAt,
      };

  factory DownloadTask.fromJson(Map<String, dynamic> json) {
    return DownloadTask(
      taskId: json['taskId'] as String,
      source: json['source'] as String? ?? '',
      videoId: json['videoId'] as String? ?? '',
      episodeIndex: json['episodeIndex'] as int? ?? 0,
      totalEpisodes: json['totalEpisodes'] as int? ?? 1,
      title: json['title'] as String? ?? '',
      episodeTitle: json['episodeTitle'] as String? ?? '',
      sourceName: json['sourceName'] as String? ?? '',
      year: json['year'] as String? ?? '',
      cover: json['cover'] as String? ?? '',
      searchTitle: json['searchTitle'] as String? ?? '',
      url: json['url'] as String? ?? '',
      status: DownloadStatus.values.firstWhere(
        (s) => s.name == json['status'],
        orElse: () => DownloadStatus.paused,
      ),
      completedSegments: json['completedSegments'] as int? ?? 0,
      totalSegments: json['totalSegments'] as int? ?? 0,
      downloadedBytes: json['downloadedBytes'] as int? ?? 0,
      durationSeconds: (json['durationSeconds'] as num?)?.toDouble() ?? 0,
      error: json['error'] as String?,
      lastPosition: json['lastPosition'] as int? ?? 0,
      createdAt: json['createdAt'] as int? ?? 0,
      completedAt: json['completedAt'] as int?,
    );
  }
}
