package ai.suilian.suilian_ai

import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RestTimerSoundGeneratorTest {
    private val pcm = RestTimerSoundGenerator.generateCompletionTonePcm()
    private fun sample(ms: Int) = RestTimerSoundGenerator.SAMPLE_RATE_HZ * ms / 1000

    @Test
    fun twoDistinctPulsesWithSilenceBetweenAndAfter() {
        assertEquals(sample(340), pcm.size)
        for ((from, to) in listOf(0 to 100, 180 to 320)) {
            val wave = pcm.slice(sample(from) until sample(to))
            assertEquals(0, wave.first().toInt())
            assertEquals(0, wave.last().toInt())
            assertTrue(wave.maxOf { abs(it.toInt()) } in 20000..24000)
            val crossings = wave.zipWithNext().count { (a, b) -> a <= 0 && b > 0 }
            val frequency = crossings * 1000.0 / (to - from)
            assertEquals(if (from == 0) 1040.0 else 1380.0, frequency, 12.0)
        }
        assertTrue((sample(100) until sample(180)).all { pcm[it].toInt() == 0 })
        assertTrue(pcm.drop(sample(320)).all { it.toInt() == 0 })
    }

    @Test
    fun freshReplayIsIndependentOfPreviousBuffer() {
        val copy = RestTimerSoundGenerator.generateCompletionTonePcm()
        pcm.fill(0)
        assertTrue(copy.any { it != 0.toShort() })
        assertTrue(copy.contentEquals(RestTimerSoundGenerator.generateCompletionTonePcm()))
    }
}
