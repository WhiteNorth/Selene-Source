import 'dart:async';
import 'dart:io';

/// 只监听 127.0.0.1 的静态文件服务器，用于播放已缓存的 HLS
///
/// 播放器访问 `http://127.0.0.1:{port}/{taskId}/index.m3u8`，
/// 与在线播放走完全相同的 HLS/HTTP 路径，兼容性最好。
class LocalHlsServer {
  LocalHlsServer._();
  static final LocalHlsServer instance = LocalHlsServer._();

  HttpServer? _server;
  Directory? _root;
  Future<void>? _starting;

  int? get port => _server?.port;

  /// 启动（幂等）
  Future<void> ensureStarted(Directory root) async {
    _root = root;
    if (_server != null) return;
    _starting ??= _start();
    try {
      await _starting;
    } finally {
      _starting = null;
    }
  }

  Future<void> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    _server = server;
    server.listen(_handle, onError: (_) {}, onDone: () {
      if (identical(_server, server)) _server = null;
    });
  }

  /// 生成某个任务的播放地址
  Future<String> playUrl(Directory root, String taskId, String fileName) async {
    await ensureStarted(root);
    return 'http://127.0.0.1:${_server!.port}/${Uri.encodeComponent(taskId)}/$fileName';
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final root = _root;
      if (root == null ||
          (request.method != 'GET' && request.method != 'HEAD')) {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }

      final segments = request.uri.pathSegments;
      // 只允许 /{taskId}/{file} 两级，且禁止路径穿越
      if (segments.length != 2 ||
          segments.any((s) => s.isEmpty || s == '.' || s == '..' || s.contains('/') || s.contains('\\'))) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final file = File('${root.path}/${segments[0]}/${segments[1]}');
      if (!await file.exists()) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final length = await file.length();
      response.headers
        ..contentType = _contentType(segments[1])
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.cacheControlHeader, 'no-cache');

      var start = 0;
      var end = length - 1;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null && range.startsWith('bytes=') && length > 0) {
        final parts = range.substring(6).split('-');
        final s = int.tryParse(parts[0]);
        final e = parts.length > 1 ? int.tryParse(parts[1]) : null;
        if (s == null && e != null) {
          start = (length - e).clamp(0, length - 1);
        } else {
          start = (s ?? 0).clamp(0, length - 1);
          end = (e ?? length - 1).clamp(start, length - 1);
        }
        response.statusCode = HttpStatus.partialContent;
        response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length');
      } else {
        response.statusCode = HttpStatus.ok;
      }
      response.contentLength = length == 0 ? 0 : end - start + 1;

      if (request.method == 'HEAD' || length == 0) {
        await response.close();
        return;
      }
      await response.addStream(file.openRead(start, end + 1));
      await response.close();
    } catch (_) {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  ContentType _contentType(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.m3u8')) {
      return ContentType('application', 'vnd.apple.mpegurl');
    }
    if (lower.endsWith('.ts')) return ContentType('video', 'mp2t');
    if (lower.endsWith('.m4s') || lower.endsWith('.mp4')) {
      return ContentType('video', 'mp4');
    }
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
      return ContentType('image', 'jpeg');
    }
    return ContentType.binary;
  }
}
