import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// 与原生 Android `DownloadForegroundService` / 系统能力通信的桥接层。
///
/// 非 Android 平台及单元测试环境下所有调用均安全降级为 no-op。
class DownloadForegroundService {
  DownloadForegroundService._();

  static const MethodChannel _channel =
      MethodChannel('org.moontechlab.selene/download_service');

  static bool _permissionRequested = false;
  static bool _running = false;

  static Future<void> requestPermissionIfNeeded() async {
    if (!Platform.isAndroid || _permissionRequested) return;
    _permissionRequested = true;
    try {
      await _channel.invokeMethod<bool>('requestNotificationPermission');
    } catch (_) {}
  }

  static Future<void> update(
    String title,
    String content, {
    int progress = -1,
  }) async {
    if (!Platform.isAndroid) return;
    _running = true;
    try {
      await _channel.invokeMethod<bool>('updateNotification', {
        'title': title,
        'content': content,
        'progress': progress,
      });
    } catch (_) {}
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid || !_running) return;
    _running = false;
    try {
      await _channel.invokeMethod<bool>('stopService');
    } catch (_) {}
  }

  static Future<bool> isOnWifi() async {
    if (!Platform.isAndroid) return true;
    try {
      final result = await _channel.invokeMethod<bool>('isOnWifi');
      return result ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<int?> getAvailableStorageBytes(String path) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<int>(
        'getAvailableStorageBytes',
        {'path': path},
      );
    } catch (_) {
      return null;
    }
  }
}
