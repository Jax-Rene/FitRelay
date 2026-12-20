package ai.suilian.suilian_ai

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.MediaRecorder
import android.media.ToneGenerator
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Base64
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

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

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/update",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppVersion" -> {
                    try {
                        val info = packageManager.getPackageInfo(packageName, 0)
                        val versionCode = PackageInfoCompat.getLongVersionCode(info).toInt()
                        result.success(
                            mapOf(
                                "version_name" to (info.versionName ?: "1.0.0"),
                                "version_code" to versionCode,
                            ),
                        )
                    } catch (error: Throwable) {
                        result.error("VERSION_FAILED", error.message, null)
                    }
                }
                "getUpdateCacheDir" -> {
                    try {
                        val dir = File(cacheDir, "updates").apply { mkdirs() }
                        result.success(dir.absolutePath)
                    } catch (error: Throwable) {
                        result.error("CACHE_DIR_FAILED", error.message, null)
                    }
                }
                "installApk" -> {
                    val path = call.argument<String>("path") ?: ""
                    val expectedSha = call.argument<String>("expected_sha256")?.trim()?.lowercase() ?: ""
                    handleInstallApk(path, expectedSha, result)
                }
                "openExternalUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    try {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (error: Throwable) {
                        result.error("OPEN_URL_FAILED", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun handleInstallApk(
        path: String,
        expectedSha256: String,
        result: MethodChannel.Result,
    ) {
        if (path.isBlank()) {
            result.error("INVALID_APK", "安装包路径无效", null)
            return
        }
        try {
            val updatesRoot = File(cacheDir, "updates").canonicalFile
            val apkFile = File(path).canonicalFile
            if (!apkFile.exists() || !apkFile.path.startsWith(updatesRoot.path + File.separator)) {
                result.error("INVALID_APK", "找不到有效的安装包文件", null)
                return
            }
            if (expectedSha256.isNotEmpty()) {
                val digest = MessageDigest.getInstance("SHA-256")
                apkFile.inputStream().use { input ->
                    val buffer = ByteArray(8192)
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        digest.update(buffer, 0, read)
                    }
                }
                val actual = digest.digest().joinToString("") { "%02x".format(it) }
                if (actual != expectedSha256) {
                    safeDelete(apkFile)
                    result.error("CHECKSUM_MISMATCH", "安装包校验失败，请重新下载", null)
                    return
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                val settingsIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName"),
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(settingsIntent)
                result.success(mapOf("status" to "permission_required"))
                return
            }
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", apkFile)
            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(installIntent)
            result.success(mapOf("status" to "launched"))
        } catch (error: Throwable) {
            result.error("INSTALL_FAILED", "无法启动安装界面，请改用浏览器下载", error.message)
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
