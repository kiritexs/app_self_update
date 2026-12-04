package com.kiritex.app_self_update

/**
 * Which install session a result belongs to. Starting an install abandons
 * the sessions before it, and Android still answers for each with ABORTED:
 * taken as the new session's outcome, that would end an install that is
 * still going. Only the current session's result counts.
 */
object InstallSessions {
    /** No session known: none started yet, or one from an older version. */
    const val NONE = -1

    /**
     * The sessions before were abandoned and none has replaced them yet: a
     * new one is being set up, or setting it up failed. Every result is an
     * old session's. No real session has this id.
     */
    const val REPLACED = -2

    /**
     * Whether the result for session [sid] is the current session's: the
     * one in memory ([inMemory]), or, after the process ended, the one
     * saved ([stored]). With neither known, as for a session an older
     * version started, it is taken.
     */
    fun isCurrent(sid: Int, inMemory: Int, stored: Int): Boolean {
        val expected = if (inMemory != NONE) inMemory else stored
        return expected == NONE || sid == expected
    }
}
