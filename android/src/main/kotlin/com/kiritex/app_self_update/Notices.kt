package com.kiritex.app_self_update

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * The words of the two notices, in the app's language at install time:
 * Android shows them with no Dart running. Without them nothing is posted.
 */
data class Notices(
    val channelId: String,
    val channelName: String,
    val readyTitle: String,
    val readyText: String,
    val readyOpenText: String,
    val updatedTitle: String,
    val smallIcon: String?,
) {
    companion object {
        private const val KEY = "notices"

        fun from(map: Map<String, Any?>?): Notices? {
            if (map == null) return null
            fun text(key: String) = map[key] as? String ?: ""
            return Notices(
                channelId = (map["channelId"] as? String)?.takeIf { it.isNotEmpty() } ?: "app_self_update",
                channelName = text("channelName"),
                readyTitle = text("readyTitle"),
                readyText = text("readyText"),
                readyOpenText = text("readyOpenText"),
                updatedTitle = text("updatedTitle"),
                smallIcon = (map["smallIcon"] as? String)?.takeIf { it.isNotEmpty() },
            )
        }

        /** Keeps [notices] for the receivers, or forgets them (null). */
        fun save(context: Context, notices: Notices?) {
            val edit = AppSelfUpdatePlugin.prefs(context).edit()
            if (notices == null) {
                edit.putBoolean(KEY, false)
            } else {
                edit.putBoolean(KEY, true)
                    .putString("channelId", notices.channelId)
                    .putString("channelName", notices.channelName)
                    .putString("readyTitle", notices.readyTitle)
                    .putString("readyText", notices.readyText)
                    .putString("readyOpenText", notices.readyOpenText)
                    .putString("updatedTitle", notices.updatedTitle)
                    .putString("smallIcon", notices.smallIcon)
            }
            edit.commit()
        }

        fun load(context: Context): Notices? {
            val p = AppSelfUpdatePlugin.prefs(context)
            if (!p.getBoolean(KEY, false)) return null
            return Notices(
                channelId = p.getString("channelId", null) ?: "app_self_update",
                channelName = p.getString("channelName", null) ?: "",
                readyTitle = p.getString("readyTitle", null) ?: "",
                readyText = p.getString("readyText", null) ?: "",
                readyOpenText = p.getString("readyOpenText", null) ?: "",
                updatedTitle = p.getString("updatedTitle", null) ?: "",
                smallIcon = p.getString("smallIcon", null),
            )
        }
    }
}

/** The "ready" and "updated" notifications. */
object UpdateNotices {
    private const val READY_ID = 61201
    private const val UPDATED_ID = 61202

    /** "Ready": its tap opens [open] (Android's box, or the app). */
    fun ready(context: Context, open: Intent, notices: Notices, text: String): Boolean {
        val tap = PendingIntent.getActivity(
            context,
            READY_ID,
            open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return show(
            context,
            READY_ID,
            builder(context, notices)
                .setContentTitle(notices.readyTitle)
                .setContentText(text)
                .setContentIntent(tap),
            notices,
        )
    }

    /** Takes "ready" away: its session is about to be replaced. */
    fun cancelReady(context: Context) {
        NotificationManagerCompat.from(context).cancel(READY_ID)
    }

    fun updated(context: Context, notices: Notices) {
        val builder = builder(context, notices).setContentTitle(notices.updatedTitle)
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.let { launch ->
            builder.setContentIntent(
                PendingIntent.getActivity(
                    context,
                    UPDATED_ID,
                    launch,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
        }
        show(context, UPDATED_ID, builder, notices)
    }

    private fun builder(context: Context, notices: Notices): NotificationCompat.Builder {
        val icon = notices.smallIcon
            ?.let { context.resources.getIdentifier(it, "drawable", context.packageName) }
            ?.takeIf { it != 0 }
            ?: android.R.drawable.stat_sys_download_done
        return NotificationCompat.Builder(context, notices.channelId)
            .setSmallIcon(icon)
            .setAutoCancel(true)
    }

    private fun show(
        context: Context,
        id: Int,
        builder: NotificationCompat.Builder,
        notices: Notices,
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(
                NotificationChannel(
                    notices.channelId,
                    notices.channelName.ifEmpty { notices.channelId },
                    NotificationManager.IMPORTANCE_DEFAULT,
                ),
            )
        }
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return false
        }
        return try {
            manager.notify(id, builder.build())
            true
        } catch (e: SecurityException) {
            Log.w(AppSelfUpdatePlugin.TAG, "notice not shown: $e")
            false
        }
    }
}
