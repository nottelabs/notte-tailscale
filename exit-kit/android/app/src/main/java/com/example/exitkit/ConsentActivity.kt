package com.example.exitkit

import android.app.Activity
import android.os.Bundle
import android.widget.Button
import androidx.appcompat.app.AppCompatActivity

/**
 * The prominent disclosure. It is shown before sharing can start, explains in
 * plain words what sharing does, and records an explicit choice.
 *
 * Returns RESULT_OK when the user accepts.
 */
class ConsentActivity : AppCompatActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setExitKitContent(R.layout.activity_consent)

        findViewById<Button>(R.id.consent_accept).setOnClickListener {
            Consent.give(this)
            setResult(Activity.RESULT_OK)
            finish()
        }
        findViewById<Button>(R.id.consent_decline).setOnClickListener {
            setResult(Activity.RESULT_CANCELED)
            finish()
        }
    }
}
