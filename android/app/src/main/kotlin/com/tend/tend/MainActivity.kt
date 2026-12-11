package com.tend.tend

import android.Manifest
import android.app.ActivityManager
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Debug
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import kotlin.concurrent.thread
import kotlin.math.log10
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    companion object {
        private const val AUDIO_CHANNEL = "com.tend.tend/audio"
        private const val AUDIO_LEVEL_CHANNEL = "com.tend.tend/audio_level"
        private const val SYSTEM_CHANNEL = "com.tend.tend/system"
        private const val PERMISSION_REQUEST_RECORD_AUDIO = 1001
        private const val SAMPLE_RATE = 16000
    }

    private var audioRecord: AudioRecord? = null
    private var noiseSuppressor: NoiseSuppressor? = null
    private var recordingThread: Thread? = null
    @Volatile
    private var isRecording = false
    private var outputFile: File? = null
    private var pcmByteCount: Long = 0
    private var recordingStartMs: Long = 0

    private var levelSink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_LEVEL_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    levelSink = events
                }

                override fun onCancel(arguments: Any?) {
                    levelSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.RECORD_AUDIO
                        ) == PackageManager.PERMISSION_GRANTED
                        result.success(granted)
                    }
                    "requestPermission" -> {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.RECORD_AUDIO
                        ) == PackageManager.PERMISSION_GRANTED
                        if (granted) {
                            result.success(true)
                        } else {
                            pendingPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECORD_AUDIO),
                                PERMISSION_REQUEST_RECORD_AUDIO
                            )
                        }
                    }
                    "startRecording" -> {
                        try {
                            val path = startPcmCapture()
                            result.success(path)
                        } catch (e: Exception) {
                            result.error("AUDIO_START_ERROR", e.message, null)
                        }
                    }
                    "stopRecording" -> {
                        try {
                            val info = stopPcmCapture()
                            result.success(info)
                        } catch (e: Exception) {
                            result.error("AUDIO_STOP_ERROR", e.message, null)
                        }
                    }
                    "cancelRecording" -> {
                        try {
                            cancelPcmCapture()
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("AUDIO_CANCEL_ERROR", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SYSTEM_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getModelDirectories" -> {
                        val dirs = mutableListOf<String>()
                        val internalDir = File(filesDir, "models")
                        if (!internalDir.exists()) internalDir.mkdirs()
                        dirs.add(internalDir.absolutePath)

                        val externalDir = getExternalFilesDir(null)?.let { File(it, "models") }
                        if (externalDir != null) {
                            if (!externalDir.exists()) externalDir.mkdirs()
                            dirs.add(externalDir.absolutePath)
                        }
                        result.success(dirs)
                    }
                    "getMemoryStats" -> {
                        val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                        val memInfo = ActivityManager.MemoryInfo()
                        am.getMemoryInfo(memInfo)

                        val rssKb = readProcStatusKb("VmRSS:")
                        val hwmKb = readProcStatusKb("VmHWM:")

                        result.success(
                            mapOf(
                                "rssBytes" to (rssKb * 1024L),
                                "hwmBytes" to (hwmKb * 1024L),
                                "nativeHeapBytes" to Debug.getNativeHeapAllocatedSize(),
                                "totalDeviceRamBytes" to memInfo.totalMem,
                                "availDeviceRamBytes" to memInfo.availMem,
                                "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown")
                            )
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST_RECORD_AUDIO) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }

    private fun startPcmCapture(): String {
        if (isRecording) {
            return outputFile?.absolutePath ?: ""
        }

        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            throw SecurityException("RECORD_AUDIO permission not granted")
        }

        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val bufferSize = maxOf(minBuf * 2, SAMPLE_RATE / 5 * 2)

        // Prefer VOICE_RECOGNITION for flat DSP curve & far better ASR clarity; fall back to MIC
        var recorder = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            bufferSize
        )
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            recorder = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                bufferSize
            )
        }

        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            throw IllegalStateException("AudioRecord failed to initialize")
        }

        try {
            if (NoiseSuppressor.isAvailable()) {
                noiseSuppressor = NoiseSuppressor.create(recorder.audioSessionId)?.apply {
                    enabled = true
                }
            }
        } catch (_: Exception) {
            noiseSuppressor = null
        }

        val captureFile = File(cacheDir, "tend_mic_capture_${System.currentTimeMillis()}.wav")
        outputFile = captureFile
        pcmByteCount = 0
        recordingStartMs = System.currentTimeMillis()

        val fos = FileOutputStream(captureFile)
        // Write 44-byte placeholder WAV header
        fos.write(ByteArray(44))

        audioRecord = recorder
        isRecording = true
        recorder.startRecording()

        recordingThread = thread(start = true, name = "tend-audio-capture") {
            // Read ~40ms chunks (640 samples @ 16kHz) for 25 Hz responsive waveform updates
            val readFrameCount = minOf(bufferSize / 2, SAMPLE_RATE / 25).coerceAtLeast(320)
            val shortBuf = ShortArray(readFrameCount)
            val byteBuf = ByteArray(readFrameCount * 2)
            try {
                while (isRecording) {
                    val readSamples = recorder.read(shortBuf, 0, shortBuf.size)
                    if (readSamples > 0) {
                        var sumSq = 0.0
                        for (i in 0 until readSamples) {
                            val s = shortBuf[i].toInt()
                            byteBuf[i * 2] = (s and 0xFF).toByte()
                            byteBuf[i * 2 + 1] = ((s shr 8) and 0xFF).toByte()
                            val norm = s / 32768.0
                            sumSq += norm * norm
                        }
                        fos.write(byteBuf, 0, readSamples * 2)
                        pcmByteCount += (readSamples * 2).toLong()

                        val rms = sqrt(sumSq / readSamples)
                        // Perceptual dBFS mapping (-52 dB floor -> 0.0, -14 dB strong speech -> 1.0)
                        val db = 20.0 * log10(rms.coerceAtLeast(1e-5))
                        val level = ((db + 52.0) / 38.0).coerceIn(0.0, 1.0)
                        mainHandler.post { levelSink?.success(level) }
                    }
                }
            } finally {
                try {
                    fos.flush()
                    fos.close()
                } catch (_: Exception) {
                }
            }
        }

        return captureFile.absolutePath
    }

    private fun stopPcmCapture(): Map<String, Any> {
        isRecording = false
        try {
            audioRecord?.stop()
        } catch (_: Exception) {
        }
        try {
            recordingThread?.join(1500)
        } catch (_: Exception) {
        }
        try {
            noiseSuppressor?.release()
        } catch (_: Exception) {
        }
        noiseSuppressor = null
        try {
            audioRecord?.release()
        } catch (_: Exception) {
        }
        audioRecord = null
        recordingThread = null
        mainHandler.post { levelSink?.success(0.0) }

        val file = outputFile
        if (file != null && file.exists()) {
            writeWavHeader(file, pcmByteCount, SAMPLE_RATE, 1, 16)
        }
        val durationMs = System.currentTimeMillis() - recordingStartMs

        return mapOf(
            "wavPath" to (file?.absolutePath ?: ""),
            "pcmBytes" to pcmByteCount,
            "durationMs" to durationMs
        )
    }

    private fun cancelPcmCapture() {
        isRecording = false
        try {
            audioRecord?.stop()
        } catch (_: Exception) {
        }
        try {
            recordingThread?.join(1500)
        } catch (_: Exception) {
        }
        try {
            noiseSuppressor?.release()
        } catch (_: Exception) {
        }
        noiseSuppressor = null
        try {
            audioRecord?.release()
        } catch (_: Exception) {
        }
        audioRecord = null
        recordingThread = null
        try {
            outputFile?.delete()
        } catch (_: Exception) {
        }
        outputFile = null
        pcmByteCount = 0
        mainHandler.post { levelSink?.success(0.0) }
    }

    private fun writeWavHeader(
        file: File,
        totalAudioLen: Long,
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int
    ) {
        val totalDataLen = totalAudioLen + 36
        val byteRate = sampleRate.toLong() * channels * bitsPerSample / 8
        val blockAlign = (channels * bitsPerSample / 8).toShort()

        val header = ByteArray(44)
        // RIFF chunk
        header[0] = 'R'.code.toByte(); header[1] = 'I'.code.toByte()
        header[2] = 'F'.code.toByte(); header[3] = 'F'.code.toByte()
        writeIntLE(header, 4, totalDataLen.toInt())
        header[8] = 'W'.code.toByte(); header[9] = 'A'.code.toByte()
        header[10] = 'V'.code.toByte(); header[11] = 'E'.code.toByte()
        // fmt subchunk
        header[12] = 'f'.code.toByte(); header[13] = 'm'.code.toByte()
        header[14] = 't'.code.toByte(); header[15] = ' '.code.toByte()
        writeIntLE(header, 16, 16) // PCM fmt chunk size
        writeShortLE(header, 20, 1) // AudioFormat = 1 (PCM)
        writeShortLE(header, 22, channels.toShort())
        writeIntLE(header, 24, sampleRate)
        writeIntLE(header, 28, byteRate.toInt())
        writeShortLE(header, 32, blockAlign)
        writeShortLE(header, 34, bitsPerSample.toShort())
        // data subchunk
        header[36] = 'd'.code.toByte(); header[37] = 'a'.code.toByte()
        header[38] = 't'.code.toByte(); header[39] = 'a'.code.toByte()
        writeIntLE(header, 40, totalAudioLen.toInt())

        RandomAccessFile(file, "rw").use { raf ->
            raf.seek(0)
            raf.write(header)
        }
    }

    private fun writeIntLE(buf: ByteArray, offset: Int, value: Int) {
        buf[offset] = (value and 0xFF).toByte()
        buf[offset + 1] = ((value shr 8) and 0xFF).toByte()
        buf[offset + 2] = ((value shr 16) and 0xFF).toByte()
        buf[offset + 3] = ((value shr 24) and 0xFF).toByte()
    }

    private fun writeShortLE(buf: ByteArray, offset: Int, value: Short) {
        val v = value.toInt()
        buf[offset] = (v and 0xFF).toByte()
        buf[offset + 1] = ((v shr 8) and 0xFF).toByte()
    }

    private fun readProcStatusKb(prefix: String): Long {
        return try {
            File("/proc/self/status").useLines { lines ->
                for (line in lines) {
                    if (line.startsWith(prefix)) {
                        val parts = line.substring(prefix.length).trim().split(Regex("\\s+"))
                        return parts.firstOrNull()?.toLongOrNull() ?: 0L
                    }
                }
            }
            0L
        } catch (_: Exception) {
            0L
        }
    }

    override fun onDestroy() {
        isRecording = false
        try {
            audioRecord?.release()
        } catch (_: Exception) {
        }
        super.onDestroy()
    }
}
