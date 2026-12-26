package ai.suilian.suilian_ai

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import androidx.core.app.NotificationCompat

class WorkoutNotificationReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_ADD_15S -> {
                WorkoutNotificationManager.dispatchAction("add_15s")
            }
            ACTION_SKIP_REST -> {
                WorkoutNotificationManager.dispatchAction("skip_rest")
            }
            ACTION_REST_COMPLETE_ALARM -> {
                WorkoutNotificationManager.showRestCompleteAlert(
                    context,
                    exerciseName = intent.getStringExtra(EXTRA_EXERCISE_NAME) ?: "下一组",
                )
            }
        }
    }

    companion object {
        const val ACTION_ADD_15S = "ai.suilian.suilian_ai.action.WORKOUT_ADD_15S"
        const val ACTION_SKIP_REST = "ai.suilian.suilian_ai.action.WORKOUT_SKIP_REST"
        const val ACTION_REST_COMPLETE_ALARM = "ai.suilian.suilian_ai.action.REST_COMPLETE"
        const val ACTION_OPEN_WORKOUT = "ai.suilian.suilian_ai.action.OPEN_WORKOUT"
        const val EXTRA_EXERCISE_NAME = "exercise_name"
    }
}

object WorkoutNotificationManager {
    private const val CHANNEL_LIVE_ID = "fitrelay_workout_live_v2"
    private const val CHANNEL_DONE_ID = "fitrelay_rest_done"
    private const val NOTIF_LIVE_ID = 7101
    private const val NOTIF_DONE_ID = 7102

    internal data class LivePayload(
        val exerciseName: String,
        val currentSet: Int,
        val totalSets: Int,
        val loadKg: Double,
        val reps: Int,
        val startedAtMs: Long,
        val restEndsAtMs: Long?,
        val setEndsAtMs: Long?,
        val timedLabel: String?,
        val timedStatus: String?,
    ) {
        val isTimedWork: Boolean
            get() = restEndsAtMs == null && setEndsAtMs != null

        fun completionAlertText(): String = "$exerciseName · 第 $currentSet/$totalSets 组"

        fun finished(deadline: Long): LivePayload? {
            if ((restEndsAtMs ?: setEndsAtMs) != deadline) return null
            val timed = isTimedWork
            val label = if (timed) {
                val target = timedLabel.orEmpty().trimStart().removePrefix("目标 ").trim()
                if (target.isEmpty()) "待记录" else "待记录 · $target"
            } else {
                timedLabel
            }
            return copy(
                restEndsAtMs = null,
                setEndsAtMs = null,
                timedStatus = if (timed) "目标达成" else timedStatus,
                timedLabel = label,
            )
        }
    }

    @Volatile
    private var lastPayload: LivePayload? = null

    @Volatile
    var onAction: ((String) -> Unit)? = null

    fun dispatchAction(action: String) {
        onAction?.invoke(action)
    }

    fun repostLastIfAny(context: Context) {
        val p = lastPayload ?: return
        updateLive(
            context = context,
            exerciseName = p.exerciseName,
            currentSet = p.currentSet,
            totalSets = p.totalSets,
            loadKg = p.loadKg,
            reps = p.reps,
            startedAtMs = p.startedAtMs,
            restEndsAtMs = p.restEndsAtMs,
            setEndsAtMs = p.setEndsAtMs,
            timedLabel = p.timedLabel,
            timedStatus = p.timedStatus,
        )
    }

