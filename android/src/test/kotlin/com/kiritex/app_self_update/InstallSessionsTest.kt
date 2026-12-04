package com.kiritex.app_self_update

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Which install result counts. */
class InstallSessionsTest {
    @Test
    fun theCurrentSessionsResultCounts() {
        assertTrue(InstallSessions.isCurrent(7, inMemory = 7, stored = 7))
    }

    @Test
    fun anAbandonedSessionsResultIsDropped() {
        assertFalse(InstallSessions.isCurrent(6, inMemory = 7, stored = 7))
    }

    @Test
    fun whileANewSessionIsSetUpEveryResultIsAnOldOnes() {
        assertFalse(InstallSessions.isCurrent(6, InstallSessions.REPLACED, stored = 6))
        assertFalse(
            InstallSessions.isCurrent(6, InstallSessions.REPLACED, InstallSessions.NONE),
        )
    }

    // Setting the new one up failed, and the process ended since.
    @Test
    fun afterAFailedStartEveryResultIsStale() {
        assertFalse(
            InstallSessions.isCurrent(6, InstallSessions.NONE, InstallSessions.REPLACED),
        )
    }

    @Test
    fun afterTheProcessEndedTheSavedSessionDecides() {
        assertTrue(InstallSessions.isCurrent(7, InstallSessions.NONE, stored = 7))
        assertFalse(InstallSessions.isCurrent(6, InstallSessions.NONE, stored = 7))
    }

    // A result with no session id (an OEM that leaves the extra out) can't
    // be told from an old one's while a session is known: it is dropped.
    @Test
    fun aResultWithNoSessionIdIsDroppedWhileOneIsKnown() {
        assertFalse(InstallSessions.isCurrent(InstallSessions.NONE, inMemory = 7, stored = 7))
        assertFalse(
            InstallSessions.isCurrent(InstallSessions.NONE, InstallSessions.NONE, stored = 7),
        )
    }

    // An older version saved no session: its result is taken.
    @Test
    fun aSessionFromAnOlderVersionIsTaken() {
        assertTrue(
            InstallSessions.isCurrent(5, InstallSessions.NONE, InstallSessions.NONE),
        )
    }
}
