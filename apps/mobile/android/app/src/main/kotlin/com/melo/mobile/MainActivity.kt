package com.melo.mobile

import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.telephony.TelephonyManager
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

class MainActivity : AudioServiceActivity() {
    private val updaterChannel = "com.melo.mobile/updater"
    private val deeplinkChannelName = "com.melo.mobile/deeplink"
    private val mainHandler = Handler(Looper.getMainLooper())
    private var deeplinkMethodChannel: MethodChannel? = null
    private var pendingInitialLink: String? = null
    private var poTokenMinter: PoTokenMinter? = null
    private var audioWindowDecoder: AudioWindowDecoder? = null
    private var audioCallStatePlugin: AudioCallStatePlugin? = null
    private var solsticePcmTrackPlugin: SolsticePcmTrackPlugin? = null
    private var audioOutputProfilePlugin: AudioOutputProfilePlugin? = null
    private var batteryOptimizationPlugin: BatteryOptimizationPlugin? = null
    private var connectivityCallback: ConnectivityManager.NetworkCallback? = null

    override fun onPause() {
        try {
            poTokenMinter?.destroy()
        } catch (_: Throwable) {}
        super.onPause()
    }

    override fun onDestroy() {
        unregisterConnectivityCallback()
        poTokenMinter?.destroy()
        audioWindowDecoder?.release()
        audioCallStatePlugin?.release()
        solsticePcmTrackPlugin?.release()
        audioOutputProfilePlugin?.release()
        batteryOptimizationPlugin?.release()
        super.onDestroy()
    }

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
        val minter = PoTokenMinter(applicationContext)
        poTokenMinter = minter
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.melo/po_token")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "mintToken" -> {
                        val visitorData = call.argument<String>("visitorData")?.trim() ?: ""
                        val videoId = call.argument<String>("videoId")?.trim() ?: ""
                        minter.mint(visitorData, videoId) { tokenMap ->
                            if (tokenMap == null) {
                                result.success(null)
                            } else {
                                result.success(tokenMap)
                            }
                        }
                    }
                    "clearCache" -> {
                        minter.destroy()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        val windowDecoder = AudioWindowDecoder(applicationContext)
        audioWindowDecoder = windowDecoder
        val callStatePlugin = AudioCallStatePlugin(applicationContext)
        audioCallStatePlugin = callStatePlugin
        callStatePlugin.register(flutterEngine)
        val pcmTrackPlugin = SolsticePcmTrackPlugin()
        solsticePcmTrackPlugin = pcmTrackPlugin
        pcmTrackPlugin.register(flutterEngine)
        val outputProfilePlugin = AudioOutputProfilePlugin(applicationContext)
        audioOutputProfilePlugin = outputProfilePlugin
        outputProfilePlugin.register(flutterEngine)
        val batteryPlugin = BatteryOptimizationPlugin(applicationContext)
        batteryOptimizationPlugin = batteryPlugin
        batteryPlugin.register(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.melo/audio_decoder")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "decodeWindow" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        val startMs = (call.argument<Number>("startMs")?.toLong()) ?: 0L
                        val durationMs = (call.argument<Number>("durationMs")?.toLong()) ?: 30_000L
                        val targetSampleRate = (call.argument<Number>("targetSampleRate")?.toInt()) ?: 22_050
                        windowDecoder.decodeWindowAsync(
                            filePath = filePath,
                            startMs = startMs,
                            durationMs = durationMs,
                            targetSampleRate = targetSampleRate,
                            result = result,
                        )
                    }
                    else -> result.notImplemented()
                }
            }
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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.melo.mobile/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openBatterySettings" -> {
                        try {
                            val detailsIntent = Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName")
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(detailsIntent)
                            result.success(true)
                        } catch (_: Exception) {
                            try {
                                val batteryIntent = Intent(
                                    Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(batteryIntent)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "getNoBackupFilesDir" -> {
                        try {
                            result.success(applicationContext.noBackupFilesDir.absolutePath)
                        } catch (_: Throwable) {
                            result.success(null)
                        }
                    }
                    "getNetworkSignature" -> {
                        result.success(computeNetworkSignature())
                    }
                    "getAudioOutputCapabilities" -> {
                        inspectAudioOutputCapabilities { info ->
                            result.success(info)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.melo.mobile/device_health")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceHealth" -> result.success(readDeviceHealthSnapshot())
                    else -> result.notImplemented()
                }
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.melo.mobile/connectivity_events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    registerConnectivityCallback(events)
                }

                override fun onCancel(arguments: Any?) {
                    unregisterConnectivityCallback()
                }
            })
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

    private fun readDeviceHealthSnapshot(): Map<String, Any> {
        var batteryLevel = -1
        var isCharging = false
        try {
            val bm = applicationContext.getSystemService(Context.BATTERY_SERVICE)
                as? BatteryManager
            val cap = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
            if (cap in 0..100) {
                batteryLevel = cap
            }
            val sticky = applicationContext.registerReceiver(
                null,
                IntentFilter(Intent.ACTION_BATTERY_CHANGED),
            )
            if (sticky != null) {
                if (batteryLevel < 0) {
                    val lvl = sticky.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                    val scale = sticky.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
                    if (lvl >= 0 && scale > 0) {
                        batteryLevel = ((lvl * 100f) / scale).toInt().coerceIn(0, 100)
                    }
                }
                val status = sticky.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
                isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                    status == BatteryManager.BATTERY_STATUS_FULL
            }
        } catch (_: Throwable) {}

        var isPowerSaveMode = false
        var thermalStatus = 0
        try {
            val pm = applicationContext.getSystemService(Context.POWER_SERVICE)
                as? PowerManager
            if (pm != null) {
                isPowerSaveMode = pm.isPowerSaveMode
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    thermalStatus = pm.currentThermalStatus
                }
            }
        } catch (_: Throwable) {}

        var isMetered = false
        var hasValidatedInternet = false
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager
            if (cm != null) {
                isMetered = cm.isActiveNetworkMetered
                val active = cm.activeNetwork
                val caps = if (active != null) cm.getNetworkCapabilities(active) else null
                hasValidatedInternet = hasValidatedCapabilities(caps)
            }
        } catch (_: Throwable) {}

        return mapOf(
            "batteryLevel" to batteryLevel,
            "isCharging" to isCharging,
            "isPowerSaveMode" to isPowerSaveMode,
            "thermalStatus" to thermalStatus,
            "isMeteredNetwork" to isMetered,
            "hasValidatedInternet" to hasValidatedInternet,
        )
    }

    private fun hasValidatedCapabilities(caps: NetworkCapabilities?): Boolean {
        if (caps == null) return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    }

    private fun currentValidatedInternet(): Boolean {
        return try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager ?: return false
            val active = cm.activeNetwork ?: return false
            hasValidatedCapabilities(cm.getNetworkCapabilities(active))
        } catch (_: Throwable) {
            false
        }
    }

    private fun registerConnectivityCallback(events: EventChannel.EventSink?) {
        unregisterConnectivityCallback()
        events?.success(currentValidatedInternet())
        if (events == null) return
        val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
            as? ConnectivityManager ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                mainHandler.post {
                    try {
                        events.success(currentValidatedInternet())
                    } catch (_: Throwable) {}
                }
            }

            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                mainHandler.post {
                    try {
                        events.success(hasValidatedCapabilities(networkCapabilities))
                    } catch (_: Throwable) {}
                }
            }

            override fun onLost(network: Network) {
                mainHandler.post {
                    try {
                        events.success(currentValidatedInternet())
                    } catch (_: Throwable) {}
                }
            }
        }
        connectivityCallback = callback
        try {
            cm.registerDefaultNetworkCallback(callback)
        } catch (_: Throwable) {
            connectivityCallback = null
        }
    }

    private fun unregisterConnectivityCallback() {
        val cb = connectivityCallback ?: return
        connectivityCallback = null
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager
            cm?.unregisterNetworkCallback(cb)
        } catch (_: Throwable) {}
    }

    private fun computeNetworkSignature(): String? {
        return try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager ?: return null
            val active = cm.activeNetwork ?: return null
            val caps = cm.getNetworkCapabilities(active) ?: return null
            val link = cm.getLinkProperties(active)
            val raw = buildString {
                when {
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> {
                        val tm = applicationContext.getSystemService(Context.TELEPHONY_SERVICE)
                            as? TelephonyManager
                        val op = tm?.networkOperator?.trim().orEmpty()
                        append("cell:")
                        append(if (op.isNotEmpty()) op else "unknown")
                        append(':')
                        append(link?.interfaceName ?: "")
                    }
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> {
                        append("wifi:")
                        append(link?.interfaceName ?: "")
                        append('|')
                        append(link?.domains ?: "")
                    }
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> {
                        append("eth:")
                        append(link?.interfaceName ?: "")
                    }
                    else -> {
                        append("other:")
                        append(link?.interfaceName ?: "")
                    }
                }
                val dns = link?.dnsServers
                    ?.mapNotNull { it.hostAddress }
                    ?.sorted()
                    ?.joinToString(",")
                    .orEmpty()
                val routes = link?.routes
                    ?.mapNotNull { it.gateway?.hostAddress }
                    ?.sorted()
                    ?.joinToString(",")
                    .orEmpty()
                append("|dns=").append(dns)
                append("|gw=").append(routes)
            }
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(raw.toByteArray(Charsets.UTF_8))
            digest.take(12).joinToString("") { "%02x".format(it) }
        } catch (_: Throwable) {
            null
        }
    }

    private fun inspectAudioOutputCapabilities(onDone: (Map<String, Any?>) -> Unit) {
        try {
            val audioManager = applicationContext.getSystemService(Context.AUDIO_SERVICE)
                as? AudioManager
            if (audioManager == null) {
                onDone(mapOf("supportsLossless" to false, "routeKind" to "unknown"))
                return
            }
            val outputs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            var usbName: String? = null
            var hdmiName: String? = null
            var dockName: String? = null
            var wiredName: String? = null
            var btDevice: AudioDeviceInfo? = null

            for (dev in outputs) {
                if (!dev.isSink) continue
                when (dev.type) {
                    AudioDeviceInfo.TYPE_USB_DEVICE,
                    AudioDeviceInfo.TYPE_USB_HEADSET,
                    AudioDeviceInfo.TYPE_USB_ACCESSORY -> {
                        if (usbName == null) usbName = dev.productName?.toString()
                    }
                    AudioDeviceInfo.TYPE_HDMI,
                    AudioDeviceInfo.TYPE_HDMI_ARC,
                    AudioDeviceInfo.TYPE_HDMI_EARC -> {
                        if (hdmiName == null) hdmiName = dev.productName?.toString()
                    }
                    AudioDeviceInfo.TYPE_DOCK,
                    AudioDeviceInfo.TYPE_DOCK_ANALOG -> {
                        if (dockName == null) dockName = dev.productName?.toString()
                    }
                    AudioDeviceInfo.TYPE_WIRED_HEADSET,
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                    AudioDeviceInfo.TYPE_LINE_ANALOG,
                    AudioDeviceInfo.TYPE_LINE_DIGITAL -> {
                        if (wiredName == null) wiredName = dev.productName?.toString()
                    }
                    AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                    AudioDeviceInfo.TYPE_BLE_HEADSET,
                    AudioDeviceInfo.TYPE_BLE_SPEAKER -> {
                        if (btDevice == null) btDevice = dev
                    }
                }
            }

            if (usbName != null) {
                onDone(mapOf(
                    "supportsLossless" to true,
                    "routeKind" to "usb",
                    "codecName" to "USB DAC",
                    "deviceName" to usbName,
                ))
                return
            }
            if (wiredName != null) {
                onDone(mapOf(
                    "supportsLossless" to true,
                    "routeKind" to "wired",
                    "codecName" to "Wired Audio",
                    "deviceName" to wiredName,
                ))
                return
            }
            if (hdmiName != null) {
                onDone(mapOf(
                    "supportsLossless" to true,
                    "routeKind" to "hdmi",
                    "codecName" to "HDMI",
                    "deviceName" to hdmiName,
                ))
                return
            }
            if (dockName != null) {
                onDone(mapOf(
                    "supportsLossless" to true,
                    "routeKind" to "dock",
                    "codecName" to "Dock",
                    "deviceName" to dockName,
                ))
                return
            }

            if (btDevice != null) {
                val maxRate = btDevice.sampleRates.maxOrNull() ?: 0
                val deviceLabel = btDevice.productName?.toString()
                probeBluetoothA2dpCodec { a2dpCodec, a2dpSampleRate ->
                    val effectiveRate = a2dpSampleRate ?: maxRate
                    val upper = (a2dpCodec ?: "").uppercase()
                    val isHighResCodec =
                        upper.contains("LDAC") ||
                            upper.contains("LHDC") ||
                            upper.contains("APTX_LOSSLESS") ||
                            upper.contains("APTX LOSSLESS") ||
                            upper.contains("APTX_ADAPTIVE") ||
                            upper.contains("SSC") && effectiveRate >= 88200 ||
                            effectiveRate >= 88200
                    onDone(mapOf(
                        "supportsLossless" to isHighResCodec,
                        "routeKind" to if (isHighResCodec) "bluetooth_hires" else "bluetooth_standard",
                        "codecName" to (a2dpCodec ?: if (effectiveRate >= 88200) "Hi-Res Wireless" else "Standard Bluetooth"),
                        "sampleRateHz" to effectiveRate,
                        "deviceName" to deviceLabel,
                    ))
                }
                return
            }

            onDone(mapOf(
                "supportsLossless" to false,
                "routeKind" to "speaker",
                "codecName" to "Device Speaker",
            ))
        } catch (_: Throwable) {
            onDone(mapOf("supportsLossless" to false, "routeKind" to "unknown"))
        }
    }

    @Suppress("DEPRECATION")
    private fun probeBluetoothA2dpCodec(onResult: (String?, Int?) -> Unit) {
        try {
            val bm = applicationContext.getSystemService(Context.BLUETOOTH_SERVICE)
                as? BluetoothManager
            val adapter: BluetoothAdapter? = bm?.adapter
            if (adapter == null || !adapter.isEnabled) {
                onResult(null, null)
                return
            }
            var delivered = false
            val ok = adapter.getProfileProxy(
                applicationContext,
                object : BluetoothProfile.ServiceListener {
                    override fun onServiceConnected(profile: Int, proxy: BluetoothProfile?) {
                        var codecName: String? = null
                        var sampleRateHz: Int? = null
                        try {
                            if (proxy != null) {
                                val devices = proxy.connectedDevices
                                val active = devices.firstOrNull()
                                val getStatus = proxy.javaClass.getMethod(
                                    "getCodecStatus",
                                    Class.forName("android.bluetooth.BluetoothDevice"),
                                )
                                val status = getStatus.invoke(proxy, active)
                                val cfg = status?.javaClass?.getMethod("getCodecConfig")?.invoke(status)
                                if (cfg != null) {
                                    val codecType = (cfg.javaClass.getMethod("getCodecType").invoke(cfg) as? Int) ?: -1
                                    val srBits = (cfg.javaClass.getMethod("getSampleRate").invoke(cfg) as? Int) ?: 0
                                    codecName = mapA2dpCodecTypeName(codecType, cfg.toString())
                                    sampleRateHz = mapA2dpSampleRate(srBits)
                                }
                            }
                        } catch (_: Throwable) {
                        } finally {
                            try {
                                adapter.closeProfileProxy(profile, proxy)
                            } catch (_: Throwable) {}
                            if (!delivered) {
                                delivered = true
                                onResult(codecName, sampleRateHz)
                            }
                        }
                    }

                    override fun onServiceDisconnected(profile: Int) {
                        if (!delivered) {
                            delivered = true
                            onResult(null, null)
                        }
                    }
                },
                BluetoothProfile.A2DP,
            )
            if (!ok && !delivered) {
                delivered = true
                onResult(null, null)
            }
        } catch (_: Throwable) {
            onResult(null, null)
        }
    }

    private fun mapA2dpCodecTypeName(codecType: Int, rawConfig: String): String? {
        return when (codecType) {
            0 -> "SBC"
            1 -> "AAC"
            2 -> "aptX"
            3 -> "aptX HD"
            4 -> "LDAC"
            5 -> "LC3"
            else -> {
                val upper = rawConfig.uppercase()
                when {
                    upper.contains("LDAC") -> "LDAC"
                    upper.contains("LHDC") -> "LHDC"
                    upper.contains("LOSSLESS") -> "aptX Lossless"
                    upper.contains("SSC") -> "SSC"
                    else -> null
                }
            }
        }
    }

    private fun mapA2dpSampleRate(rateBits: Int): Int? {
        return when {
            (rateBits and (1 shl 4)) != 0 -> 176400
            (rateBits and (1 shl 5)) != 0 -> 192000
            (rateBits and (1 shl 2)) != 0 -> 88200
            (rateBits and (1 shl 3)) != 0 -> 96000
            (rateBits and (1 shl 1)) != 0 -> 48000
            (rateBits and (1 shl 0)) != 0 -> 44100
            else -> null
        }
    }
}
