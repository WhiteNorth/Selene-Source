import 'dart:typed_data';

/// HLS (m3u8) 解析器：只实现离线下载需要的子集
///
/// 支持：master playlist（选择最高带宽）、media playlist、
/// #EXT-X-KEY (AES-128)、#EXT-X-MAP、#EXT-X-BYTERANGE、#EXT-X-DISCONTINUITY

class HlsByteRange {
  final int length;
  final int offset;

  const HlsByteRange(this.length, this.offset);

  /// HTTP Range 头
  String get rangeHeader => 'bytes=$offset-${offset + length - 1}';
}

class HlsKey {
  /// NONE / AES-128 / SAMPLE-AES ...
  final String method;
  final Uri? uri;

  /// 显式 IV（16 字节），为空时使用媒体序号作为 IV
  final Uint8List? iv;

  const HlsKey({required this.method, this.uri, this.iv});

  bool get isNone => method.toUpperCase() == 'NONE';
  bool get isAes128 => method.toUpperCase() == 'AES-128';
}

class HlsSegment {
  final Uri uri;
  final double duration;
  final int sequence;
  final HlsKey? key;
  final HlsByteRange? byteRange;
  final bool discontinuity;

  const HlsSegment({
    required this.uri,
    required this.duration,
    required this.sequence,
    this.key,
    this.byteRange,
    this.discontinuity = false,
  });

  /// 实际使用的 IV
  Uint8List get effectiveIv {
    final explicit = key?.iv;
    if (explicit != null) return explicit;
    final iv = Uint8List(16);
    var seq = sequence;
    for (var i = 15; i >= 0 && seq > 0; i--) {
      iv[i] = seq & 0xff;
      seq >>= 8;
    }
    return iv;
  }
}

class HlsVariant {
  final Uri uri;
  final int bandwidth;
  final String? resolution;

  const HlsVariant({required this.uri, required this.bandwidth, this.resolution});

  /// 分辨率面积，用于在带宽相同时比较
  int get pixels {
    final r = resolution;
    if (r == null) return 0;
    final parts = r.toLowerCase().split('x');
    if (parts.length != 2) return 0;
    return (int.tryParse(parts[0]) ?? 0) * (int.tryParse(parts[1]) ?? 0);
  }
}

class HlsMediaPlaylist {
  final List<HlsSegment> segments;
  final int targetDuration;
  final Uri? mapUri;
  final HlsByteRange? mapByteRange;
  final bool hasEndList;

  const HlsMediaPlaylist({
    required this.segments,
    required this.targetDuration,
    this.mapUri,
    this.mapByteRange,
    this.hasEndList = true,
  });

  double get totalDuration =>
      segments.fold(0.0, (sum, s) => sum + s.duration);
}

class HlsParseResult {
  final List<HlsVariant> variants;
  final HlsMediaPlaylist? media;

  const HlsParseResult.master(this.variants) : media = null;
  const HlsParseResult.media(HlsMediaPlaylist this.media) : variants = const [];

  bool get isMaster => media == null;

  /// 选择最佳清晰度
  HlsVariant? get bestVariant {
    if (variants.isEmpty) return null;
    final sorted = List<HlsVariant>.from(variants)
      ..sort((a, b) {
        final c = b.bandwidth.compareTo(a.bandwidth);
        return c != 0 ? c : b.pixels.compareTo(a.pixels);
      });
    return sorted.first;
  }
}

class HlsFormatException implements Exception {
  final String message;
  HlsFormatException(this.message);
  @override
  String toString() => message;
}

class HlsParser {
  static HlsParseResult parse(String content, Uri baseUri) {
    // 去掉 BOM，统一换行
    final text = content.replaceFirst('\uFEFF', '').replaceAll('\r', '');
    final lines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    if (lines.isEmpty || !lines.first.startsWith('#EXTM3U')) {
      throw HlsFormatException('不是有效的 m3u8 文件');
    }

    if (lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'))) {
      return HlsParseResult.master(_parseMaster(lines, baseUri));
    }
    return HlsParseResult.media(_parseMedia(lines, baseUri));
  }

