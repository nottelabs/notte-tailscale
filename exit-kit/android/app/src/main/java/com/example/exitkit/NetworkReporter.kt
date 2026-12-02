package com.example.exitkit

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.util.Log
import java.net.NetworkInterface

/**
 * Tells the Tailscale node about the phone's network.
 *
 * Android does not let the node read the interface list or watch for network
 * changes itself, so the app does both and hands the results over, the same
 * way Tailscale's own Android app does.
 */
class NetworkReporter(
    context: Context,
    private val onChange: (defaultInterface: String) -> Unit,
) {
    private val connectivity =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onLinkPropertiesChanged(network: Network, lp: LinkProperties) {
            report(lp.interfaceName ?: "")
        }

        override fun onLost(network: Network) {
            report("")
        }
    }

    fun start() {
        val lp = connectivity.getLinkProperties(connectivity.activeNetwork)
        pushInterfaces()
        onChange(lp?.interfaceName ?: "")
        connectivity.registerDefaultNetworkCallback(callback)
    }

    fun stop() {
        runCatching { connectivity.unregisterNetworkCallback(callback) }
    }

    private fun report(defaultInterface: String) {
        pushInterfaces()
        onChange(defaultInterface)
    }

    companion object {
        private const val TAG = "NetworkReporter"

        /** Sends the current interface list to the node. */
        fun pushInterfaces() {
            try {
                exitnode.Exitnode.setInterfaces(describeInterfaces())
            } catch (e: Exception) {
                Log.w(TAG, "could not list interfaces", e)
            }
        }

        /**
         * One line per interface, in the format exitnode.SetInterfaces reads:
         * `<name> <index> <mtu> <flags> [<address>/<prefix length> ...]`.
         */
        fun describeInterfaces(): String {
            val lines = mutableListOf<String>()
            val all = NetworkInterface.getNetworkInterfaces() ?: return ""
            for (nif in all) {
                // Interfaces can disappear while they are listed.
                val line = runCatching { describe(nif) }.getOrNull() ?: continue
                lines += line
            }
            return lines.joinToString("\n")
        }

        private fun describe(nif: NetworkInterface): String {
            val flags = mutableListOf<String>()
            if (nif.isUp) flags += "up"
            if (nif.isLoopback) flags += "loopback"
            if (nif.isPointToPoint) flags += "pointtopoint"
            if (nif.supportsMulticast()) flags += "multicast"
            if (nif.interfaceAddresses.any { it.broadcast != null }) flags += "broadcast"
            val addrs = nif.interfaceAddresses.mapNotNull { ia ->
                val host = ia.address?.hostAddress ?: return@mapNotNull null
                "$host/${ia.networkPrefixLength}"
            }
            val flagField = if (flags.isEmpty()) "-" else flags.joinToString(",")
            return (listOf(nif.name, nif.index.toString(), nif.mtu.toString(), flagField) + addrs)
                .joinToString(" ")
        }
    }
}
