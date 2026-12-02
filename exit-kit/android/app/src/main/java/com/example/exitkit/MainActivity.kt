package com.example.exitkit

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat

class MainActivity : AppCompatActivity() {

    private lateinit var statusText: TextView
    private lateinit var errorText: TextView
    private lateinit var authKeyInput: EditText
    private lateinit var batteryText: TextView
    private lateinit var batteryButton: Button

    private val statusListener = StatusBus.Listener { show(it) }

    // The key typed while the consent screen or a permission prompt is open.
    private var pendingKey: String? = null

    private val consent =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
            val key = pendingKey
            if (result.resultCode == Activity.RESULT_OK && key != null) {
                askNotificationsThenStart(key)
            } else {
                pendingKey = null
            }
        }

    private val notifications =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) {
            // Sharing works without the permission, but Android then hides
            // the notification, so the user cannot see or stop sharing from
            // the notification shade. Start either way and keep the in-app
            // controls.
            pendingKey?.let { startSharing(it) }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setExitKitContent(R.layout.activity_main)

        statusText = findViewById(R.id.status_text)
        errorText = findViewById(R.id.error_text)
        authKeyInput = findViewById(R.id.auth_key)
        batteryText = findViewById(R.id.battery_text)
        batteryButton = findViewById(R.id.battery_button)

        findViewById<Button>(R.id.start_button).setOnClickListener { onStartClicked() }
        findViewById<Button>(R.id.stop_button).setOnClickListener { ExitNodeService.stop(this) }
        findViewById<Button>(R.id.leave_button).setOnClickListener { confirmLeave() }
        findViewById<Button>(R.id.review_consent_button).setOnClickListener {
            startActivity(Intent(this, ConsentActivity::class.java))
        }
        batteryButton.setOnClickListener {
            // Opens the list of apps and their battery optimization setting.
            // Asking directly with ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
            // needs a permission that Google Play only allows for some kinds
            // of apps; see the README.
            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
    }

    override fun onStart() {
        super.onStart()
        StatusBus.add(statusListener)
        if (StatusBus.last == null) show(ExitNodeService.node(this).current())
        showBattery()
    }

    override fun onStop() {
        StatusBus.remove(statusListener)
        super.onStop()
    }

    private fun onStartClicked() {
        val key = authKeyInput.text.toString().trim()
        if (key.isEmpty() && !ExitNodeService.node(this).hasState()) {
            authKeyInput.error = getString(R.string.main_need_key)
            return
        }
        pendingKey = key
        if (!Consent.isGiven(this)) {
            consent.launch(Intent(this, ConsentActivity::class.java))
            return
        }
        askNotificationsThenStart(key)
    }

    private fun askNotificationsThenStart(key: String) {
        val granted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (granted) {
            startSharing(key)
        } else {
            notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    private fun startSharing(key: String) {
        pendingKey = null
        // The key is used once; do not keep it on screen or on disk.
        authKeyInput.text.clear()
        ExitNodeService.start(this, key)
    }

    private fun confirmLeave() {
        AlertDialog.Builder(this)
            .setMessage(R.string.main_leave_confirm)
            .setPositiveButton(R.string.main_leave) { _, _ -> ExitNodeService.leave(this) }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun show(status: exitnode.Status) {
        val none = getString(R.string.status_none)
        statusText.text = getString(
            R.string.status_line,
            status.state.ifEmpty { exitnode.Exitnode.StateStopped },
            status.nodeID.ifEmpty { none },
            status.online.toString(),
            status.exitApproved.toString(),
        )
        if (status.error.isEmpty()) {
            errorText.visibility = View.GONE
        } else {
            errorText.visibility = View.VISIBLE
            errorText.text = getString(R.string.status_error, status.error)
        }
    }

    private fun showBattery() {
        val pm = getSystemService(PowerManager::class.java)
        val exempt = pm.isIgnoringBatteryOptimizations(packageName)
        batteryText.setText(if (exempt) R.string.main_battery_ok else R.string.main_battery_needed)
        batteryButton.visibility = if (exempt) View.GONE else View.VISIBLE
    }
}
