package com.kiritex.app_self_update

import android.content.pm.PackageInstaller

/** What a finished session means for the app. */
enum class SessionOutcome(val wire: String) {
    INSTALLED("installed"),

    /** The person closed Android's box. */
    CANCELLED("cancelled"),

    /** Refused: another signing key, too little space, a broken file. */
    FAILED("failed"),

    /**
     * An install asked without a tap that the system ended without ever
     * showing its box: some phones (Xiaomi's MIUI and HyperOS) refuse a
     * silent install with ABORTED, "Permission denied". Nobody cancelled
     * anything: the person is needed, through the app.
     */
    REFUSED_SILENTLY("failed"),
}

object SessionOutcomes {
    /**
     * The meaning of a final [status] (not PENDING_USER_ACTION) for a
     * session asked [silent] (no tap), where Android's box was [asked] for
     * or not. ABORTED is the person's cancel only when there was a box.
     */
    fun of(status: Int, silent: Boolean, asked: Boolean): SessionOutcome = when {
        status == PackageInstaller.STATUS_SUCCESS -> SessionOutcome.INSTALLED
        status != PackageInstaller.STATUS_FAILURE_ABORTED -> SessionOutcome.FAILED
        silent && !asked -> SessionOutcome.REFUSED_SILENTLY
        else -> SessionOutcome.CANCELLED
    }
}
