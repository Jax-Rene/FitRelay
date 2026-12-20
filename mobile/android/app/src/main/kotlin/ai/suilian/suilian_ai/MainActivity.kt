package ai.suilian.suilian_ai

import android.Manifest
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.MediaRecorder
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var mediaRecorder: MediaRecorder? = null
    private var recordingFile: File? = null
    private var pendingRecordStartResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/rest_timer",
        ).setMethodCallHandler { call, result ->
            if (call.method != "playCompletionSound") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            try {
                val tone = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 100)
                tone.startTone(ToneGenerator.TONE_PROP_BEEP2, 900)
                Handler(Looper.getMainLooper()).postDelayed({
                    try {
                        tone.release()
                    } catch (_: Throwable) {
                    }
                }, 1000)
                result.success(null)
            } catch (error: Throwable) {
                result.error("SOUND_FAILED", error.message, null)
            }
        }

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/device",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setWakelock" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/voice",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRecording" -> handleStartRecording(result)
                "stopRecording" -> handleStopRecording(result)
                "cancelRecording" -> {
                    cleanupRecorder()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun handleStartRecording(result: MethodChannel.Result) {
        if (pendingRecordStartResult != null) {
            result.error("BUSY", "正在请求麦克风权限", null)
            return
        }
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            pendingRecordStartResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQUEST_RECORD_AUDIO,
            )
            return
        }
        beginMediaRecording(result)
    }

    private fun beginMediaRecording(result: MethodChannel.Result) {
        cleanupRecorder()
        val outputFile = File(cacheDir, "fitrelay_voice_${System.currentTimeMillis()}.m4a")
        try {
            val recorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(this)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
            recorder.apply {
                setAudioSource(MediaRecorder.AudioSource.MIC)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                setAudioSamplingRate(16000)
                setAudioEncodingBitRate(32000)
                setAudioChannels(1)
                setMaxDuration(60_000)
                setOutputFile(outputFile.absolutePath)
                prepare()
                start()
            }
            mediaRecorder = recorder
            recordingFile = outputFile
            result.success(true)
        } catch (error: Throwable) {
            try {
                outputFile.delete()
            } catch (_: Throwable) {
            }
            cleanupRecorder()
            result.error("RECORD_FAILED", "无法启动录音，请检查麦克风权限后重试", error.message)
        }
    }

    private fun handleStopRecording(result: MethodChannel.Result) {
        val recorder = mediaRecorder
        val file = recordingFile
        mediaRecorder = null
        recordingFile = null
        if (recorder == null || file == null) {
            result.error("NOT_RECORDING", "当前没有正在进行的录音", null)
            return
        }
        try {
            recorder.stop()
        } catch (_: RuntimeException) {
            safeRelease(recorder)
            safeDelete(file)
            result.error("TOO_SHORT", "说话时间太短，请再试一次", null)
            return
        } catch (error: Throwable) {
            safeRelease(recorder)
            safeDelete(file)
            result.error("RECORD_FAILED", "结束录音失败，请重试", error.message)
            return
        } finally {
            safeRelease(recorder)
        }

        try {
            val bytes = file.readBytes()
            if (bytes.isEmpty()) {
                result.error("TOO_SHORT", "没有录制到有效声音，请重试", null)
                return
            }
            val encoded = Base64.encodeToString(bytes, Base64.NO_WRAP)
            result.success(
                mapOf(
                    "audio_base64" to encoded,
                    "mime_type" to "audio/mp4",
                ),
            )
        } catch (error: Throwable) {
            result.error("RECORD_FAILED", "读取录音失败，请重试", error.message)
        } finally {
            safeDelete(file)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_RECORD_AUDIO) return
        val callback = pendingRecordStartResult ?: return
        pendingRecordStartResult = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (granted) {
            beginMediaRecording(callback)
        } else {
            callback.error("PERMISSION_DENIED", "需要麦克风权限才能使用语音输入", null)
        }
    }

    private fun cleanupRecorder() {
        val recorder = mediaRecorder
        val file = recordingFile
        mediaRecorder = null
        recordingFile = null
        if (recorder != null) {
            try {
                recorder.stop()
            } catch (_: Throwable) {
            }
            safeRelease(recorder)
        }
        if (file != null) {
            safeDelete(file)
        }
    }

    private fun safeRelease(recorder: MediaRecorder) {
        try {
            recorder.reset()
        } catch (_: Throwable) {
        }
        try {
            recorder.release()
        } catch (_: Throwable) {
        }
    }

    private fun safeDelete(file: File) {
        try {
            if (file.exists()) {
                file.delete()
            }
        } catch (_: Throwable) {
        }
    }

    override fun onDestroy() {
        cleanupRecorder()
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_RECORD_AUDIO = 4202
    }
}
