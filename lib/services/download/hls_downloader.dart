import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:pointycastle/export.dart';

import 'hls_parser.dart';

/// 单集 HLS 下载器
///
/// - 自动选择 master playlist 中的最高清晰度
/// - 多分片并发下载，单片失败自动重试
/// - AES-128 在下载时解密，输出不加密的本地 index.m3u8
/// - 已下载的分片会跳过，天然支持断点续传
class HlsDownloader {
  static const String indexFileName = 'index.m3u8';
  static const String userAgent =
      'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  final Dio _dio;
  final bool _ownsDio;
  final Directory dir;

  /// 要下载的 m3u8 地址（如设置了代理，这里已经是代理后的地址）
  final String url;
  final int concurrency;
  final int maxRetries;

  final CancelToken _cancelToken = CancelToken();
  bool _cancelled = false;

  final Map<String, Future<Uint8List>> _keyCache = {};

  HlsDownloader({
    required this.url,
    required this.dir,
    this.concurrency = 4,
    this.maxRetries = 3,
    Dio? dio,
  })  : _dio = dio ?? createDio(),
        _ownsDio = dio == null;

  static Dio createDio() {
    return Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 60),
      sendTimeout: const Duration(seconds: 15),
      headers: {'User-Agent': userAgent},
      followRedirects: true,
      maxRedirects: 5,
      responseType: ResponseType.bytes,
    ));
  }

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    if (!_cancelToken.isCancelled) {
      _cancelToken.cancel('cancelled');
    }
  }

  static String segmentFileName(int index, {bool fmp4 = false}) =>
      'seg_${index.toString().padLeft(5, '0')}.${fmp4 ? 'm4s' : 'ts'}';

  /// 执行下载
  ///
  /// [onPlaylist] 解析完播放列表后回调（总分片数、已完成分片数、已有字节数、总时长）
  /// [onSegment] 每完成一个分片回调（本次新增字节数）
  Future<void> run({
    required void Function(
            int totalSegments, int completedSegments, int existingBytes, double duration)
        onPlaylist,
    required void Function(int bytes) onSegment,
  }) async {
    try {
      await dir.create(recursive: true);

      final playlist = await _resolveMediaPlaylist(Uri.parse(url));
      _checkCancelled();

      for (final s in playlist.segments) {
        final key = s.key;
        if (key != null && !key.isAes128) {
          throw HlsFormatException('暂不支持的加密方式：${key.method}');
        }
      }

      final fmp4 = playlist.mapUri != null;

      // 初始化分片（fMP4）
      if (playlist.mapUri != null) {
        final initFile = File('${dir.path}/init.mp4');
        if (!await initFile.exists()) {
          final data = await _withRetry(
              () => _getBytes(playlist.mapUri!, range: playlist.mapByteRange));
          await _writeAtomically(initFile, data);
        }
      }

      // 统计已存在的分片
      final pending = <int>[];
      var completed = 0;
      var existingBytes = 0;
      for (var i = 0; i < playlist.segments.length; i++) {
        final f = File('${dir.path}/${segmentFileName(i, fmp4: fmp4)}');
        if (await f.exists()) {
          completed++;
          existingBytes += await f.length();
        } else {
          pending.add(i);
        }
      }
      onPlaylist(playlist.segments.length, completed, existingBytes,
          playlist.totalDuration);

      // 并发下载
      var cursor = 0;
      Object? firstError;
      Future<void> worker() async {
        while (!_cancelled && firstError == null) {
          if (cursor >= pending.length) return;
          final index = pending[cursor++];
          try {
            final bytes = await _downloadSegment(
                playlist.segments[index], index, fmp4: fmp4);
            if (!_cancelled) onSegment(bytes);
          } catch (e) {
            if (_cancelled) return;
            firstError ??= e;
            return;
          }
        }
      }

      final workerCount = concurrency.clamp(1, 16);
      await Future.wait(List.generate(workerCount, (_) => worker()));
      _checkCancelled();
      if (firstError != null) throw firstError!;

      await _writeLocalPlaylist(playlist, fmp4: fmp4);
    } finally {
      if (_ownsDio) {
        _dio.close();
      }
    }
  }

  void _checkCancelled() {
    if (_cancelled) throw const DownloadCancelledException();
  }

  Future<HlsMediaPlaylist> _resolveMediaPlaylist(Uri uri) async {
    var current = uri;
    for (var depth = 0; depth < 4; depth++) {
      final response = await _withRetry(() => _get(current));
      final text = utf8.decode(response.data as List<int>, allowMalformed: true);
      final base = response.realUri;
      final result = HlsParser.parse(text, base);
      if (!result.isMaster) return result.media!;
      final best = result.bestVariant;
      if (best == null) throw HlsFormatException('m3u8 中没有可用的清晰度');
      current = best.uri;
    }
    throw HlsFormatException('m3u8 嵌套层级过深');
  }

  Future<int> _downloadSegment(HlsSegment segment, int index,
      {required bool fmp4}) async {
    final file = File('${dir.path}/${segmentFileName(index, fmp4: fmp4)}');
    return _withRetry(() async {
      var data = await _getBytes(segment.uri, range: segment.byteRange);
      final key = segment.key;
      if (key != null && key.isAes128 && key.uri != null) {
        final keyBytes = await _getKey(key.uri!);
        data = await decryptAes128InIsolate(data, keyBytes, segment.effectiveIv);
      }
      if (!fmp4) {
        data = stripFakeTsHeader(data);
      }
      await _writeAtomically(file, data);
      return data.length;
    });
  }

  Future<Uint8List> _getKey(Uri uri) {
    return _keyCache.putIfAbsent(uri.toString(), () async {
      final data = await _withRetry(() => _getBytes(uri));
      if (data.length != 16) {
        // 部分源返回的是 hex 字符串
        final text = utf8.decode(data, allowMalformed: true).trim();
        if (text.length == 32 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(text)) {
          return Uint8List.fromList(List.generate(
              16, (i) => int.parse(text.substring(i * 2, i * 2 + 2), radix: 16)));
        }
        throw HlsFormatException('密钥长度异常（${data.length} 字节）');
      }
      return data;
    }).catchError((Object e) {
      _keyCache.remove(uri.toString());
      throw e;
    });
  }

  Future<Response<dynamic>> _get(Uri uri, {HlsByteRange? range}) {
    return _dio.getUri(
      uri,
      cancelToken: _cancelToken,
      options: Options(
        responseType: ResponseType.bytes,
        headers: range != null ? {'Range': range.rangeHeader} : null,
      ),
    );
  }

  Future<Uint8List> _getBytes(Uri uri, {HlsByteRange? range}) async {
    final response = await _get(uri, range: range);
    final data = response.data;
    if (data is Uint8List) return data;
    return Uint8List.fromList(data as List<int>);
  }

  Future<T> _withRetry<T>(Future<T> Function() action) async {
    var attempt = 0;
    while (true) {
      _checkCancelled();
      try {
        return await action();
      } on DioException catch (e) {
        if (_cancelled || CancelToken.isCancel(e)) {
          throw const DownloadCancelledException();
        }
        final status = e.response?.statusCode;
        // 4xx（除 408/429）重试无意义
        final retryable = status == null ||
            status >= 500 ||
            status == 408 ||
            status == 429;
        if (!retryable || attempt >= maxRetries) rethrow;
      } on HlsFormatException {
        rethrow;
      } on DownloadCancelledException {
        rethrow;
      } catch (_) {
        if (attempt >= maxRetries) rethrow;
      }
      attempt++;
      await Future.delayed(Duration(milliseconds: 800 * (1 << (attempt - 1))));
    }
  }

  Future<void> _writeAtomically(File file, List<int> data) async {
    final tmp = File('${file.path}.part');
    await tmp.writeAsBytes(data, flush: true);
    await tmp.rename(file.path);
  }

  Future<void> _writeLocalPlaylist(HlsMediaPlaylist playlist,
      {required bool fmp4}) async {
    final buffer = StringBuffer()
      ..writeln('#EXTM3U')
      ..writeln('#EXT-X-VERSION:${fmp4 ? 7 : 3}')
      ..writeln('#EXT-X-TARGETDURATION:${playlist.targetDuration}')
      ..writeln('#EXT-X-MEDIA-SEQUENCE:0')
      ..writeln('#EXT-X-PLAYLIST-TYPE:VOD');
    if (fmp4) buffer.writeln('#EXT-X-MAP:URI="init.mp4"');
    for (var i = 0; i < playlist.segments.length; i++) {
      final s = playlist.segments[i];
      if (s.discontinuity) buffer.writeln('#EXT-X-DISCONTINUITY');
      buffer
        ..writeln('#EXTINF:${s.duration.toStringAsFixed(6)},')
        ..writeln(segmentFileName(i, fmp4: fmp4));
    }
    buffer.writeln('#EXT-X-ENDLIST');
    await _writeAtomically(
        File('${dir.path}/$indexFileName'), utf8.encode(buffer.toString()));
  }
}

