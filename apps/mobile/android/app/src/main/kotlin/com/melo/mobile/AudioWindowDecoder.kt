package com.melo.mobile

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.Process
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min

/**
 * Clean-room native Android offline PCM window decoder backed by [MediaExtractor]
 * and [MediaCodec]. Runs strictly serialized on a single background-priority thread,
 * opens files via [FileInputStream] descriptor (for reliable WebM/Opus EBML demux),
 * and decodes only the requested window (~34s max) into resampled mono Float32 bytes.
 */
class AudioWindowDecoder(private val appContext: Context) {

    private val worker: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "melo-solstice-dec").apply {
            isDaemon = true
            priority = Thread.NORM_PRIORITY - 2
        }
    }
    private val mainHandler = Handler(Looper.getMainLooper())

    fun decodeWindowAsync(
        filePath: String,
        startMs: Long,
        durationMs: Long,
        targetSampleRate: Int,
        result: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        val timeoutRunnable = Runnable {
            if (replied.compareAndSet(false, true)) {
                result.error("DECODE_TIMEOUT", "Audio window decode exceeded 12s limit", null)
            }
        }

        fun finishSuccess(payload: Map<String, Any>) {
            mainHandler.removeCallbacks(timeoutRunnable)
            if (replied.compareAndSet(false, true)) {
                mainHandler.post { result.success(payload) }
            }
        }

        fun finishError(code: String, message: String) {
            mainHandler.removeCallbacks(timeoutRunnable)
            if (replied.compareAndSet(false, true)) {
                mainHandler.post { result.error(code, message, null) }
            }
        }

        val clampedStartMs = max(0L, startMs)
        val clampedDurationMs = durationMs.coerceIn(250L, MAX_WINDOW_MS)
        val safeTargetRate = targetSampleRate.coerceIn(8_000, 48_000)

        // Schedule timeout on mainHandler so a busy decode thread never starves timeout firing.
        mainHandler.postDelayed(timeoutRunnable, DECODE_TIMEOUT_MS)

        worker.execute {
            try {
                Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            } catch (_: Throwable) {}

            if (replied.get()) {
                return@execute
            }

            try {
                val decoded = decodeInternal(
                    rawPath = filePath,
                    startMs = clampedStartMs,
                    durationMs = clampedDurationMs,
                    targetSampleRate = safeTargetRate,
                    isCancelled = { replied.get() },
                )
                if (decoded == null) {
                    finishError("DECODE_FAILED", "Unable to decode audio window")
                } else {
                    finishSuccess(decoded)
                }
            } catch (t: Throwable) {
                finishError("DECODE_ERROR", t.message ?: "Audio window decode failure")
            }
        }
    }

    fun release() {
        mainHandler.removeCallbacksAndMessages(null)
        try {
            worker.shutdownNow()
        } catch (_: Throwable) {}
    }

    private fun decodeInternal(
        rawPath: String,
        startMs: Long,
        durationMs: Long,
        targetSampleRate: Int,
        isCancelled: () -> Boolean,
    ): Map<String, Any>? {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty()) return null

        var tempLoopbackFile: File? = null
        var fis: FileInputStream? = null
        var extractor: MediaExtractor? = null
        var codec: MediaCodec? = null

        try {
            extractor = MediaExtractor()
            val resolvedSource = prepareSourcePath(trimmed) ?: return null

            val localFile: File = if (resolvedSource.isLoopbackHttp) {
                tempLoopbackFile = copyLoopbackToTempFile(resolvedSource.path, isCancelled)
                tempLoopbackFile ?: return null
            } else {
                File(resolvedSource.path)
            }
            if (!localFile.exists() || !localFile.isFile || localFile.length() <= 0L) {
                return null
            }

            // Open via file descriptor with explicit byte length so WebM-wrapped
            // `.opus` (EBML 0x1A 0x45 0xDF 0xA3) always demuxes reliably.
            fis = FileInputStream(localFile)
            extractor.setDataSource(fis.fd, 0L, localFile.length())

            var audioTrackIdx = -1
            var inputFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrackIdx = i
                    inputFormat = fmt
                    break
                }
            }
            if (audioTrackIdx < 0 || inputFormat == null) return null

            extractor.selectTrack(audioTrackIdx)
            val mime = inputFormat.getString(MediaFormat.KEY_MIME) ?: return null
            var srcSampleRate = if (inputFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                inputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            } else {
                targetSampleRate
            }
            var srcChannels = if (inputFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                inputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            } else {
                2
            }
            var pcmEncoding = AudioFormat.ENCODING_PCM_16BIT

            val fileDurationUs = if (inputFormat.containsKey(MediaFormat.KEY_DURATION)) {
                inputFormat.getLong(MediaFormat.KEY_DURATION)
            } else {
                -1L
            }
            var startUs = startMs * 1_000L
            var endUs = (startMs + durationMs) * 1_000L
            if (fileDurationUs > 0L && endUs > fileDurationUs) {
                endUs = fileDurationUs
                startUs = max(0L, endUs - durationMs * 1_000L)
            }
            val effectiveWindowUs = max(1_000L, endUs - startUs)
            val effectiveDurationMs = (effectiveWindowUs / 1_000L).coerceAtLeast(1L)
            if (startUs > 0L) {
                extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }

            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(inputFormat, null, null, 0)
            codec.start()

            var maxDesiredTotal = max(1, ((effectiveDurationMs / 1000.0) * srcSampleRate).toInt())
            var monoAccumulator = FloatArray(maxDesiredTotal + srcSampleRate)
            var monoCount = 0

            val bufferInfo = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false

            val deadlineNs = System.nanoTime() + DECODE_TIMEOUT_MS * 1_000_000L
            while (!outputDone && !isCancelled() && System.nanoTime() < deadlineNs) {
                var madeProgress = false

                // Feed up to 4 input buffers per cycle with non-blocking dequeue.
                var fedThisCycle = 0
                while (!inputDone && fedThisCycle < 4 && !isCancelled()) {
                    val inIdx = codec.dequeueInputBuffer(0L)
                    if (inIdx < 0) break
                    madeProgress = true
                    fedThisCycle++
                    val pts = extractor.sampleTime
                    if (pts < 0L || pts >= endUs) {
                        codec.queueInputBuffer(
                            inIdx,
                            0,
                            0,
                            0L,
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                        )
                        inputDone = true
                    } else {
                        val inBuf = codec.getInputBuffer(inIdx)
                        val sampleSize = if (inBuf != null) extractor.readSampleData(inBuf, 0) else -1
                        if (sampleSize < 0) {
                            codec.queueInputBuffer(
                                inIdx,
                                0,
                                0,
                                0L,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(inIdx, 0, sampleSize, pts, 0)
                            extractor.advance()
                        }
                    }
                }

                // Drain ALL currently available output buffers (0L while feeding, 2_000L once EOS queued).
                var drainTimeoutUs = if (inputDone) 2_000L else 0L
                while (!outputDone && !isCancelled() && System.nanoTime() < deadlineNs) {
                    val outIdx = codec.dequeueOutputBuffer(bufferInfo, drainTimeoutUs)
                    drainTimeoutUs = 0L
                    when {
                        outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> break
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            madeProgress = true
                            val outFmt = codec.outputFormat
                            if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                                srcSampleRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                                maxDesiredTotal = max(1, ((effectiveDurationMs / 1000.0) * srcSampleRate).toInt())
                            }
                            if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                                srcChannels = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            }
                            if (outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                            }
                        }
                        outIdx >= 0 -> {
                            madeProgress = true
                            val outBuf = codec.getOutputBuffer(outIdx)
                            if (outBuf != null && bufferInfo.size > 0) {
                                val pts = bufferInfo.presentationTimeUs
                                if (pts >= startUs - 50_000L && pts <= endUs + 100_000L) {
                                    outBuf.position(bufferInfo.offset)
                                    outBuf.limit(bufferInfo.offset + bufferInfo.size)
                                    val chunk = extractMonoChunk(
                                        buffer = outBuf,
                                        channels = max(1, srcChannels),
                                        pcmEncoding = pcmEncoding,
                                    )
                                    val frameDurUs = (chunk.size * 1_000_000.0) / max(1, srcSampleRate)
                                    var skipLeadingFrames = 0
                                    if (pts < startUs && frameDurUs > 0) {
                                        skipLeadingFrames = (((startUs - pts) / 1_000_000.0) * srcSampleRate)
                                            .toInt()
                                            .coerceIn(0, chunk.size)
                                    }
                                    val remainingCap = max(0, maxDesiredTotal - monoCount)
                                    val usableEnd = min(chunk.size, skipLeadingFrames + remainingCap)
                                    val copyLen = max(0, usableEnd - skipLeadingFrames)
                                    if (copyLen > 0) {
                                        if (monoCount + copyLen > monoAccumulator.size) {
                                            val nextCap = max(monoAccumulator.size * 2, monoCount + copyLen)
                                            monoAccumulator = monoAccumulator.copyOf(nextCap)
                                        }
                                        System.arraycopy(
                                            chunk,
                                            skipLeadingFrames,
                                            monoAccumulator,
                                            monoCount,
                                            copyLen,
                                        )
                                        monoCount += copyLen
                                        if (monoCount >= maxDesiredTotal) {
                                            outputDone = true
                                        }
                                    }
                                }
                                if (pts >= endUs) {
                                    outputDone = true
                                }
                            }
                            codec.releaseOutputBuffer(outIdx, false)
                            if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                                outputDone = true
                            }
                        }
                        else -> break
                    }
                }

                // Wait briefly only when neither input nor output made progress.
                if (!madeProgress && !outputDone && !isCancelled() && System.nanoTime() < deadlineNs) {
                    val waitOutIdx = codec.dequeueOutputBuffer(bufferInfo, 1_500L)
                    if (waitOutIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val outFmt = codec.outputFormat
                        if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            srcSampleRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            maxDesiredTotal = max(1, ((effectiveDurationMs / 1000.0) * srcSampleRate).toInt())
                        }
                        if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            srcChannels = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                        if (outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                            pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        }
                    } else if (waitOutIdx >= 0) {
                        val outBuf = codec.getOutputBuffer(waitOutIdx)
                        if (outBuf != null && bufferInfo.size > 0) {
                            val pts = bufferInfo.presentationTimeUs
                            if (pts >= startUs - 50_000L && pts <= endUs + 100_000L) {
                                outBuf.position(bufferInfo.offset)
                                outBuf.limit(bufferInfo.offset + bufferInfo.size)
                                val chunk = extractMonoChunk(
                                    buffer = outBuf,
                                    channels = max(1, srcChannels),
                                    pcmEncoding = pcmEncoding,
                                )
                                val frameDurUs = (chunk.size * 1_000_000.0) / max(1, srcSampleRate)
                                var skipLeadingFrames = 0
                                if (pts < startUs && frameDurUs > 0) {
                                    skipLeadingFrames = (((startUs - pts) / 1_000_000.0) * srcSampleRate)
                                        .toInt()
                                        .coerceIn(0, chunk.size)
                                }
                                val remainingCap = max(0, maxDesiredTotal - monoCount)
                                val usableEnd = min(chunk.size, skipLeadingFrames + remainingCap)
                                val copyLen = max(0, usableEnd - skipLeadingFrames)
                                if (copyLen > 0) {
                                    if (monoCount + copyLen > monoAccumulator.size) {
                                        val nextCap = max(monoAccumulator.size * 2, monoCount + copyLen)
                                        monoAccumulator = monoAccumulator.copyOf(nextCap)
                                    }
                                    System.arraycopy(
                                        chunk,
                                        skipLeadingFrames,
                                        monoAccumulator,
                                        monoCount,
                                        copyLen,
                                    )
                                    monoCount += copyLen
                                    if (monoCount >= maxDesiredTotal) {
                                        outputDone = true
                                    }
                                }
                            }
                            if (pts >= endUs) {
                                outputDone = true
                            }
                        }
                        codec.releaseOutputBuffer(waitOutIdx, false)
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                    } else {
                        Thread.yield()
                    }
                }
            }

            if (isCancelled() || monoCount <= 0) return null

            val rawMono = monoAccumulator.copyOf(monoCount)
            val resampled = if (srcSampleRate == targetSampleRate) {
                rawMono
            } else {
                resampleLinear(rawMono, srcSampleRate, targetSampleRate)
            }

            val byteBuffer = ByteBuffer
                .allocate(resampled.size * 4)
                .order(ByteOrder.LITTLE_ENDIAN)
            for (sample in resampled) {
                byteBuffer.putFloat(sample)
            }

            val actualDurationMs = ((resampled.size * 1000L) / targetSampleRate).toInt()
            return hashMapOf(
                "bytes" to byteBuffer.array(),
                "sampleRate" to targetSampleRate,
                "durationMs" to actualDurationMs,
            )
        } finally {
            try {
                codec?.stop()
            } catch (_: Throwable) {}
            try {
                codec?.release()
            } catch (_: Throwable) {}
            try {
                extractor?.release()
            } catch (_: Throwable) {}
            try {
                fis?.close()
            } catch (_: Throwable) {}
            try {
                tempLoopbackFile?.delete()
            } catch (_: Throwable) {}
        }
    }

    private fun extractMonoChunk(
        buffer: ByteBuffer,
        channels: Int,
        pcmEncoding: Int,
    ): FloatArray {
        val dup = buffer.slice().order(ByteOrder.LITTLE_ENDIAN)
        if (pcmEncoding == AudioFormat.ENCODING_PCM_FLOAT) {
            val floatBuf = dup.asFloatBuffer()
            val totalFloats = floatBuf.remaining()
            val frames = totalFloats / channels
            val mono = FloatArray(frames)
            for (f in 0 until frames) {
                var sum = 0f
                for (c in 0 until channels) {
                    sum += floatBuf.get()
                }
                mono[f] = (sum / channels).coerceIn(-1f, 1f)
            }
            return mono
        }

        if (pcmEncoding == AudioFormat.ENCODING_PCM_8BIT) {
            val totalBytes = dup.remaining()
            val frames = totalBytes / channels
            val mono = FloatArray(frames)
            for (f in 0 until frames) {
                var sum = 0f
                for (c in 0 until channels) {
                    val sample = ((dup.get().toInt() and 0xFF) - 128) / 128.0f
                    sum += sample
                }
                mono[f] = (sum / channels).coerceIn(-1f, 1f)
            }
            return mono
        }

        val shortBuf = dup.asShortBuffer()
        val totalShorts = shortBuf.remaining()
        val frames = totalShorts / channels
        val mono = FloatArray(frames)
        for (f in 0 until frames) {
            var sum = 0f
            for (c in 0 until channels) {
                sum += shortBuf.get() / 32768.0f
            }
            mono[f] = (sum / channels).coerceIn(-1f, 1f)
        }
        return mono
    }

    private fun resampleLinear(
        input: FloatArray,
        srcRate: Int,
        dstRate: Int,
    ): FloatArray {
        if (input.isEmpty() || srcRate <= 0 || dstRate <= 0 || srcRate == dstRate) {
            return input
        }
        val ratio = srcRate.toDouble() / dstRate.toDouble()
        val outLen = max(1, (input.size / ratio).toInt())
        val out = FloatArray(outLen)
        val lastIdx = input.size - 1
        for (i in 0 until outLen) {
            val pos = i * ratio
            val idx0 = pos.toInt().coerceIn(0, lastIdx)
            val idx1 = min(lastIdx, idx0 + 1)
            val frac = (pos - idx0).toFloat()
            out[i] = input[idx0] * (1f - frac) + input[idx1] * frac
        }
        return out
    }

    private data class ResolvedDecoderSource(
        val path: String,
        val isLoopbackHttp: Boolean,
    )

    private fun prepareSourcePath(raw: String): ResolvedDecoderSource? {
        if (raw.startsWith("file://")) {
            val localPath = Uri.parse(raw).path ?: return null
            val f = File(localPath)
            return if (f.exists() && f.isFile) ResolvedDecoderSource(f.absolutePath, false) else null
        }
        if (raw.startsWith("http://127.0.0.1") || raw.startsWith("http://localhost")) {
            return ResolvedDecoderSource(raw, true)
        }
        if (raw.startsWith("http://") || raw.startsWith("https://")) {
            // Strictly offline: never decode remote network URLs in Solstice decoder.
            return null
        }
        val f = File(raw)
        return if (f.exists() && f.isFile) ResolvedDecoderSource(f.absolutePath, false) else null
    }

    private fun copyLoopbackToTempFile(urlStr: String, isCancelled: () -> Boolean): File? {
        var conn: HttpURLConnection? = null
        var tempFile: File? = null
        return try {
            val url = URL(urlStr)
            conn = (url.openConnection() as HttpURLConnection).apply {
                connectTimeout = 3_000
                readTimeout = 10_000
                requestMethod = "GET"
            }
            if (conn.responseCode !in 200..299) return null
            tempFile = File.createTempFile("solstice_vault_", ".audio", appContext.cacheDir)
            conn.inputStream.use { input ->
                FileOutputStream(tempFile).use { output ->
                    val buf = ByteArray(16 * 1024)
                    while (!isCancelled()) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        output.write(buf, 0, read)
                    }
                }
            }
            if (isCancelled()) {
                tempFile.delete()
                null
            } else {
                tempFile
            }
        } catch (_: Throwable) {
            tempFile?.delete()
            null
        } finally {
            try {
                conn?.disconnect()
            } catch (_: Throwable) {}
        }
    }

    companion object {
        private const val MAX_WINDOW_MS = 35_000L
        private const val DECODE_TIMEOUT_MS = 12_000L
    }
}
