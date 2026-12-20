package ai.suilian.suilian_ai

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Handler
import android.os.Looper
import android.speech.RecognizerIntent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingSpeechResult: MethodChannel.Result? = null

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
            if (call.method != "recognizeSpeech") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (pendingSpeechResult != null) {
                result.error("BUSY", "语音识别正在进行中", null)
                return@setMethodCallHandler
            }
            val prompt = call.argument<String>("prompt") ?: "说说今天的时间和状态"
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(
                    RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                    RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                )
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
                putExtra(RecognizerIntent.EXTRA_PROMPT, prompt)
            }
            try {
                pendingSpeechResult = result
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQUEST_SPEECH)
            } catch (_: ActivityNotFoundException) {
                pendingSpeechResult = null
                result.error("UNAVAILABLE", "当前设备不支持系统语音识别", null)
            } catch (error: Throwable) {
                pendingSpeechResult = null
                result.error("VOICE_FAILED", error.message, null)
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_SPEECH) return
        val callback = pendingSpeechResult ?: return
        pendingSpeechResult = null
        if (resultCode == Activity.RESULT_OK && data != null) {
            val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
            callback.success(matches?.firstOrNull()?.trim())
        } else {
            callback.success(null)
        }
    }

    companion object {
        private const val REQUEST_SPEECH = 4201
    }
}
