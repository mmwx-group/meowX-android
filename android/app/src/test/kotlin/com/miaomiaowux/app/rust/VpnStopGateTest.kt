package com.miaomiaowux.app.rust

import java.util.concurrent.CancellationException
import java.util.concurrent.locks.ReentrantLock

// From android/app: kotlinc src/{main,test}/kotlin/com/miaomiaowux/app/rust/VpnStopGate*.kt \
//   -include-runtime -d /tmp/vpn-stop.jar && java -jar /tmp/vpn-stop.jar
private class Fixture {
    var now = 0L
    val events = mutableListOf<String>()
    private val work = mutableListOf<Pair<Long, () -> Unit>>()
    val gate = VpnStopGate(
        ReentrantLock(),
        { events += if (it) "locked" else "unlocked" },
        { ms, task -> work += now + ms to task },
        { events += "destroy" }
    )

    fun advance(ms: Long) {
        val end = now + ms
        while (true) {
            val next = work.minByOrNull { it.first } ?: break
            if (next.first > end) break
            work.remove(next)
            now = next.first
            next.second()
        }
        now = end
    }
}

fun main() {
    with(Fixture()) {
        val stop = gate.stop { events += "cleanup" }
        val again = gate.stop { error("duplicate teardown") }
        check(stop === again)
        val restart = gate.start {
            check(!gate.isStopping)
            events += "start"
        }
        advance(299)
        check(gate.isStopping && !stop.isDone && !restart.isDone)
        advance(1)
        check(stop.isDone && !stop.isCompletedExceptionally && restart.isDone)
        advance(200)
        check(events == listOf("locked", "cleanup", "unlocked", "start"))
    }
    with(Fixture()) {
        val old = gate.generation
        gate.stop {}
        val obsolete = gate.start { events += "stale start" }
        gate.stop {}
        advance(300)
        check(old != gate.generation && obsolete.isCompletedExceptionally)
        advance(100)
        gate.stop {}
        advance(100)
        check(gate.isStopping && "destroy" !in events)
        advance(400)
        check(events == listOf("locked", "unlocked", "locked", "unlocked", "destroy"))
    }
    for (failure in listOf(IllegalStateException("close"), CancellationException("detach"))) {
        with(Fixture()) {
            val stop = gate.stop { throw failure }
            val blocked = gate.start { error("start on failed teardown") }
            advance(300)
            check(!gate.isStopping && stop.isCompletedExceptionally && blocked.isCompletedExceptionally)
            gate.start { events += "retry" }.join()
            advance(200)
            check(events == listOf("locked", "unlocked", "retry"))
        }
    }
    with(Fixture()) {
        check(gate.start { error("bind rejected") }.isCompletedExceptionally)
        val stop = gate.stop {}
        stop.thenRun {
            check(!gate.isStopping)
            gate.start { events += "immediate restart" }.join()
        }
        advance(500)
        check(events == listOf("locked", "unlocked", "immediate restart"))
    }
    check(VpnStopGate.validStopTimestamp(1000, 6000))
    check(!VpnStopGate.validStopTimestamp(1000, 6001))
    check(!VpnStopGate.validStopTimestamp(1000, 999))
    check(!VpnStopGate.validStopTimestamp(0, 100))
    println("VpnStopGate tests passed")
}
