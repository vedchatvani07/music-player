package com.melo.mobile

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : AudioServiceActivity() {
    private val updaterChannel = "com.melo.mobile/updater"
    private val deeplinkChannelName = "com.melo.mobile/deeplink"
    private var deeplinkMethodChannel: MethodChannel? = null
    private var pendingInitialLink: String? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val link = intent.dataString
        if (!link.isNullOrBlank()) {
            val ch = deeplinkMethodChannel
            if (ch != null) {
                ch.invokeMethod("onDeepLink", link)
            } else {
                pendingInitialLink = link
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (pendingInitialLink == null) {
            pendingInitialLink = intent?.dataString
        }
        val dlChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, deeplinkChannelName)
        deeplinkMethodChannel = dlChannel
        dlChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialLink" -> {
                    val link = pendingInitialLink
                    pendingInitialLink = null
                    result.success(link)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.melo.mobile/links")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openUrl" -> {
                        val rawUrl = call.argument<String>("url")?.trim() ?: ""
                        if (rawUrl.isEmpty() ||
                            (!rawUrl.startsWith("https://") && !rawUrl.startsWith("http://"))
                        ) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        try {
                            val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse(rawUrl)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(viewIntent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, updaterChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canRequestPackageInstalls" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(allowed)
                    }
                    "openInstallPermissionSettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("OPEN_SETTINGS_FAILED", e.message, null)
                        }
                    }
                    "installApk" -> {
                        val apkPath = call.argument<String>("path")?.trim() ?: ""
                        if (apkPath.isEmpty()) {
                            result.error("INVALID_PATH", "Missing APK path", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val apkFile = File(apkPath)
                            if (!apkFile.exists()) {
                                result.error("FILE_NOT_FOUND", "APK file not found", null)
                                return@setMethodCallHandler
                            }
                            val apkUri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apkFile
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(apkUri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(installIntent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("INSTALL_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
