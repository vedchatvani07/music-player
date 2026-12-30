package com.melo.mobile

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.audiofx.DynamicsProcessing
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap

/**
 * Real-time Android audio output ("Hearing Source") routing detector using
 * `AudioDeviceCallback` and hardware-accelerated per-session
 * `DynamicsProcessing` (API 28+) Sound Profiles (5-band EQ, optional gentle
 * MBC road-noise compressor, and -0.5 dB soft brickwall limiter).
 */
class AudioOutputProfilePlugin(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val audioManager: AudioManager? =
        context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    private var eventSink: EventChannel.EventSink? = null
    private var deviceCallback: AudioDeviceCallback? = null
    private var activeProfile: Map<String, Any?>? = null
    private val sessions = ConcurrentHashMap<Int, Any>() // DynamicsProcessing on API 28+

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getCurrentOutput" -> result.success(detectCurrentOutput())
                    "attachAudioSession" -> {
                        val sessionId = call.argument<Number>("sessionId")?.toInt() ?: 0
                        if (sessionId > 0) {
                            attachSession(sessionId)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                    "detachAudioSession" -> {
                        val sessionId = call.argument<Number>("sessionId")?.toInt() ?: 0
                        detachSession(sessionId)
                        result.success(true)
                    }
                    "applySoundProfile" -> {
                        @Suppress("UNCHECKED_CAST")
                        val map = call.arguments as? Map<String, Any?>
                        activeProfile = map
                        applyToAllSessions(map)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    registerCallback()
                    emitCurrentOutput()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterCallback()
                    eventSink = null
                }
            })
    }

    fun release() {
        unregisterCallback()
        eventSink = null
        for ((id, fx) in sessions) {
            releaseEffect(fx)
            sessions.remove(id)
        }
    }

    private fun registerCallback() {
        val am = audioManager ?: return
        if (deviceCallback != null) return
        val cb = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                emitCurrentOutput()
            }

            override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                emitCurrentOutput()
            }
        }
        deviceCallback = cb
        try {
            am.registerAudioDeviceCallback(cb, mainHandler)
        } catch (_: Throwable) {
            deviceCallback = null
        }
    }

    private fun unregisterCallback() {
        val cb = deviceCallback ?: return
        deviceCallback = null
        try {
            audioManager?.unregisterAudioDeviceCallback(cb)
        } catch (_: Throwable) {}
    }

    private fun emitCurrentOutput() {
        val snapshot = detectCurrentOutput()
        mainHandler.post {
            try {
                eventSink?.success(snapshot)
            } catch (_: Throwable) {}
        }
    }

    /**
     * Deterministic priority:
     * `hearingAid` > `usbDac` > `wired` > `bluetooth` > `speaker`
     */
    private fun detectCurrentOutput(): Map<String, Any?> {
        return try {
            val am = audioManager ?: return fallbackSpeaker()
            val outputs = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            var hearingAid: AudioDeviceInfo? = null
            var usbDac: AudioDeviceInfo? = null
            var wired: AudioDeviceInfo? = null
            var bt: AudioDeviceInfo? = null

            for (dev in outputs) {
                if (!dev.isSink) continue
                val t = dev.type
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                    t == AudioDeviceInfo.TYPE_HEARING_AID
                ) {
                    if (hearingAid == null) hearingAid = dev
                    continue
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    (t == AudioDeviceInfo.TYPE_BLE_BROADCAST)
                ) {
                    if (hearingAid == null) hearingAid = dev
                    continue
                }
                when (t) {
                    AudioDeviceInfo.TYPE_USB_HEADSET,
                    AudioDeviceInfo.TYPE_USB_DEVICE,
                    AudioDeviceInfo.TYPE_LINE_DIGITAL -> {
                        if (usbDac == null) usbDac = dev
                    }
                    AudioDeviceInfo.TYPE_WIRED_HEADSET,
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                    AudioDeviceInfo.TYPE_LINE_ANALOG -> {
                        if (wired == null) wired = dev
                    }
                    AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> {
                        if (bt == null) bt = dev
                    }
                    else -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            (t == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                                t == AudioDeviceInfo.TYPE_BLE_SPEAKER)
                        ) {
                            if (bt == null) bt = dev
                        }
                    }
                }
            }

            fun safeName(dev: AudioDeviceInfo?, fallback: String): String {
                val raw = try {
                    dev?.productName?.toString()?.trim().orEmpty()
                } catch (_: Throwable) {
                    ""
                }
                return if (raw.isNotEmpty()) raw else fallback
            }

            fun keyFor(type: String, name: String): String {
                val clean = name.lowercase().replace(Regex("[^a-z0-9]+"), "_").trim('_')
                return "$type:${if (clean.isEmpty()) "default" else clean}"
            }

            when {
                hearingAid != null -> {
                    val name = safeName(hearingAid, "Hearing Aid")
                    mapOf(
                        "outputType" to "hearingAid",
                        "deviceKey" to keyFor("hearingAid", name),
                        "deviceName" to name,
                        "isBluetooth" to true,
                        "supportsHighSampleRate" to false,
                    )
                }
                usbDac != null -> {
                    val name = safeName(usbDac, "USB DAC")
                    val maxRate = try { usbDac.sampleRates.maxOrNull() ?: 0 } catch (_: Throwable) { 0 }
                    mapOf(
                        "outputType" to "usbDac",
                        "deviceKey" to keyFor("usbDac", name),
                        "deviceName" to name,
                        "isBluetooth" to false,
                        "supportsHighSampleRate" to (maxRate >= 48000 || maxRate == 0),
                    )
                }
                wired != null -> {
                    val name = safeName(wired, "Wired Headphones")
                    mapOf(
                        "outputType" to "wired",
                        "deviceKey" to keyFor("wired", name),
                        "deviceName" to name,
                        "isBluetooth" to false,
                        "supportsHighSampleRate" to true,
                    )
                }
                bt != null -> {
                    val name = safeName(bt, "Bluetooth Audio")
                    val maxRate = try { bt.sampleRates.maxOrNull() ?: 0 } catch (_: Throwable) { 0 }
                    mapOf(
                        "outputType" to "bluetooth",
                        "deviceKey" to keyFor("bluetooth", name),
                        "deviceName" to name,
                        "isBluetooth" to true,
                        "supportsHighSampleRate" to (maxRate >= 88200),
                    )
                }
                else -> fallbackSpeaker()
            }
        } catch (_: Throwable) {
            fallbackSpeaker()
        }
    }

    private fun fallbackSpeaker(): Map<String, Any?> = mapOf(
        "outputType" to "speaker",
        "deviceKey" to "speaker:builtin",
        "deviceName" to "Phone Speaker",
        "isBluetooth" to false,
        "supportsHighSampleRate" to false,
    )

    private fun attachSession(sessionId: Int) {
        if (sessionId <= 0) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        if (!sessions.containsKey(sessionId)) {
            try {
                val cfg = DynamicsProcessing.Config.Builder(
                    DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
                    2,
                    true, 5, // preEq (5 bands)
                    true, 1, // mbc (1 wideband road-noise stage)
                    false, 0, // postEq unused
                    true, // limiter enabled
                ).build()
                val dp = DynamicsProcessing(0, sessionId, cfg)
                sessions[sessionId] = dp
            } catch (_: Throwable) {
                return
            }
        }
        applyToSession(sessions[sessionId], activeProfile)
    }

    private fun detachSession(sessionId: Int) {
        val fx = sessions.remove(sessionId) ?: return
        releaseEffect(fx)
    }

    private fun applyToAllSessions(profile: Map<String, Any?>?) {
        for (fx in sessions.values) {
            applyToSession(fx, profile)
        }
    }

    private fun applyToSession(effect: Any?, profile: Map<String, Any?>?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        val dp = effect as? DynamicsProcessing ?: return
        try {
            val bypass = (profile?.get("bypass") as? Boolean) ?: true
            if (bypass) {
                dp.enabled = false
                return
            }

            val rawGains = (profile?.get("bandGainsDb") as? List<*>)
                ?.mapNotNull { (it as? Number)?.toFloat() }
                ?: listOf(0f, 0f, 0f, 0f, 0f)
            val freqs = floatArrayOf(60f, 230f, 910f, 3600f, 12000f)

            val preEq = DynamicsProcessing.Eq(true, true, 5)
            for (i in 0 until 5) {
                val gain = (rawGains.getOrNull(i) ?: 0f).coerceIn(-8.0f, 8.0f)
                val band = DynamicsProcessing.EqBand(true, freqs[i], gain)
                preEq.setBand(i, band)
            }
            dp.setPreEqAllChannelsTo(preEq)

            val enableMbc = (profile?.get("enableMbc") as? Boolean) ?: false
            val mbc = DynamicsProcessing.Mbc(true, enableMbc, 1)
            val mbcBand = DynamicsProcessing.MbcBand(
                enableMbc,
                20000f,
                10f,
                80f,
                if (enableMbc) 1.8f else 1.0f,
                -22f,
                6f,
                -45f,
                2.0f,
                0f,
                if (enableMbc) 1.5f else 0f,
            )
            mbc.setBand(0, mbcBand)
            dp.setMbcAllChannelsTo(mbc)

            val limiter = DynamicsProcessing.Limiter(
                true,
                true,
                0,
                1.0f,
                60.0f,
                10.0f,
                -0.5f,
                0.0f,
            )
            dp.setLimiterAllChannelsTo(limiter)
            dp.enabled = true
        } catch (_: Throwable) {
            try {
                dp.enabled = false
            } catch (_: Throwable) {}
        }
    }

    private fun releaseEffect(fx: Any) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && fx is DynamicsProcessing) {
            try {
                fx.enabled = false
                fx.release()
            } catch (_: Throwable) {}
        }
    }

    companion object {
        const val METHOD_CHANNEL = "com.melo.mobile/audio_output"
        const val EVENT_CHANNEL = "com.melo.mobile/audio_output_events"
    }
}
