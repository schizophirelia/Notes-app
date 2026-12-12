package com.zeyad.study.study_app

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteOrder

/**
 * Turns a recording (AAC/M4A, WAV, MP3 - anything Android can decode) into
 * 16 kHz mono 16-bit WAV, the input on-device transcription needs.
 */
object AudioToWav {
    private const val OUT_RATE = 16000

    /** Returns the length of the audio in milliseconds. */
    fun convert(input: String, output: String): Long {
        val extractor = MediaExtractor()
        extractor.setDataSource(input)
        var track = -1
        for (i in 0 until extractor.trackCount) {
            val mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) {
                track = i
                break
            }
        }
        require(track >= 0) { "No audio in this file" }
        extractor.selectTrack(track)
        val format = extractor.getTrackFormat(track)
        val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
        codec.configure(format, null, null, 0)
        codec.start()

        var srcRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var floatPcm = false

        val out = File(output)
        val stream = BufferedOutputStream(FileOutputStream(out), 1 shl 16)
        stream.write(ByteArray(44)) // header, filled in at the end
        var written = 0L

        // Streaming resampler: linear interpolation, with a short average
        // in front so higher-rate audio doesn't alias.
        var srcIndex = 0L // index of the next incoming mono sample
        var prev = 0.0
        var nextOut = 0.0
        var acc = 0.0
        var accN = 0
        fun push(sample: Double) {
            val step = srcRate.toDouble() / OUT_RATE
            acc += sample
            accN++
            val s = if (step > 1.5) acc / accN else sample
            while (nextOut <= srcIndex) {
                val t = nextOut - (srcIndex - 1)
                val v = prev + (s - prev) * t
                val pcm = v.coerceIn(-32768.0, 32767.0).toInt()
                stream.write(pcm and 0xFF)
                stream.write((pcm shr 8) and 0xFF)
                written += 2
                nextOut += step
                acc = 0.0
                accN = 0
            }
            prev = s
            srcIndex++
        }

        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        try {
            while (!outputDone) {
                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(10_000)
                    if (inIdx >= 0) {
                        val buf = codec.getInputBuffer(inIdx)!!
                        val size = extractor.readSampleData(buf, 0)
                        if (size < 0) {
                            codec.queueInputBuffer(inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(inIdx, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIdx = codec.dequeueOutputBuffer(info, 10_000)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val f = codec.outputFormat
                        srcRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        floatPcm = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                    }
                    outIdx >= 0 -> {
                        val buf = codec.getOutputBuffer(outIdx)!!.order(ByteOrder.LITTLE_ENDIAN)
                        buf.position(info.offset)
                        buf.limit(info.offset + info.size)
                        if (floatPcm) {
                            val fb = buf.asFloatBuffer()
                            while (fb.remaining() >= channels) {
                                var sum = 0.0
                                for (c in 0 until channels) sum += fb.get()
                                push(sum / channels * 32767.0)
                            }
                        } else {
                            val sb = buf.asShortBuffer()
                            while (sb.remaining() >= channels) {
                                var sum = 0.0
                                for (c in 0 until channels) sum += sb.get()
                                push(sum / channels)
                            }
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                    }
                }
            }
        } finally {
            stream.close()
            codec.stop()
            codec.release()
            extractor.release()
        }

        RandomAccessFile(out, "rw").use { f ->
            fun int(v: Long) {
                f.write((v and 0xFF).toInt()); f.write(((v shr 8) and 0xFF).toInt())
                f.write(((v shr 16) and 0xFF).toInt()); f.write(((v shr 24) and 0xFF).toInt())
            }
            fun short(v: Int) {
                f.write(v and 0xFF); f.write((v shr 8) and 0xFF)
            }
            f.seek(0)
            f.writeBytes("RIFF"); int(36 + written); f.writeBytes("WAVE")
            f.writeBytes("fmt "); int(16); short(1); short(1); int(OUT_RATE.toLong()); int(OUT_RATE * 2L); short(2); short(16)
            f.writeBytes("data"); int(written)
        }
        return written / 2 * 1000 / OUT_RATE
    }
}
