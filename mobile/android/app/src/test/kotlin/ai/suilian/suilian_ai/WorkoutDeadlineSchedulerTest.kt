package ai.suilian.suilian_ai

import android.app.AlarmManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WorkoutDeadlineSchedulerTest {
    private class FakeClock : WorkoutDeadlineScheduler.Clock {
        var time = 0L
        var timer: Runnable? = null
        var delayMs = 0L
        var alarm: AlarmManager.OnAlarmListener? = null
        var armed = mutableListOf<Long>()

        override fun now() = time
        override fun post(task: Runnable, delay: Long) {
            timer = task
            delayMs = delay
        }
        override fun remove(task: Runnable) {
            if (timer === task) timer = null
        }
        override fun arm(deadline: Long, listener: AlarmManager.OnAlarmListener) {
            alarm = listener
            armed.add(deadline)
        }
        override fun disarm(listener: AlarmManager.OnAlarmListener) {
            if (alarm === listener) alarm = null
        }
        fun fire() {
            val event = alarm!!
            alarm = null
            event.onAlarm()
        }
    }

    private val clock = FakeClock()
    private val emitted = mutableListOf<Long>()
    private val scheduler = WorkoutDeadlineScheduler(clock) { emitted.add(it) }

    @Test fun earlyWakeupRearmsWithoutAnEarlyCue() {
        scheduler.update(50_000L)
        clock.time = 49_130L
        clock.fire()
        assertTrue(emitted.isEmpty())
        assertEquals(listOf(50_000L, 50_000L), clock.armed)
        assertEquals(870L, clock.delayMs)
        val otherCallback = clock.timer!!
        clock.time = 50_000L
        clock.fire()
        otherCallback.run()
        assertEquals(listOf(50_000L), emitted)
        assertNull(clock.alarm)
        assertNull(clock.timer)
    }

    @Test fun skippedOrExtendedWorkNeverPlaysTheOriginalDeadline() {
        scheduler.update(60_000L)
        val stale = clock.alarm!!
        scheduler.update(75_000L)
        clock.time = 60_000L
        stale.onAlarm()
        val latest = clock.timer!!
        scheduler.update(null)
        clock.time = 75_000L
        latest.run()
        assertNull(clock.alarm)
        assertTrue(emitted.isEmpty())
    }

    @Test fun delayedResumeReconcilesOnceWithoutRearmingAnOutstandingAlarm() {
        scheduler.update(60_000L)
        val alarm = clock.alarm!!
        clock.time = 15_000L
        scheduler.reconcile()
        assertEquals(45_000L, clock.delayMs)
        assertEquals(1, clock.armed.size)
        clock.time = 61_000L
        scheduler.reconcile()
        alarm.onAlarm()
        scheduler.reconcile()
        assertEquals(listOf(60_000L), emitted)
    }
}
