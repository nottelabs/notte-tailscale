package com.example.exitkit

import android.os.Handler
import android.os.Looper
import java.util.concurrent.CopyOnWriteArraySet

/**
 * Passes the node's status from the service to whatever screen is showing.
 *
 * This is also the place to tell your backend the node ID: once a status has
 * a node ID and exitApproved is true, your backend can start Notte sessions
 * with that node ID as their exit_node.
 */
object StatusBus {
    fun interface Listener {
        fun onStatus(status: exitnode.Status)
    }

    private val main = Handler(Looper.getMainLooper())
    private val listeners = CopyOnWriteArraySet<Listener>()

    @Volatile
    var last: exitnode.Status? = null
        private set

    /** Called from any thread; listeners run on the main thread. */
    fun post(status: exitnode.Status) {
        last = status
        main.post { listeners.forEach { it.onStatus(status) } }
    }

    fun add(listener: Listener) {
        listeners += listener
        last?.let { listener.onStatus(it) }
    }

    fun remove(listener: Listener) {
        listeners -= listener
    }
}
