package com.kiritex.app_self_update

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.util.Log

/** How a session ended: installed, waiting on the person, or failed. */
class InstallResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val prefs = AppSelfUpdatePlugin.prefs(context)
        val session = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, InstallSessions.NONE)
        val stored = prefs.getInt(AppSelfUpdatePlugin.SESSION_KEY, InstallSessions.NONE)
        if (!InstallSessions.isCurrent(session, AppSelfUpdatePlugin.current, stored)) {
            // No session id at all (some OEM builds) is dropped too, but
            // said louder: the app would then wait on "installing".
            if (session == InstallSessions.NONE) {
                Log.w(AppSelfUpdatePlugin.TAG, "result with no session id dropped")
            } else {
                Log.i(AppSelfUpdatePlugin.TAG, "stale result for session $session")
            }
            return
        }
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        val listening = AppSelfUpdatePlugin.listeners.toList()
        Log.i(
            AppSelfUpdatePlugin.TAG,
            "session $session: status $status ${message ?: ""}, ${listening.size} listening",
        )
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            @Suppress("DEPRECATION")
            val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            AppSelfUpdatePlugin.waiting = confirm
            prefs.edit().putBoolean(AppSelfUpdatePlugin.ASKED_KEY, true).apply()
            // The app opens it while in front; with no app listening, the
            // "ready" notice is shown here (when the app gave its words).
            if (listening.isNotEmpty()) {
                listening.forEach { it.report("waitingForPerson", null) }
            } else if (confirm != null) {
                Notices.load(context)?.let { UpdateNotices.ready(context, confirm, it, it.readyText) }
            }
            return
        }
        AppSelfUpdatePlugin.waiting = null
        val outcome = SessionOutcomes.of(
            status,
            silent = prefs.getBoolean(AppSelfUpdatePlugin.SILENT_KEY, false),
            asked = prefs.getBoolean(AppSelfUpdatePlugin.ASKED_KEY, false),
        )
        Log.i(AppSelfUpdatePlugin.TAG, "session $session: ${outcome.name}")
        when (outcome) {
            SessionOutcome.INSTALLED -> {
                // "Updated" from here too: some phones (Xiaomi, without
                // Autostart) never deliver MY_PACKAGE_REPLACED. Whichever
                // comes first shows it; the pending flag keeps it to one.
                UpdatedReceiver.showOnce(context)
                listening.forEach { it.report(outcome.wire, null) }
            }
            SessionOutcome.REFUSED_SILENTLY -> {
                prefs.edit().putBoolean(AppSelfUpdatePlugin.PENDING_KEY, false).apply()
                // The person is needed and the app may be in the background:
                // the "ready" notice opens it, where installing asks them.
                val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
                Notices.load(context)?.let { words ->
                    if (launch != null) {
                        UpdateNotices.ready(
                            context,
                            launch,
                            words,
                            words.readyOpenText.ifEmpty { words.readyText },
                        )
                    }
                }
                val detail = "$status refused without asking: ${message ?: ""}".trim()
                listening.forEach { it.report(outcome.wire, detail) }
            }
            SessionOutcome.CANCELLED, SessionOutcome.FAILED -> {
                prefs.edit().putBoolean(AppSelfUpdatePlugin.PENDING_KEY, false).apply()
                listening.forEach { it.report(outcome.wire, "$status ${message ?: ""}".trim()) }
            }
        }
    }
}

/** The "updated" notice, once the new version is in place after our own install. */
class UpdatedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        showOnce(context)
    }

    companion object {
        /** Shows "updated" when an install of ours was pending, once. */
        fun showOnce(context: Context) {
            val prefs = AppSelfUpdatePlugin.prefs(context)
            synchronized(this) {
                if (!prefs.getBoolean(AppSelfUpdatePlugin.PENDING_KEY, false)) return
                prefs.edit().putBoolean(AppSelfUpdatePlugin.PENDING_KEY, false).commit()
            }
            Log.i(AppSelfUpdatePlugin.TAG, "updated: notice")
            Notices.load(context)?.let { UpdateNotices.updated(context, it) }
        }
    }
}
