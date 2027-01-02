package ai.suilian.suilian_ai

import android.Manifest
import android.annotation.SuppressLint
import android.content.Intent
import android.content.pm.PackageManager
import android.health.connect.HealthConnectManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Base64
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ActiveCaloriesBurnedRecord
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.RestingHeartRateRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import androidx.lifecycle.Lifecycle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val uiScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val soundExecutor = Executors.newSingleThreadExecutor()
    private val soundLock = Any()
    private var isSoundReleased = false
    private var tickTrack: AudioTrack? = null
    private var tockTrack: AudioTrack? = null
    private var finalTickTrack: AudioTrack? = null
    private var completionTrack: AudioTrack? = null

    private var voiceEventSink: EventChannel.EventSink? = null
    private var workoutNotifEventSink: EventChannel.EventSink? = null
    private val workoutDeadline by lazy {
        WorkoutDeadlineScheduler(this, mainHandler) { playCompletionSound(it) }
    }
    private val cueGate = WorkoutCueGate()
    private var audioRecord: AudioRecord? = null
    private var recordingThread: Thread? = null
    @Volatile private var isRecording = false
    private var pcmBuffer: ByteArrayOutputStream? = null
    private var pendingRecordStartResult: MethodChannel.Result? = null
    private var pendingHealthPermissionResult: MethodChannel.Result? = null
    private var healthPermissionInitialGranted: Set<String> = emptySet()
    private var healthPermissionRequestStartedAtMs: Long = 0L
    private var isInstallApkInProgress = false
    private var lastInstallLaunchAtMs: Long = 0L

    private val healthPermissions: Set<String> = setOf(
        HealthPermission.getReadPermission(SleepSessionRecord::class),
        HealthPermission.getReadPermission(ExerciseSessionRecord::class),
        HealthPermission.getReadPermission(StepsRecord::class),
        HealthPermission.getReadPermission(RestingHeartRateRecord::class),
        HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class),
    )

    private var programSpeech: android.speech.tts.TextToSpeech? = null
    private var programReady = false
    private var pendingCue: String? = null

    private fun programCue(text: String) {
        pendingCue = text
        if (programSpeech == null) {
            programSpeech = android.speech.tts.TextToSpeech(applicationContext) { status ->
                runOnUiThread {
                    val engine = programSpeech ?: return@runOnUiThread
                    programReady = status == android.speech.tts.TextToSpeech.SUCCESS &&
                        engine.setLanguage(java.util.Locale.SIMPLIFIED_CHINESE) >= 0
                    if (programReady) pendingCue?.let { programCue(it) }
                }
            }
        } else if (programReady) {
            pendingCue = null
            programSpeech?.speak(text, android.speech.tts.TextToSpeech.QUEUE_FLUSH, null, "program")
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, "ai.suilian.suilian_ai/time_zone").setMethodCallHandler { call, result ->
            when (call.method) {
                "identifier" -> result.success(ZoneId.systemDefault().id)
                "cityNames" -> {
                    val ids = call.arguments<List<String>>().orEmpty()
                    uiScope.launch {
                        val labels = withContext(Dispatchers.Default) {
                            val names = android.icu.text.TimeZoneNames.getInstance(java.util.Locale.SIMPLIFIED_CHINESE)
                            ids.mapNotNull { id ->
                                names.getExemplarLocationName(id)?.let { id to it }
                            }.toMap()
                        }
                        result.success(labels)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/rest_timer",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "playCompletionSound" -> playCompletionSound(
                    call.argument<Number>("deadline_ms")?.toLong(), result,
                )
                "playTickSound" -> {
                    val isTock = call.argument<Boolean>("isTock") ?: false
                    val isFinalCountdown = call.argument<Boolean>("isFinalCountdown") ?: false
                    try {
                        soundExecutor.execute {
                            playRestTick(isTock = isTock, isFinalCountdown = isFinalCountdown)
                        }
                    } catch (_: Throwable) {
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(
            messenger,
            "ai.suilian.suilian_ai/workout_notif_events",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                workoutNotifEventSink = events
                WorkoutNotificationManager.onAction = { action ->
                    mainHandler.post {
                        if (!isFinishing && !isDestroyed) workoutNotifEventSink?.success(action)
                    }
                }
            }

            override fun onCancel(arguments: Any?) {
                workoutNotifEventSink = null
                WorkoutNotificationManager.onAction = null
            }
        })

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/workout_notification",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                        ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.POST_NOTIFICATIONS,
                        ) != PackageManager.PERMISSION_GRANTED
                    ) {
                        val alreadyAsked = hasAskedNotificationPermission()
                        val previouslyDenied = ActivityCompat.shouldShowRequestPermissionRationale(
                            this,
                            Manifest.permission.POST_NOTIFICATIONS,
                        )
                        if (!alreadyAsked && !previouslyDenied) {
                            markNotificationPermissionAsked()
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                REQUEST_POST_NOTIFICATIONS,
                            )
                        } else if (!alreadyAsked) {
                            markNotificationPermissionAsked()
                        }
                    }
                    result.success(null)
                }
                "updateWorkoutNotification" -> {
                    val exerciseName = call.argument<String>("exercise_name") ?: "训练中"
                    val currentSet = call.argument<Int>("current_set") ?: 1
                    val totalSets = call.argument<Int>("total_sets") ?: 1
                    val loadKg = (call.argument<Number>("load_kg") ?: 0).toDouble()
                    val reps = call.argument<Int>("reps") ?: 12
                    val startedAtMs = (call.argument<Number>("started_at_ms") ?: System.currentTimeMillis()).toLong()
                    val restEndsAtMs = call.argument<Number>("rest_ends_at_ms")?.toLong()

                    val setEndsAtMs = call.argument<Number>("set_ends_at_ms")?.toLong()
                    val timedLabel = call.argument<String>("timed_label")

                    WorkoutNotificationManager.updateLive(
                        context = this,
                        exerciseName = exerciseName,
                        currentSet = currentSet,
                        totalSets = totalSets,
                        loadKg = loadKg,
                        reps = reps,
                        startedAtMs = startedAtMs,
                        restEndsAtMs = restEndsAtMs,
                        setEndsAtMs = setEndsAtMs,
                        timedLabel = timedLabel,
                        timedStatus = call.argument<String>("timed_status"),
                    )

                    workoutDeadline.update(restEndsAtMs ?: setEndsAtMs)
                    result.success(null)
                }
                "stopWorkoutNotification" -> {
                    workoutDeadline.cancel()
                    cueGate.clear()
                    WorkoutNotificationManager.cancelAll(this)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/device",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "programCue" -> {
                    call.argument<String>("text")?.let { programCue(it) }
                    result.success(null)
                }
                "programStop" -> {
                    pendingCue = null
                    programSpeech?.stop()
                    result.success(null)
                }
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

        EventChannel(
            messenger,
            "ai.suilian.suilian_ai/voice_events",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                voiceEventSink = events
            }

            override fun onCancel(arguments: Any?) {
                voiceEventSink = null
            }
        })

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/voice",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRecording", "startStreamingRecording" -> handleStartRecording(result)
                "stopRecording", "stopStreamingRecording" -> handleStopRecording(result)
                "cancelRecording" -> {
                    cleanupRecorder()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            messenger,
            "ai.suilian.suilian_ai/health_connect",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getStatus" -> handleHealthGetStatus(result)
                "requestPermissions" -> handleHealthRequestPermissions(result)
                "readRecentSummary" -> handleHealthReadRecentSummary(
                    call.argument<Number>("day_start_ms")?.toLong(), result,
                )
                "openSettings" -> handleHealthOpenSettings(result)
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
                    } catch (_: Throwable) {
                        result.error("VERSION_FAILED", "无法获取应用版本信息", null)
                    }
                }
                "getUpdateCacheDir" -> {
                    try {
                        val dir = File(cacheDir, "updates").apply { mkdirs() }
                        result.success(dir.absolutePath)
                    } catch (_: Throwable) {
                        result.error("CACHE_DIR_FAILED", "无法访问更新缓存目录", null)
                    }
                }
                "canInstallPackages" -> {
                    val allowed = Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                        packageManager.canRequestPackageInstalls()
                    result.success(allowed)
                }
                "installApk" -> {
                    val path = call.argument<String>("path") ?: ""
                    val expectedSha = call.argument<String>("expected_sha256") ?: ""
                    handleInstallApk(path, expectedSha, result)
                }
                "openExternalUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    handleOpenExternalUrl(url, result)
                }
                else -> result.notImplemented()
            }
        }
    }

    // --- Health Connect ---

    private suspend fun getEffectiveGrantedHealthPermissions(client: HealthConnectClient): Set<String> {
        val controllerGranted = runCatching {
            client.permissionController.getGrantedPermissions()
        }.getOrDefault(emptySet())
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            return controllerGranted
        }
        val platformGranted = healthPermissions.filter {
            ContextCompat.checkSelfPermission(this@MainActivity, it) == PackageManager.PERMISSION_GRANTED
        }
        return controllerGranted + platformGranted
    }

    private fun healthSettingsIntents(forResult: Boolean): List<Intent> {
        val raw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            listOf(
                Intent(HealthConnectManager.ACTION_MANAGE_HEALTH_PERMISSIONS).apply {
                    putExtra(Intent.EXTRA_PACKAGE_NAME, packageName)
                },
                Intent("android.health.connect.action.HEALTH_HOME_SETTINGS"),
                Intent(Settings.ACTION_SECURITY_SETTINGS),
            )
        } else {
            listOf(
                Intent(HealthConnectClient.ACTION_HEALTH_CONNECT_SETTINGS),
                Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=com.google.android.apps.healthdata")),
                Intent(Settings.ACTION_SECURITY_SETTINGS),
            )
        }
        return if (forResult) {
            raw
        } else {
            raw.map { intent -> intent.apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) } }
        }
    }

    private fun launchHealthPermissionSettingsForResult(callback: MethodChannel.Result) {
        pendingHealthPermissionResult = callback
        for (intent in healthSettingsIntents(forResult = true)) {
            try {
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQUEST_HEALTH_CONNECT_SETTINGS)
                return
            } catch (_: Throwable) {
            }
        }
        pendingHealthPermissionResult = null
        healthPermissionInitialGranted = emptySet()
        callback.success(
            mapOf(
                "granted" to false,
                "opened_settings" to false,
            ),
        )
    }

    private fun healthPermissionResultMap(
        granted: Set<String>,
        openedSettings: Boolean = false,
    ): Map<String, Any> = buildMap {
        val hasAny = granted.any { it in healthPermissions }
        put("granted", hasAny)
        put("granted_all", granted.containsAll(healthPermissions))
        put("granted_permissions", granted.toList())
        if (openedSettings) {
            put("opened_settings", true)
        }
    }

    private fun handleHealthGetStatus(result: MethodChannel.Result) {
        uiScope.launch {
            try {
                val payload = withContext(Dispatchers.IO) {
                    val sdkStatus = HealthConnectClient.getSdkStatus(this@MainActivity)
                    when (sdkStatus) {
                        HealthConnectClient.SDK_AVAILABLE -> {
                            val client = HealthConnectClient.getOrCreate(this@MainActivity)
                            val granted = getEffectiveGrantedHealthPermissions(client)
                            val hasAny = granted.any { it in healthPermissions }
                            mapOf(
                                "available" to true,
                                "status" to "available",
                                "granted" to hasAny,
                                "granted_all" to granted.containsAll(healthPermissions),
                                "granted_permissions" to granted.toList(),
                            )
                        }
                        HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED -> mapOf(
                            "available" to false,
                            "status" to "update_required",
                            "granted" to false,
                            "granted_all" to false,
                            "granted_permissions" to emptyList<String>(),
                        )
                        else -> mapOf(
                            "available" to false,
                            "status" to "unavailable",
                            "granted" to false,
                            "granted_all" to false,
                            "granted_permissions" to emptyList<String>(),
                        )
                    }
                }
                result.success(payload)
            } catch (error: Throwable) {
                result.success(
                    mapOf(
                        "available" to false,
                        "status" to "error",
                        "granted" to false,
                        "granted_all" to false,
                        "error" to (error.message ?: "unknown"),
                    ),
                )
            }
        }
    }

    private fun handleHealthRequestPermissions(result: MethodChannel.Result) {
        if (pendingHealthPermissionResult != null) {
            result.error("BUSY", "正在请求健康连接权限", null)
            return
        }
        val sdkStatus = HealthConnectClient.getSdkStatus(this)
        if (sdkStatus != HealthConnectClient.SDK_AVAILABLE) {
            result.success(
                mapOf(
                    "granted" to false,
                    "status" to if (sdkStatus == HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED) "update_required" else "unavailable",
                ),
            )
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val syncGranted = healthPermissions.filter {
                ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED
            }.toSet()
            val missingPermissions = healthPermissions.filterNot { it in syncGranted }
            if (missingPermissions.isEmpty()) {
                result.success(healthPermissionResultMap(syncGranted))
                return
            }
            pendingHealthPermissionResult = result
            healthPermissionInitialGranted = syncGranted
            healthPermissionRequestStartedAtMs = SystemClock.elapsedRealtime()
            try {
                ActivityCompat.requestPermissions(
                    this,
                    missingPermissions.toTypedArray(),
                    REQUEST_HEALTH_CONNECT_PERMISSIONS,
                )
            } catch (_: Throwable) {
                launchHealthPermissionSettingsForResult(result)
            }
            return
        }

        uiScope.launch {
            val alreadyGranted = withContext(Dispatchers.IO) {
                runCatching {
                    val client = HealthConnectClient.getOrCreate(this@MainActivity)
                    getEffectiveGrantedHealthPermissions(client)
                }.getOrDefault(emptySet())
            }
            val relevantGranted = alreadyGranted.intersect(healthPermissions)
            if (relevantGranted.containsAll(healthPermissions)) {
                result.success(healthPermissionResultMap(alreadyGranted))
                return@launch
            }
            try {
                val contract = PermissionController.createRequestPermissionResultContract()
                val intent = contract.createIntent(this@MainActivity, healthPermissions)
                if (intent.action == "androidx.activity.result.contract.action.REQUEST_PERMISSIONS") {
                    launchHealthPermissionSettingsForResult(result)
                    return@launch
                }
                pendingHealthPermissionResult = result
                healthPermissionInitialGranted = relevantGranted
                healthPermissionRequestStartedAtMs = SystemClock.elapsedRealtime()
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQUEST_HEALTH_CONNECT)
            } catch (_: Throwable) {
                launchHealthPermissionSettingsForResult(result)
            }
        }
    }

    private fun handleHealthReadRecentSummary(dayStartMs: Long?, result: MethodChannel.Result) {
        uiScope.launch {
            try {
                val summary = withContext(Dispatchers.IO) {
                    val sdkStatus = HealthConnectClient.getSdkStatus(this@MainActivity)
                    if (sdkStatus != HealthConnectClient.SDK_AVAILABLE) {
                        return@withContext null
                    }
                    val client = HealthConnectClient.getOrCreate(this@MainActivity)
                    val granted = getEffectiveGrantedHealthPermissions(client)
                    if (granted.none { it in healthPermissions }) {
                        return@withContext null
                    }

                    val now = Instant.now()
                    val startOfToday = if (dayStartMs == null) {
                        val zone = ZoneId.systemDefault()
                        now.atZone(zone).toLocalDate().atStartOfDay(zone).toInstant()
                    } else {
                        Instant.ofEpochMilli(dayStartMs).takeIf {
                            !it.isAfter(now) && it.isAfter(now.minus(Duration.ofHours(26)))
                        } ?: return@withContext null
                    }
                    val sleepStart = now.minus(Duration.ofHours(36))
                    val sevenDaysAgo = now.minus(Duration.ofDays(7))

                    var sleepMap: Map<String, Any>? = null
                    if (HealthPermission.getReadPermission(SleepSessionRecord::class) in granted) {
                        try {
                            val resp = client.readRecords(
                                ReadRecordsRequest(
                                    recordType = SleepSessionRecord::class,
                                    timeRangeFilter = TimeRangeFilter.between(sleepStart, now),
                                ),
                            )
                            val latest = resp.records.maxByOrNull { it.endTime }
                            if (latest != null) {
                                val totalMinutes = Duration.between(latest.startTime, latest.endTime).toMinutes().coerceAtLeast(0).toInt()
                                var deepMin = 0
                                var remMin = 0
                                var lightMin = 0
                                var awakeMin = 0
                                for (stage in latest.stages) {
                                    val mins = Duration.between(stage.startTime, stage.endTime).toMinutes().coerceAtLeast(0).toInt()
                                    when (stage.stage) {
                                        SleepSessionRecord.STAGE_TYPE_DEEP -> deepMin += mins
                                        SleepSessionRecord.STAGE_TYPE_REM -> remMin += mins
                                        SleepSessionRecord.STAGE_TYPE_LIGHT,
                                        SleepSessionRecord.STAGE_TYPE_SLEEPING -> lightMin += mins
                                        SleepSessionRecord.STAGE_TYPE_AWAKE,
                                        SleepSessionRecord.STAGE_TYPE_OUT_OF_BED -> awakeMin += mins
                                    }
                                }
                                sleepMap = mapOf(
                                    "total_minutes" to totalMinutes,
                                    "deep_minutes" to deepMin,
                                    "rem_minutes" to remMin,
                                    "light_minutes" to lightMin,
                                    "awake_minutes" to awakeMin,
                                    "start_time_ms" to latest.startTime.toEpochMilli(),
                                    "end_time_ms" to latest.endTime.toEpochMilli(),
                                )
                            }
                        } catch (_: Throwable) {
                        }
                    }

                    var workoutsCount = 0
                    var workoutsTotalMinutes = 0
                    var latestWorkoutMap: Map<String, Any>? = null
                    if (HealthPermission.getReadPermission(ExerciseSessionRecord::class) in granted) {
                        try {
                            val resp = client.readRecords(
                                ReadRecordsRequest(
                                    recordType = ExerciseSessionRecord::class,
                                    timeRangeFilter = TimeRangeFilter.between(sevenDaysAgo, now),
                                ),
                            )
                            workoutsCount = resp.records.size
                            for (record in resp.records) {
                                workoutsTotalMinutes += Duration.between(record.startTime, record.endTime).toMinutes().coerceAtLeast(0).toInt()
                            }
                            val latest = resp.records.maxByOrNull { it.endTime }
                            if (latest != null) {
                                val durationMin = Duration.between(latest.startTime, latest.endTime).toMinutes().coerceAtLeast(0).toInt()
                                val hoursAgo = Duration.between(latest.endTime, now).toHours().coerceAtLeast(0).toInt()
                                latestWorkoutMap = mapOf(
                                    "title" to (latest.title?.takeIf { it.isNotBlank() } ?: exerciseTypeLabel(latest.exerciseType)),
                                    "exercise_type" to latest.exerciseType,
                                    "duration_minutes" to durationMin,
                                    "hours_ago" to hoursAgo,
                                    "end_time_ms" to latest.endTime.toEpochMilli(),
                                )
                            }
                        } catch (_: Throwable) {
                        }
                    }

                    var stepsToday: Long? = null
                    if (HealthPermission.getReadPermission(StepsRecord::class) in granted) {
                        try {
                            val agg = client.aggregate(
                                AggregateRequest(
                                    metrics = setOf(StepsRecord.COUNT_TOTAL),
                                    timeRangeFilter = TimeRangeFilter.between(startOfToday, now),
                                ),
                            )
                            stepsToday = agg[StepsRecord.COUNT_TOTAL]
                        } catch (_: Throwable) {
                        }
                    }

                    var activeCaloriesToday: Double? = null
                    if (HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class) in granted) {
                        try {
                            val agg = client.aggregate(
                                AggregateRequest(
                                    metrics = setOf(ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL),
                                    timeRangeFilter = TimeRangeFilter.between(startOfToday, now),
                                ),
                            )
                            activeCaloriesToday = agg[ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL]?.inKilocalories
                        } catch (_: Throwable) {
                        }
                    }

                    var restingHrBpm: Long? = null
                    if (HealthPermission.getReadPermission(RestingHeartRateRecord::class) in granted) {
                        try {
                            val resp = client.readRecords(
                                ReadRecordsRequest(
                                    recordType = RestingHeartRateRecord::class,
                                    timeRangeFilter = TimeRangeFilter.between(sevenDaysAgo, now),
                                ),
                            )
                            restingHrBpm = resp.records.maxByOrNull { it.time }?.beatsPerMinute
                        } catch (_: Throwable) {
                        }
                    }

                    val out = mutableMapOf<String, Any>(
                        "workouts_last_7_days_count" to workoutsCount,
                        "workouts_last_7_days_minutes" to workoutsTotalMinutes,
                        "updated_at_ms" to now.toEpochMilli(),
                    )
                    if (sleepMap != null) out["sleep"] = sleepMap
                    if (latestWorkoutMap != null) out["latest_workout"] = latestWorkoutMap
                    if (stepsToday != null) out["steps_today"] = stepsToday
                    if (activeCaloriesToday != null) out["active_calories_today"] = activeCaloriesToday.toInt()
                    if (restingHrBpm != null) out["resting_heart_rate_bpm"] = restingHrBpm
                    out
                }
                result.success(summary)
            } catch (error: Throwable) {
                result.error("HEALTH_READ_FAILED", error.message ?: "读取健康数据失败", null)
            }
        }
    }

    private fun handleHealthOpenSettings(result: MethodChannel.Result) {
        for (intent in healthSettingsIntents(forResult = false)) {
            try {
                startActivity(intent)
                result.success(true)
                return
            } catch (_: Throwable) {
            }
        }
        result.error("OPEN_SETTINGS_FAILED", "无法打开健康连接设置页面", null)
    }

    private fun exerciseTypeLabel(type: Int): String = when (type) {
        ExerciseSessionRecord.EXERCISE_TYPE_RUNNING,
        ExerciseSessionRecord.EXERCISE_TYPE_RUNNING_TREADMILL -> "跑步"
        ExerciseSessionRecord.EXERCISE_TYPE_WALKING -> "步行"
        ExerciseSessionRecord.EXERCISE_TYPE_BIKING,
        ExerciseSessionRecord.EXERCISE_TYPE_BIKING_STATIONARY -> "骑行"
        ExerciseSessionRecord.EXERCISE_TYPE_SWIMMING_POOL,
        ExerciseSessionRecord.EXERCISE_TYPE_SWIMMING_OPEN_WATER -> "游泳"
        ExerciseSessionRecord.EXERCISE_TYPE_STRENGTH_TRAINING,
        ExerciseSessionRecord.EXERCISE_TYPE_WEIGHTLIFTING -> "力量训练"
        ExerciseSessionRecord.EXERCISE_TYPE_YOGA -> "瑜伽"
        ExerciseSessionRecord.EXERCISE_TYPE_HIGH_INTENSITY_INTERVAL_TRAINING -> "HIIT"
        ExerciseSessionRecord.EXERCISE_TYPE_HIKING -> "徒步"
        ExerciseSessionRecord.EXERCISE_TYPE_BADMINTON -> "羽毛球"
        ExerciseSessionRecord.EXERCISE_TYPE_BASKETBALL -> "篮球"
        ExerciseSessionRecord.EXERCISE_TYPE_TABLE_TENNIS -> "乒乓球"
        else -> "运动"
    }

    // --- Real-Time PCM AudioRecord Streaming + WAV Fallback ---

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
        beginAudioRecordStreaming(result)
    }

    @SuppressLint("MissingPermission")
    private fun beginAudioRecordStreaming(result: MethodChannel.Result) {
        cleanupRecorder()
        try {
            val sampleRate = 16000
            val channelConfig = AudioFormat.CHANNEL_IN_MONO
            val audioFormat = AudioFormat.ENCODING_PCM_16BIT
            val minBuffer = AudioRecord.getMinBufferSize(sampleRate, channelConfig, audioFormat)
            if (minBuffer <= 0) {
                result.error("RECORD_FAILED", "设备不支持 16kHz 录音", null)
                return
            }
            val chunkBytes = 3200 // 100ms @ 16kHz, 16-bit mono
            val recorder = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                sampleRate,
                channelConfig,
                audioFormat,
                maxOf(minBuffer, chunkBytes * 2),
            )
            if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                recorder.release()
                result.error("RECORD_FAILED", "无法初始化麦克风", null)
                return
            }

            val output = ByteArrayOutputStream()
            audioRecord = recorder
            pcmBuffer = output
            isRecording = true
            recorder.startRecording()

            val maxPcmBytes = sampleRate * 2 * 60 // 60 seconds cap
            val thread = Thread({
                val readBuf = ByteArray(chunkBytes)
                while (isRecording) {
                    val read = try {
                        recorder.read(readBuf, 0, readBuf.size)
                    } catch (_: Throwable) {
                        break
                    }
                    if (read < 0) break
                    if (read == 0) continue
                    val slice = readBuf.copyOf(read)
                    synchronized(output) {
                        if (output.size() + read <= maxPcmBytes) {
                            output.write(slice, 0, read)
                        }
                    }
                    val level = computeNormalizedRms(slice)
                    val pcmB64 = Base64.encodeToString(slice, Base64.NO_WRAP)
                    mainHandler.post {
                        // A queued event may belong to a previous hold. Any
                        // final read is still present in that hold's WAV.
                        if (audioRecord !== recorder) return@post
                        voiceEventSink?.success(
                            mapOf(
                                "event" to "chunk",
                                "level" to level,
                                "pcm_base64" to pcmB64,
                            ),
                        )
                    }
                }
            }, "FitRelayVoiceStream")
            recordingThread = thread
            thread.start()
            result.success(true)
        } catch (error: Throwable) {
            cleanupRecorder()
            result.error("RECORD_FAILED", "无法启动录音，请检查麦克风权限后重试", error.message)
        }
    }

    private fun computeNormalizedRms(pcm16: ByteArray): Double {
        val sampleCount = pcm16.size / 2
        if (sampleCount == 0) return 0.0
        var sumSq = 0.0
        var i = 0
        while (i + 1 < pcm16.size) {
            val lo = pcm16[i].toInt() and 0xFF
            val hi = pcm16[i + 1].toInt()
            val sample = ((hi shl 8) or lo).toShort().toDouble() / 32768.0
            sumSq += sample * sample
            i += 2
        }
        val rms = sqrt(sumSq / sampleCount)
        return (rms * 4.2).coerceIn(0.0, 1.0)
    }

    private fun handleStopRecording(result: MethodChannel.Result) {
        val recorder = audioRecord
        val output = pcmBuffer
        val thread = recordingThread
        isRecording = false
        audioRecord = null
        pcmBuffer = null
        recordingThread = null

        if (recorder == null || output == null) {
            result.error("NOT_RECORDING", "当前没有正在进行的录音", null)
            return
        }
        try {
            recorder.stop()
        } catch (_: Throwable) {
        }
        try {
            thread?.join(600)
        } catch (_: Throwable) {
        }
        try {
            recorder.release()
        } catch (_: Throwable) {
        }

        val pcmBytes = synchronized(output) { output.toByteArray() }
        if (pcmBytes.size < 3200) {
            result.error("TOO_SHORT", "说话时间太短，请再试一次", null)
            return
        }
        val wavBytes = wrapPcmAsWav(pcmBytes, sampleRate = 16000, channels = 1, bitsPerSample = 16)
        val encoded = Base64.encodeToString(wavBytes, Base64.NO_WRAP)
        result.success(
            mapOf(
                "audio_base64" to encoded,
                "mime_type" to "audio/wav",
            ),
        )
    }

    private fun wrapPcmAsWav(
        pcmData: ByteArray,
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int,
    ): ByteArray {
        val byteRate = sampleRate * channels * bitsPerSample / 8
        val blockAlign = channels * bitsPerSample / 8
        val totalDataLen = pcmData.size + 36
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt(totalDataLen)
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1) // PCM
        header.putShort(channels.toShort())
        header.putInt(sampleRate)
        header.putInt(byteRate)
        header.putShort(blockAlign.toShort())
        header.putShort(bitsPerSample.toShort())
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(pcmData.size)
        return ByteArray(44 + pcmData.size).also { out ->
            System.arraycopy(header.array(), 0, out, 0, 44)
            System.arraycopy(pcmData, 0, out, 44, pcmData.size)
        }
    }

    private class SingleUseMethodResult(
        private val delegate: MethodChannel.Result,
    ) {
        private val completed = AtomicBoolean(false)

        fun success(value: Any?) {
            if (completed.compareAndSet(false, true)) {
                runCatching { delegate.success(value) }
            }
        }

        fun error(code: String, message: String) {
            if (completed.compareAndSet(false, true)) {
                runCatching { delegate.error(code, message, null) }
            }
        }
    }

    private fun isActivityForegroundAndUsable(): Boolean =
        !isFinishing &&
            !isDestroyed &&
            isInForeground &&
            lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)

    private fun handleOpenExternalUrl(
        url: String,
        result: MethodChannel.Result,
    ) {
        val safeResult = SingleUseMethodResult(result)
        val safeUri = UpdateApkVerifier.parseSafeExternalHttpsUri(url)
        if (safeUri == null) {
            safeResult.error("INVALID_URL", "下载链接无效，仅支持安全的 HTTPS 地址")
            return
        }
        if (!isActivityForegroundAndUsable()) {
            safeResult.error("ACTIVITY_UNAVAILABLE", "应用当前不在前台，请返回应用后重试")
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, safeUri).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            safeResult.success(true)
        } catch (_: Throwable) {
            safeResult.error("OPEN_URL_FAILED", "无法打开浏览器下载，请稍后重试")
        }
    }

    private fun handleInstallApk(
        path: String,
        expectedSha256: String,
        result: MethodChannel.Result,
    ) {
        val safeResult = SingleUseMethodResult(result)
        if (isInstallApkInProgress) {
            safeResult.error("INSTALL_IN_PROGRESS", "正在校验并准备安装，请稍候")
            return
        }
        val elapsedSinceLastLaunch = SystemClock.elapsedRealtime() - lastInstallLaunchAtMs
        if (lastInstallLaunchAtMs > 0L && elapsedSinceLastLaunch in 0L until INSTALL_LAUNCH_COOLDOWN_MS) {
            safeResult.error("INSTALL_IN_PROGRESS", "正在打开安装流程，请勿重复点击")
            return
        }
        if (!isActivityForegroundAndUsable()) {
            safeResult.error("ACTIVITY_UNAVAILABLE", "应用当前不在前台，请返回应用后重试安装")
            return
        }

        isInstallApkInProgress = true
        val appContext = applicationContext
        uiScope.launch {
            try {
                val verification = withContext(Dispatchers.IO) {
                    UpdateApkVerifier.verifyCandidateApk(
                        context = appContext,
                        rawPath = path,
                        expectedSha256 = expectedSha256,
                    )
                }

                when (verification) {
                    is UpdateApkVerifier.VerificationResult.Invalid -> {
                        safeResult.error(verification.code, verification.message)
                        return@launch
                    }
                    is UpdateApkVerifier.VerificationResult.Valid -> {
                        // Do not pop up permission settings or installer after the Activity leaves foreground.
                        if (!isActivityForegroundAndUsable()) {
                            safeResult.error(
                                "ACTIVITY_UNAVAILABLE",
                                "应用已退到后台，请返回应用后重试安装",
                            )
                            return@launch
                        }

                        val apkFile = verification.apkFile
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            val settingsIntent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName"),
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            try {
                                startActivity(settingsIntent)
                                lastInstallLaunchAtMs = SystemClock.elapsedRealtime()
                                safeResult.success(mapOf("status" to "permission_required"))
                            } catch (_: Throwable) {
                                safeResult.error("INSTALL_FAILED", "无法打开安装权限设置，请改用浏览器下载")
                            }
                            return@launch
                        }

                        try {
                            val uri = FileProvider.getUriForFile(
                                this@MainActivity,
                                "$packageName.fileprovider",
                                apkFile,
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_ACTIVITY_NEW_TASK,
                                )
                            }
                            startActivity(installIntent)
                            lastInstallLaunchAtMs = SystemClock.elapsedRealtime()
                            safeResult.success(mapOf("status" to "launched"))
                        } catch (_: Throwable) {
                            safeResult.error("INSTALL_FAILED", "无法启动安装界面，请改用浏览器下载")
                        }
                    }
                }
            } catch (cancelled: CancellationException) {
                safeResult.error("INSTALL_CANCELLED", "安装校验已取消，请重试")
                throw cancelled
            } catch (_: Throwable) {
                safeResult.error("INSTALL_FAILED", "安装包校验失败，请稍后重试")
            } finally {
                isInstallApkInProgress = false
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_HEALTH_CONNECT) {
            val callback = pendingHealthPermissionResult ?: return
            val elapsedMs = SystemClock.elapsedRealtime() - healthPermissionRequestStartedAtMs
            val parsedGranted = try {
                val contract = PermissionController.createRequestPermissionResultContract()
                contract.parseResult(resultCode, data)
            } catch (_: Throwable) {
                emptySet()
            }
            uiScope.launch {
                val effectiveGranted = withContext(Dispatchers.IO) {
                    runCatching {
                        val client = HealthConnectClient.getOrCreate(this@MainActivity)
                        getEffectiveGrantedHealthPermissions(client)
                    }.getOrDefault(emptySet())
                } + parsedGranted
                val relevantGranted = effectiveGranted.intersect(healthPermissions)
                val gainedNewPermission = relevantGranted.any { it !in healthPermissionInitialGranted }
                if (relevantGranted.containsAll(healthPermissions) || gainedNewPermission) {
                    pendingHealthPermissionResult = null
                    healthPermissionInitialGranted = emptySet()
                    callback.success(healthPermissionResultMap(effectiveGranted))
                } else if (elapsedMs < HEALTH_DIALOG_FAST_DISMISS_MS) {
                    launchHealthPermissionSettingsForResult(callback)
                } else {
                    pendingHealthPermissionResult = null
                    healthPermissionInitialGranted = emptySet()
                    callback.success(healthPermissionResultMap(effectiveGranted))
                }
            }
        } else if (requestCode == REQUEST_HEALTH_CONNECT_SETTINGS) {
            val callback = pendingHealthPermissionResult ?: return
            pendingHealthPermissionResult = null
            healthPermissionInitialGranted = emptySet()
            uiScope.launch {
                val effectiveGranted = withContext(Dispatchers.IO) {
                    runCatching {
                        val client = HealthConnectClient.getOrCreate(this@MainActivity)
                        getEffectiveGrantedHealthPermissions(client)
                    }.getOrDefault(emptySet())
                }
                callback.success(healthPermissionResultMap(effectiveGranted, openedSettings = true))
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_POST_NOTIFICATIONS) {
            markNotificationPermissionAsked()
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                WorkoutNotificationManager.repostLastIfAny(this)
            }
            return
        }
        if (requestCode == REQUEST_HEALTH_CONNECT_PERMISSIONS) {
            val callback = pendingHealthPermissionResult ?: return
            val elapsedMs = SystemClock.elapsedRealtime() - healthPermissionRequestStartedAtMs
            val grantedFromResults = buildSet {
                for (i in permissions.indices) {
                    if (i < grantResults.size && grantResults[i] == PackageManager.PERMISSION_GRANTED) {
                        add(permissions[i])
                    }
                }
            }
            uiScope.launch {
                val effectiveGranted = withContext(Dispatchers.IO) {
                    runCatching {
                        val client = HealthConnectClient.getOrCreate(this@MainActivity)
                        getEffectiveGrantedHealthPermissions(client)
                    }.getOrDefault(emptySet())
                } + grantedFromResults
                val relevantGranted = effectiveGranted.intersect(healthPermissions)
                val gainedNewPermission = relevantGranted.any { it !in healthPermissionInitialGranted }
                if (relevantGranted.containsAll(healthPermissions) || gainedNewPermission) {
                    pendingHealthPermissionResult = null
                    healthPermissionInitialGranted = emptySet()
                    callback.success(healthPermissionResultMap(effectiveGranted))
                } else if (elapsedMs < HEALTH_DIALOG_FAST_DISMISS_MS) {
                    launchHealthPermissionSettingsForResult(callback)
                } else {
                    pendingHealthPermissionResult = null
                    healthPermissionInitialGranted = emptySet()
                    callback.success(healthPermissionResultMap(effectiveGranted))
                }
            }
            return
        }
        if (requestCode != REQUEST_RECORD_AUDIO) return
        val callback = pendingRecordStartResult ?: return
        pendingRecordStartResult = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (granted) {
            beginAudioRecordStreaming(callback)
        } else {
            callback.error("PERMISSION_DENIED", "需要麦克风权限才能使用语音输入", null)
        }
    }

    private fun cleanupRecorder() {
        // A press may end while the system microphone permission sheet is
        // open. Consume that request now so a late grant cannot start capture.
        val pending = pendingRecordStartResult
        pendingRecordStartResult = null
        pending?.error("CANCELLED", "已取消语音输入", null)
        isRecording = false
        val recorder = audioRecord
        val thread = recordingThread
        audioRecord = null
        recordingThread = null
        pcmBuffer = null
        if (recorder != null) {
            try {
                recorder.stop()
            } catch (_: Throwable) {
            }
            try {
                thread?.join(300)
            } catch (_: Throwable) {
            }
            try {
                recorder.release()
            } catch (_: Throwable) {
            }
        }
    }

    // Both Flutter (workout screen) and Android (minimized or locked)
    // can observe zero. Serialize the two callbacks on the main thread.
    private fun playCompletionSound(deadline: Long?, result: MethodChannel.Result? = null) {
        if (isFinishing || isDestroyed) {
            result?.error("SOUND_FAILED", "训练页面已关闭", null)
            return
        }
        val cue = cueGate.start(deadline) { played ->
            if (played) result?.success(null)
            else result?.error("SOUND_FAILED", "无法播放计时结束提示音", null)
        } ?: return
        if (deadline != null) {
            WorkoutNotificationManager.timerEnded(this, deadline, !isInForeground)
        }
        try {
            soundExecutor.execute {
                val played = synchronized(soundLock) {
                    !isSoundReleased && WorkoutCueGate.playWithRetry { playCompletionTone() }
                }
                mainHandler.post { cue.complete(played) }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            cue.complete(false)
        }
    }

    private fun playCompletionTone(): Boolean {
        return try {
            val track = completionTrack ?: staticTrack(
                RestTimerSoundGenerator.generateCompletionTonePcm(),
                RestTimerSoundGenerator.SAMPLE_RATE_HZ,
                AudioAttributes.USAGE_MEDIA,
            ).also { completionTrack = it }
            if (track.playState != AudioTrack.PLAYSTATE_STOPPED) track.stop()
            check(track.reloadStaticData() == AudioTrack.SUCCESS)
            track.play()
            check(track.playState == AudioTrack.PLAYSTATE_PLAYING)
            true
        } catch (_: RuntimeException) {
            releaseAudioTrackSafely(completionTrack)
            completionTrack = null
            false
        }
    }

    private fun createTickTrack(
        frequencyHz: Double,
        durationMs: Int,
        decaySeconds: Double,
        amplitude: Double,
    ): AudioTrack {
        val sampleRate = 22050
        val sampleCount = (sampleRate * durationMs) / 1000
        val attackSamples = maxOf(1, (sampleRate * 0.0012).toInt())
        val pcm = ShortArray(sampleCount)
        for (i in 0 until sampleCount) {
            val t = i.toDouble() / sampleRate
            val attack = if (i < attackSamples) i.toDouble() / attackSamples else 1.0
            val envelope = attack * exp(-t / decaySeconds)
            val sample = sin(2.0 * PI * frequencyHz * t) * envelope * amplitude
            pcm[i] = (sample.coerceIn(-1.0, 1.0) * Short.MAX_VALUE).toInt().toShort()
        }
        return staticTrack(pcm, sampleRate, AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
    }

    private fun staticTrack(pcm: ShortArray, sampleRate: Int, usage: Int): AudioTrack {
        val attributes = AudioAttributes.Builder()
            .setUsage(usage)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val format = AudioFormat.Builder()
            .setSampleRate(sampleRate)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
            .build()
        val track = AudioTrack.Builder()
            .setAudioAttributes(attributes)
            .setAudioFormat(format)
            .setBufferSizeInBytes(pcm.size * 2)
            .setTransferMode(AudioTrack.MODE_STATIC)
            .build()
        try {
            // A MODE_STATIC track transitions from STATE_NO_STATIC_DATA only
            // after the first write. Never queue a partial or empty cue.
            check(track.write(pcm, 0, pcm.size) == pcm.size)
            check(track.state == AudioTrack.STATE_INITIALIZED)
            return track
        } catch (error: RuntimeException) {
            releaseAudioTrackSafely(track)
            throw error
        }
    }

    private fun playRestTick(isTock: Boolean, isFinalCountdown: Boolean) {
        synchronized(soundLock) {
            if (isSoundReleased) return
            try {
                val track = when {
                    isFinalCountdown -> finalTickTrack ?: createTickTrack(
                        frequencyHz = 1560.0,
                        durationMs = 40,
                        decaySeconds = 0.012,
                        amplitude = 0.48,
                    ).also { finalTickTrack = it }
                    isTock -> tockTrack ?: createTickTrack(
                        frequencyHz = 880.0,
                        durationMs = 24,
                        decaySeconds = 0.0065,
                        amplitude = 0.32,
                    ).also { tockTrack = it }
                    else -> tickTrack ?: createTickTrack(
                        frequencyHz = 1180.0,
                        durationMs = 24,
                        decaySeconds = 0.006,
                        amplitude = 0.35,
                    ).also { tickTrack = it }
                }
                if (track.playState == AudioTrack.PLAYSTATE_PLAYING) {
                    track.stop()
                }
                track.reloadStaticData()
                track.play()
            } catch (_: Throwable) {
            }
        }
    }

    private fun releaseAudioTrackSafely(track: AudioTrack?) {
        if (track == null) return
        try {
            if (track.state == AudioTrack.STATE_INITIALIZED &&
                track.playState != AudioTrack.PLAYSTATE_STOPPED
            ) {
                track.stop()
            }
        } catch (_: Throwable) {
        }
        try {
            track.release()
        } catch (_: Throwable) {
        }
    }

    private fun releaseSoundTracks() {
        synchronized(soundLock) {
            isSoundReleased = true
            listOf(tickTrack, tockTrack, finalTickTrack, completionTrack).forEach { track ->
                releaseAudioTrackSafely(track)
            }
            tickTrack = null
            tockTrack = null
            finalTickTrack = null
            completionTrack = null
        }
    }

    private var isInForeground = true

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == WorkoutNotificationReceiver.ACTION_OPEN_WORKOUT) {
            WorkoutNotificationManager.dispatchAction("open_workout")
        }
    }

    override fun onResume() {
        super.onResume()
        isInForeground = true
        WorkoutNotificationManager.clearCompletionAlert(this)
        lastInstallLaunchAtMs = 0L
        workoutDeadline.reconcile()
    }

    override fun onPause() {
        isInForeground = false
        if (isRecording) cleanupRecorder()
        super.onPause()
    }

    override fun onDestroy() {
        pendingCue = null
        programSpeech?.shutdown()
        programSpeech = null
        workoutDeadline.cancel()
        cueGate.clear()
        WorkoutNotificationManager.onAction = null
        WorkoutNotificationManager.cancelAll(this)
        releaseSoundTracks()
        soundExecutor.shutdownNow()
        cleanupRecorder()
        uiScope.cancel()
        super.onDestroy()
    }

    private fun hasAskedNotificationPermission(): Boolean =
        getSharedPreferences(PREFS_WORKOUT_NOTIFICATION, MODE_PRIVATE)
            .getBoolean(KEY_POST_NOTIFICATIONS_ASKED, false)

    private fun markNotificationPermissionAsked() {
        getSharedPreferences(PREFS_WORKOUT_NOTIFICATION, MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_POST_NOTIFICATIONS_ASKED, true)
            .apply()
    }

    companion object {
        private const val REQUEST_RECORD_AUDIO = 4202
        private const val REQUEST_HEALTH_CONNECT = 4203
        private const val REQUEST_HEALTH_CONNECT_PERMISSIONS = 4204
        private const val REQUEST_HEALTH_CONNECT_SETTINGS = 4205
        private const val REQUEST_POST_NOTIFICATIONS = 4206
        private const val HEALTH_DIALOG_FAST_DISMISS_MS = 1200L
        private const val INSTALL_LAUNCH_COOLDOWN_MS = 1200L
        private const val PREFS_WORKOUT_NOTIFICATION = "fitrelay_workout_notification_prefs"
        private const val KEY_POST_NOTIFICATIONS_ASKED = "post_notifications_asked_once"
    }
}
