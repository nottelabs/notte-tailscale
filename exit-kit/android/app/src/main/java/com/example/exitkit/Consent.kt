package com.example.exitkit

import android.content.Context
import androidx.core.content.edit

/**
 * Records that the user accepted the consent screen.
 *
 * Bump [VERSION] whenever the consent text changes in substance, so every
 * user sees and accepts the new text before sharing starts again.
 */
object Consent {
    const val VERSION = 1

    private const val PREFS = "consent"
    private const val KEY_VERSION = "accepted_version"
    private const val KEY_AT = "accepted_at_ms"

    fun isGiven(context: Context): Boolean =
        prefs(context).getInt(KEY_VERSION, 0) >= VERSION

    fun give(context: Context) {
        prefs(context).edit {
            putInt(KEY_VERSION, VERSION)
            putLong(KEY_AT, System.currentTimeMillis())
        }
    }

    fun withdraw(context: Context) {
        prefs(context).edit(commit = true) { clear() }
    }

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
