package ai.suilian.suilian_ai

import android.annotation.SuppressLint
import android.app.AlarmManager
import android.content.Context
import android.os.Handler

/**
 * One in-process deadline. The handler covers foreground workouts and the
 * wakeup listener covers screen-off while Android keeps the activity alive.
 * There is no persisted alarm or workout payload after account/logout cleanup.
 */
internal class WorkoutDeadlineScheduler(
    context: Context,
    private val handler: Handler,
    private val onDue: (Long) -> Unit,
) {
    private val alarms = context.getSystemService(AlarmManager::class.java)
    private var pending: Due? = null

    private inner class Due(val deadline: Long) : Runnable, AlarmManager.OnAlarmListener {
        override fun onAlarm() = run()

        override fun run() {
            if (pending !== this) return
            handler.removeCallbacks(this)
            val remaining = deadline - System.currentTimeMillis()
            if (remaining > 0) {
                handler.postDelayed(this, remaining)
                return
            }
            cancel()
            onDue(deadline)
        }
    }

    // Listener-based exact alarms require no special exact alarm permission.
    @SuppressLint("ScheduleExactAlarm")
    fun update(deadline: Long?) {
        if (deadline == pending?.deadline) return
        cancel()
        if (deadline == null) return
        val task = Due(deadline)
        pending = task
        handler.postDelayed(task, maxOf(0L, deadline - System.currentTimeMillis()))
        try {
            alarms?.setExact(AlarmManager.RTC_WAKEUP, deadline, "FitRelay:workout", task, handler)
        } catch (_: RuntimeException) {
            // Some devices restrict wakeups. Keep the handler and resume check.
        }
    }

    fun reconcile() {
        pending?.run()
    }

    fun cancel() {
        val task = pending ?: return
        pending = null
        handler.removeCallbacks(task)
        try {
            alarms?.cancel(task)
        } catch (_: RuntimeException) {
            // A late listener is harmless because Due.run checks object identity.
        }
    }
}
