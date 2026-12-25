import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:selene/services/download/hls_downloader.dart';
import 'package:selene/services/download/hls_parser.dart';
import 'package:selene/services/download/local_hls_server.dart';

Uint8List _encryptAes128CbcPkcs7(
    Uint8List plain, Uint8List key, Uint8List iv) {
  final padLen = 16 - (plain.length % 16);
  final padded = Uint8List(plain.length + padLen)
    ..setRange(0, plain.length, plain)
    ..fillRange(plain.length, plain.length + padLen, padLen);
  final cipher = CBCBlockCipher(AESEngine())
    ..init(true, ParametersWithIV<KeyParameter>(KeyParameter(key), iv));
  final out = Uint8List(padded.length);
  for (var i = 0; i < padded.length; i += 16) {
    cipher.processBlock(padded, i, out, i);
  }
  return out;
}

Uint8List _fakeTsPayload(int seed, {int packets = 4}) {
  final data = Uint8List(188 * packets);
  for (var p = 0; p < packets; p++) {
    final base = p * 188;
    data[base] = 0x47;
    for (var i = 1; i < 188; i++) {
      data[base + i] = (seed + p * 31 + i) & 0xff;
    }
  }
  return data;
}

void main() {
  group('HlsParser', () {
    test('selects highest bandwidth and uses resolution as tiebreaker', () {
      const master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
hd720/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1920x1080
//cdn.example.com/hd1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=854x480
https://other.example.com/mid/index.m3u8
''';
      final result =
          HlsParser.parse(master, Uri.parse('https://host.example.com/v/m.m3u8'));
      expect(result.isMaster, isTrue);
      expect(result.variants.length, 4);
      expect(
        result.bestVariant!.uri.toString(),
        'https://cdn.example.com/hd1080/index.m3u8',
      );
    });

    test('parses media tags: sequence, AES-128 IV, NONE, map, byterange, discontinuity', () {
      const media = '''
#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:10
#EXT-X-MAP:URI="init.mp4",BYTERANGE="100@0"
#EXT-X-KEY:METHOD=AES-128,URI="enc.key",IV=0x000000000000000000000000000000AA
#EXTINF:5.5,
#EXT-X-BYTERANGE:50@100
seg0.m4s
#EXT-X-KEY:METHOD=AES-128,URI="enc.key"
#EXT-X-DISCONTINUITY
#EXTINF:6.0,
#EXT-X-BYTERANGE:40
seg1.m4s
#EXT-X-KEY:METHOD=NONE
#EXTINF:4.0,
/abs/seg2.m4s
#EXT-X-ENDLIST
''';
      final parsed =
          HlsParser.parse(media, Uri.parse('https://host.example.com/v/p.m3u8'));
      expect(parsed.isMaster, isFalse);
      final pl = parsed.media!;
      expect(pl.targetDuration, 6);
      expect(pl.hasEndList, isTrue);
      expect(pl.mapUri.toString(), 'https://host.example.com/v/init.mp4');
      expect(pl.mapByteRange!.rangeHeader, 'bytes=0-99');
      expect(pl.segments.length, 3);
      expect(pl.totalDuration, closeTo(15.5, 0.001));

      final s0 = pl.segments[0];
      expect(s0.sequence, 10);
      expect(s0.byteRange!.rangeHeader, 'bytes=100-149');
      expect(s0.effectiveIv.last, 0xAA);
      expect(s0.discontinuity, isFalse);

      final s1 = pl.segments[1];
      expect(s1.sequence, 11);
      expect(s1.byteRange!.rangeHeader, 'bytes=150-189');
      expect(s1.effectiveIv.last, 11);
      expect(s1.discontinuity, isTrue);

      final s2 = pl.segments[2];
      expect(s2.uri.toString(), 'https://host.example.com/abs/seg2.m4s');
      expect(s2.key, isNull);
    });

    test('throws HlsFormatException on invalid input', () {
      expect(
        () => HlsParser.parse('not a playlist', Uri.parse('https://a.com/x.m3u8')),
        throwsA(isA<HlsFormatException>()),
      );
      expect(
        () => HlsParser.parse('#EXTM3U\n#EXT-X-ENDLIST\n',
            Uri.parse('https://a.com/x.m3u8')),
        throwsA(isA<HlsFormatException>()),
      );
    });
  });

  group('Crypto and TS helpers', () {
    test('decryptAes128Cbc roundtrips with PKCS7 padding', () {
      final key = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final iv = Uint8List.fromList(List.generate(16, (i) => 16 - i));
      final plain = Uint8List.fromList(utf8.encode('hello selene offline hls!'));
      final encrypted = _encryptAes128CbcPkcs7(plain, key, iv);
      final decrypted = decryptAes128Cbc(encrypted, key, iv);
      expect(decrypted, orderedEquals(plain));
    });

    test('stripFakeTsHeader removes prepended fake image bytes', () {
      final pngPrefix = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
      final ts = _fakeTsPayload(7, packets: 4);
      final disguised = Uint8List.fromList([...pngPrefix, ...ts]);
      expect(stripFakeTsHeader(disguised), orderedEquals(ts));
      expect(stripFakeTsHeader(ts), orderedEquals(ts));
    });
  });

  group('HlsDownloader + LocalHlsServer', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('selene_dl_test_');
    });

    tearDown(() async {
      await LocalHlsServer.instance.stop();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('downloads master->AES-128 media, resumes, cancels, and serves ranges',
        () async {
      final key = Uint8List.fromList(List.generate(16, (i) => 0x20 + i));
      final iv = Uint8List(16)..[15] = 1;
      final seg0Plain = _fakeTsPayload(1);
      final seg1Plain = _fakeTsPayload(2);
      final seg0Enc = _encryptAes128CbcPkcs7(seg0Plain, key, iv);
      final seg1Enc = _encryptAes128CbcPkcs7(seg1Plain, key, iv);

      final hits = <String, int>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        final path = req.uri.path;
        hits[path] = (hits[path] ?? 0) + 1;
        if (path == '/master.m3u8') {
          req.response.write(
            '#EXTM3U\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=500000\n'
            'low.m3u8\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=1500000\n'
            'high/index.m3u8\n',
          );
        } else if (path == '/high/index.m3u8') {
          req.response.write(
            '#EXTM3U\n'
            '#EXT-X-TARGETDURATION:4\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="enc.key",IV=0x00000000000000000000000000000001\n'
            '#EXTINF:2.0,\n'
            'seg0.ts\n'
            '#EXTINF:2.0,\n'
            'seg1.ts\n'
            '#EXT-X-ENDLIST\n',
          );
        } else if (path == '/high/enc.key') {
          req.response.add(key);
        } else if (path == '/high/seg0.ts') {
          req.response.add(seg0Enc);
        } else if (path == '/high/seg1.ts') {
          req.response.add(seg1Enc);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final taskDir = Directory('${tempDir.path}/task1');
      final downloader = HlsDownloader(
        url: 'http://127.0.0.1:${server.port}/master.m3u8',
        dir: taskDir,
        concurrency: 2,
      );
      int? totalSegs;
      var downloadedSegs = 0;
      await downloader.run(
        onPlaylist: (total, completed, existingBytes, duration) {
          totalSegs = total;
        },
        onSegment: (_) => downloadedSegs++,
      );
      expect(totalSegs, 2);
      expect(downloadedSegs, 2);

      final localIndex = await File('${taskDir.path}/index.m3u8').readAsString();
      expect(localIndex, isNot(contains('#EXT-X-KEY')));
      expect(localIndex, contains('seg_00000.ts'));
      expect(localIndex, contains('seg_00001.ts'));
      expect(
        await File('${taskDir.path}/seg_00000.ts').readAsBytes(),
        orderedEquals(seg0Plain),
      );
      expect(
        await File('${taskDir.path}/seg_00001.ts').readAsBytes(),
        orderedEquals(seg1Plain),
      );

      // LocalHlsServer: 200, 206 Range, 404 traversal
      final playUrl =
          await LocalHlsServer.instance.playUrl(tempDir, 'task1', 'index.m3u8');
      final client = HttpClient();
      addTearDown(client.close);

      final okResp = await (await client.getUrl(Uri.parse(playUrl))).close();
      expect(okResp.statusCode, HttpStatus.ok);
      await okResp.drain();

      final segUrl = Uri.parse(
        'http://127.0.0.1:${LocalHlsServer.instance.port}/task1/seg_00000.ts',
      );
      final rangeReq = await client.getUrl(segUrl);
      rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-9');
      final rangeResp = await rangeReq.close();
      expect(rangeResp.statusCode, HttpStatus.partialContent);
      final rangeBytes = await rangeResp.fold<List<int>>(
          <int>[], (acc, chunk) => acc..addAll(chunk));
      expect(rangeBytes, orderedEquals(seg0Plain.sublist(0, 10)));

      final badReq = await client.getUrl(
        Uri.parse('http://127.0.0.1:${LocalHlsServer.instance.port}/task1/..%2Ftasks.json'),
      );
      final badResp = await badReq.close();
      expect(badResp.statusCode, HttpStatus.notFound);
      await badResp.drain();

      // Resume: remove seg_00001.ts and confirm seg0.ts is NOT re-requested
      hits.clear();
      await File('${taskDir.path}/seg_00001.ts').delete();
      final resumer = HlsDownloader(
        url: 'http://127.0.0.1:${server.port}/master.m3u8',
        dir: taskDir,
        concurrency: 2,
      );
      await resumer.run(
        onPlaylist: (_, completed, __, ___) => expect(completed, 1),
        onSegment: (_) {},
      );
      expect(hits['/high/seg0.ts'], isNull);
      expect(hits['/high/seg1.ts'], 1);

      // Cancel: cancelling before run throws DownloadCancelledException
      final cancelled = HlsDownloader(
        url: 'http://127.0.0.1:${server.port}/master.m3u8',
        dir: Directory('${tempDir.path}/task2'),
      )..cancel();
      expect(
        () => cancelled.run(onPlaylist: (_, __, ___, ____) {}, onSegment: (_) {}),
        throwsA(isA<DownloadCancelledException>()),
      );
    });

    test('downloads and decodes a real ffmpeg AES-128 HLS stream', () async {
      final hasFfmpeg = (await Process.run('which', ['ffmpeg'])).exitCode == 0;
      final hasFfprobe =
          (await Process.run('which', ['ffprobe'])).exitCode == 0;
      if (!hasFfmpeg || !hasFfprobe) {
        markTestSkipped('ffmpeg/ffprobe not installed');
        return;
      }

      final srcDir = Directory('${tempDir.path}/src')..createSync();
      final keyBytes = Uint8List.fromList(List.generate(16, (i) => 0x33 + i));
      final keyFile = File('${srcDir.path}/enc.key')..writeAsBytesSync(keyBytes);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final keyInfo = File('${srcDir.path}/enc.keyinfo')
        ..writeAsStringSync(
          'http://127.0.0.1:${server.port}/enc.key\n'
          '${keyFile.path}\n',
        );

      final gen = await Process.run('ffmpeg', [
        '-y',
        '-f',
        'lavfi',
        '-i',
        'testsrc=duration=4:size=320x180:rate=25',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:duration=4',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-hls_time',
        '2',
        '-hls_playlist_type',
        'vod',
        '-hls_key_info_file',
        keyInfo.path,
        '${srcDir.path}/index.m3u8',
      ]);
      expect(gen.exitCode, 0, reason: 'ffmpeg generate failed: ${gen.stderr}');

      server.listen((req) async {
        final name = req.uri.pathSegments.last;
        final file = File('${srcDir.path}/$name');
        if (await file.exists()) {
          await req.response.addStream(file.openRead());
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final dstDir = Directory('${tempDir.path}/dst');
      final downloader = HlsDownloader(
        url: 'http://127.0.0.1:${server.port}/index.m3u8',
        dir: dstDir,
        concurrency: 2,
      );
      await downloader.run(
        onPlaylist: (_, __, ___, ____) {},
        onSegment: (_) {},
      );

      final localM3u8 = '${dstDir.path}/index.m3u8';
      expect(await File(localM3u8).exists(), isTrue);

      final probe = await Process.run('ffprobe', [
        '-v',
        'error',
        '-print_format',
        'json',
        '-show_streams',
        '-show_format',
        localM3u8,
      ]);
      expect(probe.exitCode, 0, reason: 'ffprobe failed: ${probe.stderr}');
      final info = jsonDecode(probe.stdout as String) as Map<String, dynamic>;
      final streams = (info['streams'] as List).cast<Map<String, dynamic>>();
      final codecs = streams.map((s) => s['codec_type']).toSet();
      expect(codecs, containsAll(['video', 'audio']));
      final duration =
          double.parse((info['format'] as Map<String, dynamic>)['duration'] as String);
      expect(duration, closeTo(4.0, 0.5));

      final decode = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-allowed_extensions',
        'ALL',
        '-i',
        localM3u8,
        '-f',
        'null',
        '-',
      ]);
      expect(decode.exitCode, 0, reason: 'ffmpeg decode failed: ${decode.stderr}');
    });
  });
}