class DownloadCancelledException implements Exception {
  const DownloadCancelledException();
  @override
  String toString() => '下载已取消';
}

/// 在后台 isolate 中解密，避免阻塞 UI
Future<Uint8List> decryptAes128InIsolate(
    Uint8List data, Uint8List key, Uint8List iv) {
  return Isolate.run(() => decryptAes128Cbc(data, key, iv));
}

/// AES-128-CBC 解密，并去除合法的 PKCS7 填充
Uint8List decryptAes128Cbc(Uint8List data, Uint8List key, Uint8List iv) {
  final usable = data.length - data.length % 16;
  if (usable <= 0) return data;
  final cipher = CBCBlockCipher(AESEngine())
    ..init(false, ParametersWithIV<KeyParameter>(KeyParameter(key), iv));
  final out = Uint8List(usable);
  for (var offset = 0; offset < usable; offset += 16) {
    cipher.processBlock(data, offset, out, offset);
  }
  final pad = out[usable - 1];
  if (pad >= 1 && pad <= 16 && pad <= usable) {
    var valid = true;
    for (var i = usable - pad; i < usable; i++) {
      if (out[i] != pad) {
        valid = false;
        break;
      }
    }
    if (valid) return Uint8List.sublistView(out, 0, usable - pad);
  }
  return out;
}

/// 部分源会在 TS 分片前伪装图片头（PNG/JPG/BMP），这里定位真正的 TS 同步字节
Uint8List stripFakeTsHeader(Uint8List data) {
  const packet = 188;
  if (data.isEmpty || data[0] == 0x47) return data;
  final limit = data.length - packet * 2;
  for (var i = 1; i < limit && i < 64 * 1024; i++) {
    if (data[i] == 0x47 &&
        data[i + packet] == 0x47 &&
        data[i + packet * 2] == 0x47) {
      return Uint8List.sublistView(data, i);
    }
  }
  return data;
}
