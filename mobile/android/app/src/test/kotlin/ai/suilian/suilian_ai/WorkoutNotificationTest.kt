package ai.suilian.suilian_ai

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WorkoutNotificationTest {
    private fun payload(
        exerciseName: String = "卧推",
        currentSet: Int = 2,
        totalSets: Int = 4,
        loadKg: Double = 60.0,
        reps: Int = 8,
        startedAtMs: Long = 10_000L,
        restEndsAtMs: Long? = null,
        setEndsAtMs: Long? = null,
        timedLabel: String? = null,
        timedStatus: String? = null,
    ) = WorkoutNotificationManager.LivePayload(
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

    @Test fun ignoresWrongOrStaleDeadline() {
        val rest = payload(restEndsAtMs = 50_000L)
        assertNull(rest.finished(49_999L))
        assertNull(rest.finished(50_001L))

        val timed = payload(
            exerciseName = "平板支撑",
            setEndsAtMs = 60_000L,
            timedLabel = "目标 60 秒",
            timedStatus = "计时中",
        )
        assertNull(timed.finished(59_999L))
    }

    @Test fun ignoresPausedAndDuplicateCompletion() {
        val paused = payload(
            exerciseName = "平板支撑",
            timedLabel = "00:30",
            timedStatus = "已暂停",
        )
        assertFalse(paused.isTimedWork)
        assertNull(paused.finished(60_000L))

        val restDone = payload(restEndsAtMs = 50_000L).finished(50_000L)
        assertNotNull(restDone)
        assertNull(restDone!!.finished(50_000L))

        val timedDone = payload(
            exerciseName = "平板支撑",
            setEndsAtMs = 60_000L,
            timedLabel = "目标 60 秒",
            timedStatus = "计时中",
        ).finished(60_000L)
        assertNotNull(timedDone)
        assertNull(timedDone!!.finished(60_000L))
    }

    @Test fun completedRestKeepsNextGroupPayload() {
        val active = payload(
            exerciseName = "卧推",
            currentSet = 2,
            totalSets = 4,
            loadKg = 60.0,
            reps = 8,
            startedAtMs = 10_000L,
            restEndsAtMs = 50_000L,
        )
        assertFalse(active.isTimedWork)
        assertEquals("卧推 · 第 2/4 组", active.completionAlertText())

        val next = active.finished(50_000L)
        assertEquals(active.copy(restEndsAtMs = null, setEndsAtMs = null), next)

        // Rest before a timed set keeps the upcoming timed label and status untouched.
        val restBeforeTimed = payload(
            exerciseName = "平板支撑",
            currentSet = 2,
            totalSets = 3,
            loadKg = 0.0,
            reps = 1,
            restEndsAtMs = 55_000L,
            timedLabel = "目标 60 秒",
            timedStatus = "准备计时",
        )
        assertFalse(restBeforeTimed.isTimedWork)
        val afterRest = restBeforeTimed.finished(55_000L)
        assertEquals(restBeforeTimed.copy(restEndsAtMs = null, setEndsAtMs = null), afterRest)
    }

    @Test fun timedWorkTransitionsToAwaitingLogWithoutTrailingSeparator() {
        val active = payload(
            exerciseName = "平板支撑",
            currentSet = 2,
            totalSets = 3,
            loadKg = 0.0,
            reps = 1,
            setEndsAtMs = 60_000L,
            timedLabel = "目标 60 秒",
            timedStatus = "计时中",
        )
        assertTrue(active.isTimedWork)
        assertEquals("平板支撑 · 第 2/3 组", active.completionAlertText())

        val done = active.finished(60_000L)!!
        assertNull(done.restEndsAtMs)
        assertNull(done.setEndsAtMs)
        assertEquals("目标达成", done.timedStatus)
        assertEquals("待记录 · 60 秒", done.timedLabel)
        assertEquals("平板支撑", done.exerciseName)
        assertEquals(2, done.currentSet)
        assertEquals(3, done.totalSets)

        val noPrefix = active.copy(timedLabel = "45 秒").finished(60_000L)!!
        assertEquals("待记录 · 45 秒", noPrefix.timedLabel)

        for (emptyLabel in listOf(null, "", "   ", "目标 ", "目标   ")) {
            val finished = active.copy(timedLabel = emptyLabel).finished(60_000L)!!
            assertEquals("目标达成", finished.timedStatus)
            assertEquals("待记录", finished.timedLabel)
        }
    }

    @Test fun completionAlertTitleDiffersForRestAndTimed() {
        val restTitle = WorkoutNotificationManager.completionAlertTitle(timed = false)
        val timedTitle = WorkoutNotificationManager.completionAlertTitle(timed = true)
        assertEquals("休息完成，准备下一组", restTitle)
        assertEquals("已到目标时间，记得记录", timedTitle)
        assertNotEquals(restTitle, timedTitle)
    }
}