  static List<HlsVariant> _parseMaster(List<String> lines, Uri baseUri) {
    final variants = <HlsVariant>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
      final attrs = parseAttributes(line.substring('#EXT-X-STREAM-INF:'.length));
      // 下一个非注释行是 URI
      var j = i + 1;
      while (j < lines.length && lines[j].startsWith('#')) {
        j++;
      }
      if (j >= lines.length) break;
      variants.add(HlsVariant(
        uri: baseUri.resolve(lines[j]),
        bandwidth: int.tryParse(attrs['BANDWIDTH'] ?? '') ?? 0,
        resolution: attrs['RESOLUTION'],
      ));
      i = j;
    }
    return variants;
  }

  static HlsMediaPlaylist _parseMedia(List<String> lines, Uri baseUri) {
    final segments = <HlsSegment>[];
    var targetDuration = 10;
    var mediaSequence = 0;
    HlsKey? currentKey;
    Uri? mapUri;
    HlsByteRange? mapRange;
    var hasEndList = false;

    double? pendingDuration;
    HlsByteRange? pendingRange;
    var pendingDiscontinuity = false;
    // BYTERANGE 未给 offset 时，紧接上一个分片
    int lastRangeEnd = 0;

    for (final line in lines) {
      if (line.startsWith('#EXT-X-TARGETDURATION:')) {
        targetDuration =
            double.tryParse(line.split(':')[1])?.ceil() ?? targetDuration;
      } else if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        mediaSequence = int.tryParse(line.split(':')[1]) ?? 0;
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final attrs = parseAttributes(line.substring('#EXT-X-KEY:'.length));
        final method = attrs['METHOD'] ?? 'NONE';
        final uriStr = attrs['URI'];
        currentKey = HlsKey(
          method: method,
          uri: uriStr != null ? baseUri.resolve(uriStr) : null,
          iv: _parseIv(attrs['IV']),
        );
        if (currentKey.isNone) currentKey = null;
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final attrs = parseAttributes(line.substring('#EXT-X-MAP:'.length));
        final uriStr = attrs['URI'];
        if (uriStr != null) mapUri = baseUri.resolve(uriStr);
        final br = attrs['BYTERANGE'];
        if (br != null) mapRange = _parseByteRange(br, 0);
      } else if (line.startsWith('#EXTINF:')) {
        final value = line.substring('#EXTINF:'.length).split(',').first;
        pendingDuration = double.tryParse(value.trim()) ?? 0;
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        pendingRange = _parseByteRange(
            line.substring('#EXT-X-BYTERANGE:'.length), lastRangeEnd);
      } else if (line.startsWith('#EXT-X-DISCONTINUITY') &&
          !line.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE')) {
        pendingDiscontinuity = true;
      } else if (line.startsWith('#EXT-X-ENDLIST')) {
        hasEndList = true;
      } else if (!line.startsWith('#')) {
        // 分片 URI
        segments.add(HlsSegment(
          uri: baseUri.resolve(line),
          duration: pendingDuration ?? 0,
          sequence: mediaSequence + segments.length,
          key: currentKey,
          byteRange: pendingRange,
          discontinuity: pendingDiscontinuity && segments.isNotEmpty,
        ));
        if (pendingRange != null) {
          lastRangeEnd = pendingRange.offset + pendingRange.length;
        }
        pendingDuration = null;
        pendingRange = null;
        pendingDiscontinuity = false;
      }
    }

    if (segments.isEmpty) {
      throw HlsFormatException('m3u8 中没有可下载的分片');
    }

    return HlsMediaPlaylist(
      segments: segments,
      targetDuration: targetDuration,
      mapUri: mapUri,
      mapByteRange: mapRange,
      hasEndList: hasEndList,
    );
  }

  /// 解析 `KEY=VALUE,KEY="VALUE"` 形式的属性列表
  static Map<String, String> parseAttributes(String input) {
    final result = <String, String>{};
    final regex = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)');
    for (final m in regex.allMatches(input)) {
      var value = m.group(2) ?? '';
      if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
        value = value.substring(1, value.length - 1);
      }
      result[m.group(1)!] = value;
    }
    return result;
  }

  static Uint8List? _parseIv(String? iv) {
    if (iv == null) return null;
    var hex = iv.trim();
    if (hex.startsWith('0x') || hex.startsWith('0X')) hex = hex.substring(2);
    if (hex.isEmpty) return null;
    hex = hex.padLeft(32, '0');
    if (hex.length > 32) hex = hex.substring(hex.length - 32);
    final out = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static HlsByteRange? _parseByteRange(String value, int defaultOffset) {
    final parts = value.trim().split('@');
    final length = int.tryParse(parts[0]);
    if (length == null) return null;
    final offset = parts.length > 1 ? int.tryParse(parts[1]) : defaultOffset;
    return HlsByteRange(length, offset ?? defaultOffset);
  }
}
