package com.melo.mobile

import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Lightweight native bridge monitoring Android call / VoIP communication mode
 * (cellular calls, WhatsApp, Telegram, Meet, etc.) via AudioManager.mode
 * WITHOUT requiring READ_PHONE_STATE runtime permission popups.
 */
class AudioCallStatePlugin(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val audioManager: AudioManager? =
        context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    private var eventSink: EventChannel.EventSink? = null
    private var modeChangedListener: Any? = null
    private var pollRunnable: Runnable? = null
    private var lastEmittedActive: Boolean? = null
    private var registered = false

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isCallOrCommunicationActive" -> result.success(isCallActiveNow())
                    "hasExternalAudioOutput" -> result.success(hasExternalAudioOutputNow())
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    startListening()
                    emitIfChanged(force = true)
                }

                override fun onCancel(arguments: Any?) {
                    stopListening()
                    eventSink = null
                }
            })
    }

    fun release() {
        stopListening()
        eventSink = null
    }

    private fun isCallMode(mode: Int): Boolean {
        if (mode == AudioManager.MODE_IN_CALL ||
            mode == AudioManager.MODE_IN_COMMUNICATION ||
            mode == AudioManager.MODE_RINGTONE
        ) {
            return true
        }
        // MODE_CALL_SCREENING = 4 (API 30+)
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            mode == AudioManager.MODE_CALL_SCREENING
    }

    private fun isCallActiveNow(): Boolean {
        return try {
            val am = audioManager ?: return false
            isCallMode(am.mode)
        } catch (_: Throwable) {
            false
        }
    }

    private fun hasExternalAudioOutputNow(): Boolean {
        return try {
            val am = audioManager ?: return false
            val outputs = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            outputs.any { dev ->
                dev.isSink && when (dev.type) {
                    AudioDeviceInfo.TYPE_WIRED_HEADSET,
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                    AudioDeviceInfo.TYPE_USB_DEVICE,
                    AudioDeviceInfo.TYPE_USB_HEADSET,
                    AudioDeviceInfo.TYPE_USB_ACCESSORY,
                    AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                    AudioDeviceInfo.TYPE_BLE_HEADSET,
                    AudioDeviceInfo.TYPE_BLE_SPEAKER,
                    AudioDeviceInfo.TYPE_LINE_ANALOG,
                    AudioDeviceInfo.TYPE_LINE_DIGITAL,
                    AudioDeviceInfo.TYPE_HDMI,
                    AudioDeviceInfo.TYPE_HDMI_ARC,
                    AudioDeviceInfo.TYPE_HDMI_EARC,
                    AudioDeviceInfo.TYPE_DOCK,
                    AudioDeviceInfo.TYPE_DOCK_ANALOG -> true
                    else -> false
                }
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun emitIfChanged(force: Boolean = false) {
        val active = isCallActiveNow()
        if (!force && lastEmittedActive == active) return
        lastEmittedActive = active
        mainHandler.post {
            try {
                eventSink?.success(active)
            } catch (_: Throwable) {}
        }
    }

    private fun startListening() {
        if (registered) return
        val am = audioManager ?: return
        registered = true

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val listener = AudioManager.OnModeChangedListener { mode ->
                val active = isCallMode(mode)
                if (lastEmittedActive != active) {
                    lastEmittedActive = active
                    mainHandler.post {
                        try {
                            eventSink?.success(active)
                        } catch (_: Throwable) {}
                    }
                }
            }
            modeChangedListener = listener
            try {
                am.addOnModeChangedListener(callbackExecutor, listener)
            } catch (_: Throwable) {
                startLegacyPolling()
            }
        } else {
            startLegacyPolling()
        }
    }

    private fun startLegacyPolling() {
        if (pollRunnable != null) return
        val runnable = object : Runnable {
            override fun run() {
                if (!registered) return
                emitIfChanged(force = false)
                mainHandler.postDelayed(this, 800L)
            }
        }
        pollRunnable = runnable
        mainHandler.postDelayed(runnable, 800L)
    }

    private fun stopListening() {
        if (!registered) return
        registered = false
        pollRunnable?.let { mainHandler.removeCallbacks(it) }
        pollRunnable = null

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val listener = modeChangedListener as? AudioManager.OnModeChangedListener
            if (listener != null) {
                try {
                    audioManager?.removeOnModeChangedListener(listener)
                } catch (_: Throwable) {}
            }
        }
        modeChangedListener = null
        lastEmittedActive = null
    }

    companion object {
        const val METHOD_CHANNEL = "com.melo.mobile/call_state"
        const val EVENT_CHANNEL = "com.melo.mobile/call_state_events"
        private val callbackExecutor = Executors.newSingleThreadExecutor()
    }
}
