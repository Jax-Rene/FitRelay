package ai.suilian.suilian_ai

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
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
        const val EXTRA_EXERCISE_NAME = "exercise_name"
    }
}

object WorkoutNotificationManager {
    private const val CHANNEL_LIVE_ID = "fitrelay_workout_live_v2"
    private const val CHANNEL_DONE_ID = "fitrelay_rest_done"
    private const val NOTIF_LIVE_ID = 7101
    private const val NOTIF_DONE_ID = 7102

    private data class LivePayload(
        val exerciseName: String,
        val currentSet: Int,
        val totalSets: Int,
        val loadKg: Double,
        val reps: Int,
        val startedAtMs: Long,
        val restEndsAtMs: Long?,
    )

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
            lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
        }
        val done = NotificationChannel(
            CHANNEL_DONE_ID,
            "组间休息完成提醒",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "休息倒计时结束时提醒开始下一组"
            enableVibration(true)
            lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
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
    ) {
        lastPayload = LivePayload(
            exerciseName = exerciseName,
            currentSet = currentSet,
            totalSets = totalSets,
            loadKg = loadKg,
            reps = reps,
            startedAtMs = startedAtMs,
            restEndsAtMs = restEndsAtMs,
        )
        ensureChannels(context)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return

        val openIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPi = PendingIntent.getActivity(
            context,
            7100,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val now = System.currentTimeMillis()
        val isResting = restEndsAtMs != null && restEndsAtMs > now
        val weightLabel = if (loadKg > 0.0) {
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
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentIntent(contentPi)
            .setShowWhen(true)
            .setUsesChronometer(true)

        if (isResting && restEndsAtMs != null) {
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
        } else {
            nm.cancel(NOTIF_DONE_ID)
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

    fun showRestCompleteAlert(context: Context, exerciseName: String) {
        ensureChannels(context)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        val openIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPi = PendingIntent.getActivity(
            context,
            7120,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notif = NotificationCompat.Builder(context, CHANNEL_DONE_ID)
            .setSmallIcon(R.drawable.ic_stat_workout)
            .setColor(0xFF3DD68C.toInt())
            .setAutoCancel(true)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentTitle("休息完成，准备下一组")
            .setContentText(exerciseName)
            .setContentIntent(contentPi)
            .build()
        try {
            nm.notify(NOTIF_DONE_ID, notif)
        } catch (_: SecurityException) {
        }
    }

    fun cancelAll(context: Context) {
        lastPayload = null
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        nm.cancel(NOTIF_LIVE_ID)
        nm.cancel(NOTIF_DONE_ID)
    }
}
