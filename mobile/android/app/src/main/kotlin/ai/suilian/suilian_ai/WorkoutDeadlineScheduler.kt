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
    private val clock: Clock,
    private val onDue: (Long) -> Unit,
) {
    constructor(context: Context, handler: Handler, onDue: (Long) -> Unit) :
        this(AndroidClock(context, handler), onDue)

    internal interface Clock {
        fun now(): Long
        fun post(task: Runnable, delay: Long)
        fun remove(task: Runnable)
        fun arm(deadline: Long, listener: AlarmManager.OnAlarmListener)
        fun disarm(listener: AlarmManager.OnAlarmListener)
    }

    private class AndroidClock(context: Context, val handler: Handler) : Clock {
        private val alarms = context.getSystemService(AlarmManager::class.java)
        override fun now() = System.currentTimeMillis()
        override fun post(task: Runnable, delay: Long) { handler.postDelayed(task, delay) }
        override fun remove(task: Runnable) { handler.removeCallbacks(task) }

        // Listener-based exact alarms require no special exact alarm permission.
        @SuppressLint("ScheduleExactAlarm")
        override fun arm(deadline: Long, listener: AlarmManager.OnAlarmListener) {
            try {
                alarms?.setExact(AlarmManager.RTC_WAKEUP, deadline, "FitRelay:workout", listener, handler)
            } catch (_: RuntimeException) {
                // Some devices restrict wakeups. Keep the handler and resume check.
            }
        }

        override fun disarm(listener: AlarmManager.OnAlarmListener) {
            try {
                alarms?.cancel(listener)
            } catch (_: RuntimeException) {
                // A late listener is harmless because Due checks object identity.
            }
        }
    }

    private var pending: Due? = null

    private inner class Due(val deadline: Long) : Runnable, AlarmManager.OnAlarmListener {
        override fun onAlarm() = checkTime(consumedAlarm = true)
        override fun run() = checkTime(consumedAlarm = false)

        private fun checkTime(consumedAlarm: Boolean) {
            if (pending !== this) return
            val remaining = deadline - clock.now()
            if (remaining > 0) {
                clock.remove(this)
                clock.post(this, remaining)
                // An early one-shot wakeup (e.g. after a clock correction)
                // was consumed. A handler alone would stop in deep sleep.
                if (consumedAlarm) clock.arm(deadline, this)
                return
            }
            cancel()
            onDue(deadline)
        }
    }

    fun update(deadline: Long?) {
        if (deadline == pending?.deadline) return
        cancel()
        if (deadline == null) return
        val task = Due(deadline)
        pending = task
        clock.post(task, maxOf(0L, deadline - clock.now()))
        clock.arm(deadline, task)
    }

    fun reconcile() {
        pending?.run()
    }

    fun cancel() {
        val task = pending ?: return
        pending = null
        clock.remove(task)
        clock.disarm(task)
    }
}
