package com.miaomiaowux.app.rust

import java.util.concurrent.CompletableFuture
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** Stop completion belongs to the process, even when the Flutter engine detaches. */
internal class VpnStopGate(
    private val lock: ReentrantLock,
    private val persist: (Boolean) -> Unit,
    private val postDelayed: (Long, () -> Unit) -> Unit,
    private val destroyIfIdle: () -> Unit,
) {
    @Volatile
    private var pending: CompletableFuture<Unit>? = null
    val isStopping get() = pending != null

    @Volatile
    var generation = 0L
        private set
    private var destroyGeneration: Long? = null

    fun stop(teardown: () -> Unit): CompletableFuture<Unit> {
        val done = lock.withLock {
            generation++ // Invalidate permission / bind callbacks and starts queued before this stop.
            pending?.let { return it }
            CompletableFuture<Unit>().also { pending = it }
        }
        // Closing a TUN can call back into the plugin. Do not hold runLock here.
        val failure = runCatching {
            persist(true)
            teardown()
        }.exceptionOrNull()
        postDelayed(300L) {
            val stopped = lock.withLock {
                persist(false)
                pending = null
                destroyGeneration = generation
                generation
            }
            if (failure == null) done.complete(Unit) else done.completeExceptionally(failure)
            postDelayed(200L) {
                lock.withLock {
                    if (generation == stopped && destroyGeneration == stopped) destroyIfIdle()
                }
            }
        }
        return done
    }

    /** Only explicit starts wait for teardown. Late callbacks must never restart a stopped VPN. */
    fun start(action: (Long) -> Unit): CompletableFuture<Unit> {
        val (ticket, ready) = lock.withLock {
            generation to (pending ?: CompletableFuture.completedFuture(Unit))
        }
        return ready.thenApply {
            lock.withLock {
                check(ticket == generation) { "VPN start superseded by stop" }
                action(ticket)
                destroyGeneration = null
            }
        }
    }

    companion object {
        fun validStopTimestamp(timestamp: Long, now: Long): Boolean =
            timestamp > 0L && now - timestamp in 0L..5000L
    }
}