    private fun createOpenWorkoutPendingIntent(
        context: Context,
        requestCode: Int,
    ): PendingIntent {
        val openIntent = Intent(context, MainActivity::class.java).apply {
            action = WorkoutNotificationReceiver.ACTION_OPEN_WORKOUT
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            context,
            requestCode,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        val live = NotificationChannel(
            CHANNEL_LIVE_ID,
            "训练与休息计时",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "训练中与组间休息的常驻进度提示"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
            lockscreenVisibility = android.app.Notification.VISIBILITY_PRIVATE
        }
        val done = NotificationChannel(
            CHANNEL_DONE_ID,
            "训练与休息计时完成提醒",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "目标达成或组间休息结束时提醒"
            enableVibration(true)
            lockscreenVisibility = android.app.Notification.VISIBILITY_PRIVATE
        }
        nm.createNotificationChannel(live)
        nm.createNotificationChannel(done)
    }

    fun updateLive(
        context: Context,
        exerciseName: String,
        currentSet: Int,
        totalSets: Int,
        loadKg: Double,
        reps: Int,
        startedAtMs: Long,
        restEndsAtMs: Long?,
        setEndsAtMs: Long? = null,
        timedLabel: String? = null,
        timedStatus: String? = null,
    ) {
        lastPayload = LivePayload(
            exerciseName = exerciseName,
            currentSet = currentSet,
            totalSets = totalSets,
            loadKg = loadKg,
            reps = reps,
            startedAtMs = startedAtMs,
            restEndsAtMs = restEndsAtMs,
            setEndsAtMs = setEndsAtMs,
            timedLabel = timedLabel,
            timedStatus = timedStatus,
        )
        ensureChannels(context)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return

        val contentPi = createOpenWorkoutPendingIntent(context, 7100)

        val now = System.currentTimeMillis()
        val isResting = restEndsAtMs != null && restEndsAtMs > now
        val weightLabel = timedLabel ?: if (loadKg > 0.0) {
            val w = if (loadKg % 1.0 == 0.0) loadKg.toInt().toString() else String.format("%.1f", loadKg)
            "$w kg × $reps 次"
        } else {
            "$reps 次"
        }

        val builder = NotificationCompat.Builder(context, CHANNEL_LIVE_ID)
            .setSmallIcon(R.drawable.ic_stat_workout)
            .setColor(0xFFFF6A3D.toInt())
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_WORKOUT)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentIntent(contentPi)
            .setShowWhen(true)
            .setUsesChronometer(true)

        if (isResting && restEndsAtMs != null) {
            nm.cancel(NOTIF_DONE_ID)
            builder
                .setContentTitle("组间休息 · 第 $currentSet/$totalSets 组")
                .setContentText("下一组：$exerciseName $weightLabel")
                .setWhen(restEndsAtMs)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                builder.setChronometerCountDown(true)
            }
            val addIntent = Intent(context, WorkoutNotificationReceiver::class.java).apply {
                action = WorkoutNotificationReceiver.ACTION_ADD_15S
            }
            val addPi = PendingIntent.getBroadcast(
                context,
                7111,
                addIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val skipIntent = Intent(context, WorkoutNotificationReceiver::class.java).apply {
                action = WorkoutNotificationReceiver.ACTION_SKIP_REST
            }
            val skipPi = PendingIntent.getBroadcast(
                context,
                7112,
                skipIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            builder.addAction(0, "+15 秒", addPi)
            builder.addAction(0, "跳过休息", skipPi)
        } else if (setEndsAtMs != null && setEndsAtMs > now) {
            nm.cancel(NOTIF_DONE_ID)
            builder
                .setContentTitle("计时中 · $exerciseName")
                .setContentText("第 $currentSet/$totalSets 组 · $weightLabel")
                .setWhen(setEndsAtMs)
                .setChronometerCountDown(true)
        } else if (timedLabel != null) {
            // A paused or finished set must not display the session's running clock.
            val title = timedStatus ?: "准备计时"
            builder
                .setContentTitle("$title · $exerciseName")
                .setContentText("第 $currentSet/$totalSets 组 · $weightLabel")
                .setUsesChronometer(false)
                .setShowWhen(false)
        } else {
            builder
                .setContentTitle("训练中 · $exerciseName")
                .setContentText("第 $currentSet/$totalSets 组 · $weightLabel")
                .setWhen(startedAtMs)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                builder.setChronometerCountDown(false)
            }
        }

        try {
            nm.notify(NOTIF_LIVE_ID, builder.build())
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS not granted yet.
        }
    }

    fun timerEnded(context: Context, deadline: Long, notify: Boolean) {
        val p = lastPayload ?: return
        val next = p.finished(deadline) ?: return
        lastPayload = next
        repostLastIfAny(context)
        if (notify) showRestCompleteAlert(context, p.completionAlertText(), p.isTimedWork)
    }

    internal fun completionAlertTitle(timed: Boolean): String =
        if (timed) "已到目标时间，记得记录" else "休息完成，准备下一组"

    fun showRestCompleteAlert(context: Context, exerciseName: String, timed: Boolean = false) {
        ensureChannels(context)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        val contentPi = createOpenWorkoutPendingIntent(context, 7120)
        val notif = NotificationCompat.Builder(context, CHANNEL_DONE_ID)
            .setSmallIcon(R.drawable.ic_stat_workout)
            .setColor(0xFF3DD68C.toInt())
            .setAutoCancel(true)
            .setTimeoutAfter(60_000L)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setSilent(true) // One media cue per deadline, with no second notification sound.
            .setContentTitle(completionAlertTitle(timed))
            .setContentText(exerciseName)
            .setContentIntent(contentPi)
            .build()
        try {
            nm.notify(NOTIF_DONE_ID, notif)
            // A silent notification suppresses its default ringtone *and*
            // vibration. Respect channel settings and let Android apply DND.
            val channel = nm.getNotificationChannel(CHANNEL_DONE_ID)
            if (nm.areNotificationsEnabled() && channel != null &&
                channel.importance > NotificationManager.IMPORTANCE_NONE && channel.shouldVibrate()
            ) {
                vibrateCompletion(context)
            }
        } catch (_: SecurityException) {
        }
    }

    @Suppress("DEPRECATION")
    private fun vibrateCompletion(context: Context) {
        try {
            val vibrator = context.getSystemService(Vibrator::class.java) ?: return
            val attributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                .build()
            vibrator.vibrate(
                VibrationEffect.createWaveform(longArrayOf(0L, 100L, 80L, 140L), -1),
                attributes,
            )
        } catch (_: RuntimeException) {
            // Haptics are best effort. The independent media cue still plays.
        }
    }

    fun clearCompletionAlert(context: Context) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        nm?.cancel(NOTIF_DONE_ID)
    }

    fun cancelAll(context: Context) {
        lastPayload = null
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        nm.cancel(NOTIF_LIVE_ID)
        nm.cancel(NOTIF_DONE_ID)
    }
}
