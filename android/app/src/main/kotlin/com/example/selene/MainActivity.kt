package org.moontechlab.selene

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "org.moontechlab.selene/download_service"
        private const val REQUEST_NOTIFICATIONS_CODE = 1001
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "updateNotification" -> {
                        val title = call.argument<String>("title") ?: "正在缓存视频"
                        val content = call.argument<String>("content") ?: ""
                        val progress = call.argument<Int>("progress") ?: -1
                        result.success(updateDownloadNotification(title, content, progress))
                    }

                    "stopService" -> {
                        result.success(stopDownloadService())
                    }

                    "requestNotificationPermission" -> {
                        result.success(requestPostNotificationsIfNeeded())
                    }

                    "isOnWifi" -> {
                        result.success(isOnWifiOrEthernet())
                    }

                    "getAvailableStorageBytes" -> {
                        val path = call.argument<String>("path")
                        result.success(getAvailableBytes(path))
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun updateDownloadNotification(title: String, content: String, progress: Int): Boolean {
        return try {
            val intent = Intent(this, DownloadForegroundService::class.java).apply {
                action = DownloadForegroundService.ACTION_UPDATE
                putExtra(DownloadForegroundService.EXTRA_TITLE, title)
                putExtra(DownloadForegroundService.EXTRA_CONTENT, content)
                putExtra(DownloadForegroundService.EXTRA_PROGRESS, progress)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun stopDownloadService(): Boolean {
        return try {
            stopService(Intent(this, DownloadForegroundService::class.java))
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun requestPostNotificationsIfNeeded(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
            if (!granted) {
                requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQUEST_NOTIFICATIONS_CODE
                )
            }
            granted
        } else {
            true
        }
    }

    private fun isOnWifiOrEthernet(): Boolean {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val network = cm.activeNetwork ?: return false
                val caps = cm.getNetworkCapabilities(network) ?: return false
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
            } else {
                @Suppress("DEPRECATION")
                val type = cm.activeNetworkInfo?.type
                @Suppress("DEPRECATION")
                type == ConnectivityManager.TYPE_WIFI || type == ConnectivityManager.TYPE_ETHERNET
            }
        } catch (_: Exception) {
            true
        }
    }

    private fun getAvailableBytes(path: String?): Long? {
        if (path.isNullOrEmpty()) return null
        return try {
            StatFs(path).availableBytes
        } catch (_: Exception) {
            null
        }
    }
}
