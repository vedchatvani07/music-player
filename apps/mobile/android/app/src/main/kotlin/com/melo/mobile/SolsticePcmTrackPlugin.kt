package com.melo.mobile

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Handler
import android.os.HandlerThread
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Lightweight Kotlin AudioTrack PCM streaming sink for Solstice 3-band EQ
 * bass-swap transitions. Attaches directly to the active ExoPlayer
 * `audioSessionId` so hardware `DynamicsProcessing` Sound Profiles apply
 * identically across normal playback and transitions.
 */
class SolsticePcmTrackPlugin {
    private var audioTrack: AudioTrack? = null
    private var workerThread: HandlerThread? = null
    private var workerHandler: Handler? = null
    private val lock = Any()
    @Volatile private var released = true

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val sampleRate = (call.argument<Number>("sampleRate")?.toInt()) ?: 44100
                        val channelCount = (call.argument<Number>("channelCount")?.toInt()) ?: 2
                        val sessionId = (call.argument<Number>("audioSessionId")?.toInt())
                            ?: AudioManager.AUDIO_SESSION_ID_GENERATE
                        val initialGain = (call.argument<Number>("initialGain")?.toFloat()) ?: 1.0f
                        val ok = startTrack(sampleRate, channelCount, sessionId, initialGain)
                        result.success(ok)
                    }
                    "writeChunk" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null || bytes.isEmpty() || released) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val handler = workerHandler
                        if (handler == null) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        handler.post {
                            synchronized(lock) {
                                val track = audioTrack
                                if (!released && track != null && track.playState == AudioTrack.PLAYSTATE_PLAYING) {
                                    try {
                                        track.write(bytes, 0, bytes.size)
                                    } catch (_: Throwable) {}
                                }
                            }
                        }
                        result.success(true)
                    }
                    "setGain" -> {
                        val gain = ((call.argument<Number>("gain")?.toFloat()) ?: 1.0f)
                            .coerceIn(0.0f, 1.0f)
                        synchronized(lock) {
                            try {
                                audioTrack?.setVolume(gain)
                            } catch (_: Throwable) {}
                        }
                        result.success(true)
                    }
                    "pause" -> {
                        synchronized(lock) {
                            try {
                                audioTrack?.pause()
                            } catch (_: Throwable) {}
                        }
                        result.success(true)
                    }
                    "resume" -> {
                        synchronized(lock) {
                            try {
                                audioTrack?.play()
                            } catch (_: Throwable) {}
                        }
                        result.success(true)
                    }
                    "stopAndRelease" -> {
                        stopAndRelease()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun startTrack(
        sampleRate: Int,
        channelCount: Int,
        audioSessionId: Int,
        initialGain: Float,
    ): Boolean {
        stopAndRelease()
        return synchronized(lock) {
            try {
                val safeRate = sampleRate.coerceIn(16000, 96000)
                val channelMask = if (channelCount <= 1) {
                    AudioFormat.CHANNEL_OUT_MONO
                } else {
                    AudioFormat.CHANNEL_OUT_STEREO
                }
                val minBuf = AudioTrack.getMinBufferSize(
                    safeRate,
                    channelMask,
                    AudioFormat.ENCODING_PCM_16BIT,
                )
                val bufBytes = maxOf(minBuf * 2, 16384)
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
                val format = AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(safeRate)
                    .setChannelMask(channelMask)
                    .build()

                val safeSessionId = if (audioSessionId > 0) {
                    audioSessionId
                } else {
                    AudioManager.AUDIO_SESSION_ID_GENERATE
                }

                val track = AudioTrack.Builder()
                    .setAudioAttributes(attrs)
                    .setAudioFormat(format)
                    .setBufferSizeInBytes(bufBytes)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .setSessionId(safeSessionId)
                    .build()

                track.setVolume(initialGain.coerceIn(0.0f, 1.0f))
                track.play()

                val thread = HandlerThread("MeloSolsticePcmTrack").apply { start() }
                workerThread = thread
                workerHandler = Handler(thread.looper)
                audioTrack = track
                released = false
                true
            } catch (_: Throwable) {
                released = true
                false
            }
        }
    }

    fun stopAndRelease() {
        synchronized(lock) {
            released = true
            val track = audioTrack
            audioTrack = null
            if (track != null) {
                try {
                    track.pause()
                } catch (_: Throwable) {}
                try {
                    track.flush()
                } catch (_: Throwable) {}
                try {
                    track.release()
                } catch (_: Throwable) {}
            }
            val thread = workerThread
            workerThread = null
            workerHandler = null
            try {
                thread?.quitSafely()
            } catch (_: Throwable) {}
        }
    }

    fun release() {
        stopAndRelease()
    }

    companion object {
        const val CHANNEL_NAME = "com.melo.mobile/solstice_pcm_track"
    }
}
