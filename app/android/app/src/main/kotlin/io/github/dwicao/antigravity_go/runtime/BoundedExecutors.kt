package io.github.dwicao.antigravity_go.runtime

import java.util.concurrent.ExecutorService
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Shared bounded-pool factory. Replaces ad-hoc `newCachedThreadPool()`
 * sites (unbounded thread growth, never shut down) with named daemon
 * pools sized for this app's concurrency: a handful of long-lived turn
 * loops plus their nested stderr/reader tasks.
 *
 * Pools size core == max so threads grow immediately under burst
 * (with a queue between core and max, nested submissions from pool
 * threads deadlock waiting for a worker that never spawns — the
 * classic ThreadPoolExecutor pitfall). Idle threads expire via
 * core-thread timeout. [core] is only a prestart hint.
 */
object BoundedExecutors {
    fun namedDaemonFactory(prefix: String): ThreadFactory {
        val counter = AtomicInteger(0)
        return ThreadFactory { runnable ->
            Thread(runnable, "$prefix-${counter.incrementAndGet()}").apply {
                isDaemon = true
                priority = Thread.NORM_PRIORITY
            }
        }
    }

    fun newPool(
        name: String,
        core: Int,
        max: Int,
        queueCapacity: Int = 256,
        keepAliveSeconds: Long = 30,
    ): ThreadPoolExecutor = ThreadPoolExecutor(
        // core == max: threads spawn immediately up to max when tasks
        // arrive (see class doc); the queue only absorbs bursts past
        // max concurrent tasks.
        max,
        max,
        keepAliveSeconds,
        TimeUnit.SECONDS,
        LinkedBlockingQueue(queueCapacity),
        namedDaemonFactory(name),
    ).apply {
        allowCoreThreadTimeOut(true)
        // Prestart a couple of workers so first submissions don't pay
        // thread-creation latency on latency-sensitive paths.
        repeat(minOf(core, max)) { prestartCoreThread() }
    }

    /** Pool for short channel-method work (results posted back to main). */
    fun newIoPool(name: String = "agy-io"): ExecutorService =
        newPool(name, core = 2, max = 12, queueCapacity = 256)

    /** Pool that hosts long-lived turn loops and their nested readers. */
    fun newTurnPool(name: String = "agy-turn"): ExecutorService =
        newPool(name, core = 4, max = 48, queueCapacity = 256, keepAliveSeconds = 60)
}
