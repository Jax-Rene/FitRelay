package ai.suilian.suilian_ai

/** Main-thread coalescing for the native deadline and Flutter's zero tick. */
internal class WorkoutCueGate {
    private var last: Cue? = null

    internal class Cue(val deadline: Long?) {
        private var played: Boolean? = null
        private val callbacks = mutableListOf<(Boolean) -> Unit>()

        fun listen(callback: ((Boolean) -> Unit)?) {
            if (callback == null) return
            val value = played
            if (value == null) callbacks.add(callback) else callback(value)
        }

        fun complete(success: Boolean) {
            if (played != null) return
            played = success
            callbacks.forEach { it(success) }
            callbacks.clear()
        }
    }

    fun start(deadline: Long?, callback: ((Boolean) -> Unit)? = null): Cue? {
        val current = last
        if (deadline != null && current != null && current.deadline == deadline) {
            current.listen(callback)
            return null
        }
        return Cue(deadline).also {
            last = it
            it.listen(callback)
        }
    }

    fun clear() {
        last = null
    }

    companion object {
        // A route change (e.g. unplugging headphones) may invalidate a cached
        // AudioTrack. The first failed attempt releases it before recreating.
        fun playWithRetry(play: () -> Boolean): Boolean = play() || play()
    }
}
