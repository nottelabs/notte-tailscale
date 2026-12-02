package com.example.exitkit

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * Runs the Tailscale exit node while the user has sharing turned on.
 *
 * A foreground service keeps the process alive while the app is in the
 * background, and its notification tells the user sharing is on. The node
 * itself runs in Go (see ../go/exitnode); this class starts and stops it and
 * passes its status to the UI and the notification.
 */
class ExitNodeService : Service() {

    // The Go calls block (Start waits for the node to join), so they run on
    // their own thread, one at a time.
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val stopGeneration = AtomicInteger()
    private var network: NetworkReporter? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP, ACTION_LEAVE -> {
                val leave = intent.action == ACTION_LEAVE
                if (leave) Consent.withdraw(this)
                cancelPendingStarts()
                worker.execute {
                    stopNode(leave)
                    main.post { stopEverything(startId) }
                }
                return START_NOT_STICKY
            }
        }

        // ACTION_START, or a null intent when Android restarts the service
        // after killing the process (START_STICKY below).
        if (!Consent.isGiven(this)) {
            Log.w(TAG, "not starting: no consent")
            stopSelf()
            return START_NOT_STICKY
        }
        // Android requires startForeground within a few seconds of
        // startForegroundService, so do it before anything slow.
        goForeground(getString(R.string.notification_starting))

        val authKey = intent?.getStringExtra(EXTRA_AUTH_KEY) ?: ""
        val generation = stopGeneration.get()
        worker.execute { startNode(authKey, startId, generation) }
        return START_STICKY
    }

    override fun onDestroy() {
        cancelPendingStarts()
        worker.execute { stopNode(leave = false) }
        worker.shutdown()
        super.onDestroy()
    }

    private fun cancelPendingStarts() {
        stopGeneration.incrementAndGet()
        node(this).cancelStart()
    }

    private fun startNode(authKey: String, startId: Int, generation: Int) {
        if (generation != stopGeneration.get()) return
        val node = node(this)
        if (network != null) {
            publish(node.current())
            return
        }
        if (authKey.isEmpty() && !node.hasState()) {
            publish(errorStatus(getString(R.string.main_need_key)))
            main.post { stopEverything(startId) }
            return
        }
        val reporter = NetworkReporter(this) { iface -> node.networkChanged(iface) }
        reporter.start()
        network = reporter
        try {
            node.start(authKey) { status ->
                // Stop may arrive just before Go installs the cancellation hook.
                if (generation != stopGeneration.get()) {
                    node.cancelStart()
                } else {
                    publish(status)
                }
            }
        } catch (e: Exception) {
            reporter.stop()
            network = null
            if (generation == stopGeneration.get()) {
                Log.w(TAG, "start failed", e)
                main.post { stopEverything(startId) }
            }
        }
    }

    private fun stopNode(leave: Boolean) {
        network?.stop()
        network = null
        val node = node(this)
        try {
            if (leave) node.leave() else node.stop()
        } catch (e: Exception) {
            Log.w(TAG, "stop failed", e)
        }
        publish(node.current())
    }

    private fun stopEverything(startId: Int) {
        if (stopSelfResult(startId)) {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        }
    }

    private fun publish(status: exitnode.Status) {
        StatusBus.post(status)
        main.post { updateNotification(status) }
    }

    private fun updateNotification(status: exitnode.Status) {
        val text = when {
            status.error.isNotEmpty() -> getString(R.string.notification_error, status.error)
            status.state == exitnode.Exitnode.StateRunning && status.online && status.exitApproved ->
                getString(R.string.notification_running)
            status.state == exitnode.Exitnode.StateStarting -> getString(R.string.notification_starting)
            status.state == exitnode.Exitnode.StateStopped -> return
            else -> getString(R.string.notification_waiting)
        }
        getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, buildNotification(text))
    }

    private fun goForeground(text: String) {
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        } else {
            0
        }
        ServiceCompat.startForeground(this, NOTIFICATION_ID, buildNotification(text), type)
    }

    private fun buildNotification(text: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            this, 1,
            Intent(this, ExitNodeService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(getString(R.string.notification_title))
            .setContentText(text)
            .setContentIntent(open)
            .addAction(0, getString(R.string.notification_stop), stop)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }

    private fun createChannel() {
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.notification_channel),
            NotificationManager.IMPORTANCE_LOW,
        )
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    private fun errorStatus(message: String): exitnode.Status =
        exitnode.Status().apply {
            state = exitnode.Exitnode.StateError
            error = message
        }

    companion object {
        private const val TAG = "ExitNodeService"
        private const val CHANNEL_ID = "sharing"
        private const val NOTIFICATION_ID = 1

        const val ACTION_START = "com.example.exitkit.START"
        const val ACTION_STOP = "com.example.exitkit.STOP"
        const val ACTION_LEAVE = "com.example.exitkit.LEAVE"
        const val EXTRA_AUTH_KEY = "auth_key"

        // Change this to a name that helps you recognize the device in the
        // Tailscale admin console. Sessions name the node by its node ID, so
        // the hostname does not need to be unique.
        private const val HOSTNAME = "android-exit"

        @Volatile
        private var instance: exitnode.Node? = null

        /** The process's single node. Its identity lives in the app's files. */
        fun node(context: Context): exitnode.Node =
            instance ?: synchronized(this) {
                instance ?: exitnode.Exitnode.newNode(
                    File(context.filesDir, "tailscale").path,
                    HOSTNAME,
                ).also {
                    val controlUrl = context.getString(R.string.exit_node_control_url)
                    if (controlUrl.isNotEmpty()) it.setControlURL(controlUrl)
                    instance = it
                }
            }

        /**
         * Starts sharing. [authKey] is the one-time key your backend obtained;
         * pass "" once the node has joined (see [exitnode.Node.hasState]).
         */
        fun start(context: Context, authKey: String) {
            val intent = Intent(context, ExitNodeService::class.java)
                .setAction(ACTION_START)
                .putExtra(EXTRA_AUTH_KEY, authKey)
            ContextCompat.startForegroundService(context, intent)
        }

        /** Stops sharing and keeps the node's identity. */
        fun stop(context: Context) {
            context.startService(Intent(context, ExitNodeService::class.java).setAction(ACTION_STOP))
        }

        /** Stops sharing, removes the node from the tailnet and forgets it. */
        fun leave(context: Context) {
            context.startService(Intent(context, ExitNodeService::class.java).setAction(ACTION_LEAVE))
        }
    }
}
