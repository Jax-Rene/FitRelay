package ai.suilian.suilian_ai

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

/** Two short pulses with a silent gap, distinct from the optional countdown ticks. */
internal object RestTimerSoundGenerator {
    const val SAMPLE_RATE_HZ = 22050

    private fun samples(ms: Int) = SAMPLE_RATE_HZ * ms / 1000

    fun generateCompletionTonePcm(): ShortArray {
        val pcm = ShortArray(samples(340))
        fun pulse(offsetMs: Int, lengthMs: Int, hz: Double) {
            val offset = samples(offsetMs)
            val count = samples(lengthMs)
            for (i in 0 until count) {
                // A raised cosine on both edges avoids clicks, including after a replay.
                val ramp = minOf(1.0, i.toDouble() / samples(10), (count - i - 1.0) / samples(24))
                val gain = 0.68 * (1 - cos(PI * ramp)) / 2
                val wave = sin(2.0 * PI * hz * i / SAMPLE_RATE_HZ)
                pcm[offset + i] = (Short.MAX_VALUE * gain * wave).roundToInt().toShort()
            }
        }
        pulse(0, 100, 1040.0)
        pulse(180, 140, 1380.0)
        return pcm
    }
}
