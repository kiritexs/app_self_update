package com.kiritex.app_self_update

import android.content.pm.PackageInstaller
import org.junit.Assert.assertEquals
import org.junit.Test

/** What a finished session means. */
class SessionOutcomesTest {
    private val aborted = PackageInstaller.STATUS_FAILURE_ABORTED

    @Test
    fun successIsInstalled() {
        assertEquals(
            SessionOutcome.INSTALLED,
            SessionOutcomes.of(PackageInstaller.STATUS_SUCCESS, silent = true, asked = false),
        )
    }

    // The person closed Android's box.
    @Test
    fun abortedAfterTheBoxIsACancel() {
        assertEquals(SessionOutcome.CANCELLED, SessionOutcomes.of(aborted, silent = false, asked = true))
        assertEquals(SessionOutcome.CANCELLED, SessionOutcomes.of(aborted, silent = true, asked = true))
    }

    // Xiaomi: "Permission denied" for a silent install, no box ever shown.
    @Test
    fun abortedWithoutAnyBoxForASilentInstallIsARefusal() {
        assertEquals(
            SessionOutcome.REFUSED_SILENTLY,
            SessionOutcomes.of(aborted, silent = true, asked = false),
        )
        assertEquals("failed", SessionOutcome.REFUSED_SILENTLY.wire)
    }

    // An attended install aborted before its box came (the person left):
    // still theirs to retry, not a failure to report.
    @Test
    fun abortedForAnAttendedInstallIsACancel() {
        assertEquals(SessionOutcome.CANCELLED, SessionOutcomes.of(aborted, silent = false, asked = false))
    }

    @Test
    fun anyOtherStatusIsAFailure() {
        assertEquals(
            SessionOutcome.FAILED,
            SessionOutcomes.of(PackageInstaller.STATUS_FAILURE_CONFLICT, silent = true, asked = true),
        )
        assertEquals(
            SessionOutcome.FAILED,
            SessionOutcomes.of(PackageInstaller.STATUS_FAILURE_STORAGE, silent = false, asked = false),
        )
    }
}
