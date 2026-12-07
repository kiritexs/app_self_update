package com.kiritex.app_self_update

import android.Manifest
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * The app installing its own update through a PackageInstaller session.
 *
 * Asked with no prompt (Android 12+: an app updating itself, holding
 * REQUEST_INSTALL_PACKAGES and declaring UPDATE_PACKAGES_WITHOUT_USER_ACTION,
 * with a new APK whose targetSdk is recent enough), Android may still answer
 * STATUS_PENDING_USER_ACTION: its own Update box, opened while the app is in
 * front, or from the "ready" notice. Android ends the app while it replaces
 * it, so results often reach a new process: the session and the notices'
 * words are kept in SharedPreferences.
 */
class AppSelfUpdatePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private lateinit var context: Context
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        listeners.remove(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // Dart listens for results on this engine (an engine that never
            // asks, a background one, say, gets none).
            "listen" -> {
                listeners.add(this)
                result.success(true)
            }
            // Its installer was disposed: results go back to the notices.
            "unlisten" -> {
                listeners.remove(this)
                result.success(true)
            }
            "readiness" -> result.success(readiness())
            "openSettings" -> result.success(openSettings())
            // Off the main thread, which is also Dart's UI thread: reading
            // an APK's manifest takes a while on slow storage.
            "archivePackage" -> work(result, "archivePackage") {
                archivePackage(call.argument<String>("path") ?: error("no path"))
            }
            "install" -> install(
                path = call.argument<String>("path") ?: return result.error("install", "no path", null),
                silent = call.argument<Boolean>("silent") ?: false,
                notices = Notices.from(call.argument<Map<String, Any?>>("notices")),
                result = result,
            )
            "reopenPending" -> result.success(reopenPending())
            "notifyReady" -> result.success(
                notifyReady(
                    Notices.from(call.argument<Map<String, Any?>>("notices")),
                    call.argument<Boolean>("waiting") ?: false,
                ),
            )
            else -> result.notImplemented()
        }
    }

    private fun readiness(): Map<String, Any?> {
        val pm = context.packageManager
        val requested = try {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
                .requestedPermissions?.toSet() ?: emptySet()
        } catch (e: Exception) {
            Log.w(TAG, "permissions unread: $e")
            emptySet()
        }
        return mapOf(
            "sdk" to Build.VERSION.SDK_INT,
            "requestDeclared" to (Manifest.permission.REQUEST_INSTALL_PACKAGES in requested),
            "noActionDeclared" to (UPDATE_WITHOUT_USER_ACTION in requested),
            "canRequest" to canRequest(context),
            "installer" to installerOfRecord(),
        )
    }

    private fun installerOfRecord(): String? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            context.packageManager.getInstallSourceInfo(context.packageName).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            context.packageManager.getInstallerPackageName(context.packageName)
        }
    } catch (e: Exception) {
        Log.w(TAG, "installer unread: $e")
        null
    }

    /** Opens "Install unknown apps" for this app (Android 8+). */
    private fun openSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${context.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "no install settings: $e")
            false
        }
    }

    /** The APK's version name when it is one of this app, else null. */
    private fun archivePackage(path: String): String? {
        @Suppress("DEPRECATION")
        val info = context.packageManager.getPackageArchiveInfo(path, 0) ?: return null
        return if (info.packageName == context.packageName) info.versionName ?: "" else null
    }

    private fun install(path: String, silent: Boolean, notices: Notices?, result: MethodChannel.Result) {
        Notices.save(context, notices)
        io.execute {
            try {
                val file = File(path)
                val installer = context.packageManager.packageInstaller
                // Results from here on are the old sessions'.
                rememberSession(InstallSessions.REPLACED, pending = true)
                // Its tap opens the box of a session about to go.
                UpdateNotices.cancelReady(context)
                // A session left waiting on an older tap is replaced, not stacked.
                for (old in installer.mySessions) {
                    try {
                        installer.abandonSession(old.sessionId)
                    } catch (e: Exception) {
                        Log.w(TAG, "abandon ${old.sessionId}: $e")
                    }
                }
                waiting = null
                val params = PackageInstaller.SessionParams(
                    PackageInstaller.SessionParams.MODE_FULL_INSTALL,
                )
                params.setAppPackageName(context.packageName)
                if (silent && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    params.setRequireUserAction(
                        PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED,
                    )
                }
                val asksNoTap = silent && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
                val id = installer.createSession(params)
                // Before the commit, so it is there when the result is: the
                // session, and whether it asked for no tap (an ABORTED with
                // no box shown is then a refusal, not a cancel).
                prefs(context).edit()
                    .putBoolean(SILENT_KEY, asksNoTap)
                    .putBoolean(ASKED_KEY, false)
                    .commit()
                rememberSession(id, pending = true)
                Log.i(TAG, "session $id: installing ${file.length()} bytes, no tap asked: $asksNoTap")
                installer.openSession(id).use { session ->
                    file.inputStream().use { input ->
                        session.openWrite("update.apk", 0, file.length()).use { out ->
                            input.copyTo(out)
                            session.fsync(out)
                        }
                    }
                    // Explicit component: Android 14+ refuses a mutable
                    // PendingIntent without one.
                    val intent = Intent(context, InstallResultReceiver::class.java)
                        .setAction(ACTION_RESULT)
                    var flags = PendingIntent.FLAG_UPDATE_CURRENT
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        flags = flags or PendingIntent.FLAG_MUTABLE
                    }
                    val pending = PendingIntent.getBroadcast(context, id, intent, flags)
                    session.commit(pending.intentSender)
                }
                main.post { result.success(true) }
            } catch (e: Exception) {
                Log.w(TAG, "install failed to start: $e")
                // No session of ours is left: whatever comes back is stale.
                rememberSession(InstallSessions.REPLACED, pending = false)
                main.post { result.error("install", e.toString(), null) }
            }
        }
    }

    /** Opens Android's Update box for the session waiting on the person. */
    private fun reopenPending(): Boolean {
        val intent = waiting ?: return false
        return try {
            context.startActivity(Intent(intent).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (e: Exception) {
            Log.w(TAG, "reopenPending: $e")
            false
        }
    }

    /** The "ready" notice now: its tap opens the waiting box when [sessionWaits]
     *  and one is there, else the app. */
    private fun notifyReady(notices: Notices?, sessionWaits: Boolean): Boolean {
        val words = notices ?: Notices.load(context) ?: return false
        val confirm = if (sessionWaits) waiting else null
        if (confirm != null) return UpdateNotices.ready(context, confirm, words, words.readyText)
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?: return false
        return UpdateNotices.ready(context, launch, words, words.readyOpenText)
    }

    /** Tells Dart how the install ended. */
    fun report(status: String, detail: String?) {
        main.post {
            channel?.invokeMethod("result", mapOf("status" to status, "detail" to detail))
        }
    }

    private fun work(result: MethodChannel.Result, name: String, task: () -> Any?) {
        io.execute {
            try {
                val value = task()
                main.post { result.success(value) }
            } catch (e: Exception) {
                Log.w(TAG, "$name: $e")
                main.post { result.error(name, e.toString(), null) }
            }
        }
    }

    private fun rememberSession(id: Int, pending: Boolean) {
        current = id
        prefs(context).edit()
            .putInt(SESSION_KEY, id)
            .putBoolean(PENDING_KEY, pending)
            .commit()
    }

    companion object {
        const val CHANNEL = "app_self_update/android"
        const val ACTION_RESULT = "com.kiritex.app_self_update.RESULT"
        const val UPDATE_WITHOUT_USER_ACTION = "android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION"
        internal const val TAG = "AppSelfUpdate"
        internal const val SESSION_KEY = "session"
        internal const val PENDING_KEY = "pending"
        internal const val SILENT_KEY = "silent"
        internal const val ASKED_KEY = "asked"
        private val io = Executors.newSingleThreadExecutor()

        /** The engines whose Dart listens for results. */
        val listeners: MutableSet<AppSelfUpdatePlugin> =
            java.util.Collections.newSetFromMap(java.util.concurrent.ConcurrentHashMap())

        /** Android's Update box for a session that needs the person. */
        @Volatile
        var waiting: Intent? = null

        /** The session whose result counts ([InstallSessions]). */
        @Volatile
        var current: Int = InstallSessions.NONE

        fun prefs(context: Context) =
            context.getSharedPreferences("app_self_update", Context.MODE_PRIVATE)

        fun canRequest(context: Context): Boolean =
            Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                context.packageManager.canRequestPackageInstalls()
    }
}
