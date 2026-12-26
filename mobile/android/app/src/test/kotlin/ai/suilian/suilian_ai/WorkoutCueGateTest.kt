package ai.suilian.suilian_ai

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WorkoutCueGateTest {
    @Test fun overlappingDeadlineSourcesShareAResultAndNeverReportEarlySuccess() {
        val gate = WorkoutCueGate()
        val result = mutableListOf<Boolean>()
        val native = gate.start(42000L)!!
        assertNull(gate.start(42000L) { result.add(it) })
        assertTrue(result.isEmpty())
        native.complete(false)
        native.complete(true)
        assertEquals(listOf(false), result)
        assertNull(gate.start(42000L) { result.add(it) })
        assertEquals(listOf(false, false), result)
        assertNotNull(gate.start(42001L))
    }

    @Test fun flutterFirstAndAccountReset() {
        val gate = WorkoutCueGate()
        var count = 0
        val first = gate.start(90L) { if (it) count++ }!!
        assertNull(gate.start(90L))
        first.complete(true)
        assertEquals(1, count)
        assertNull(gate.start(90L))
        gate.clear()
        assertNotNull(gate.start(90L))
    }

    @Test fun retriesOnlyOnceOnAudioTrackFailure() {
        var n = 0
        assertTrue(WorkoutCueGate.playWithRetry { ++n == 2 })
        assertEquals(2, n)
        assertTrue(WorkoutCueGate.playWithRetry { ++n == 3 })
        assertEquals(3, n)
        assertFalse(WorkoutCueGate.playWithRetry { ++n == 6 })
        assertEquals(5, n)
    }
}
