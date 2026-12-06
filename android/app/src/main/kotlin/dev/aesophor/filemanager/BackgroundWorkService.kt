package dev.aesophor.filemanager

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Keeps the app process alive (foreground priority) while hidden copy / move /
 * compress / extract operations run, so Android doesn't kill them in the
 * background. The work itself runs in Dart; this only holds the process. Its
 * notification is the summary of the operations' progress notifications.
 */
class BackgroundWorkService : Service() {
    companion object {
        const val CHANNEL_ID = "nfile_archive_channel" // the operations' channel
        const val GROUP = "dev.aesophor.filemanager.OPERATIONS"
        const val SUMMARY_ID = 0x70FF

        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "File operations", NotificationManager.IMPORTANCE_LOW).apply {
                        description = "Progress of copy, move, compression and extraction running in the background"
                    }
                )
            }
        }

        // (All on the main thread: channel calls and service callbacks)
        private var instance: BackgroundWorkService? = null // in the foreground now
        private var pendingStarts = 0 // startForegroundService calls not delivered yet
        private var wanted = 0 // operations running (0: stop)

        /** Starts it, or updates the number of operations shown. */
        fun start(context: Context, count: Int) {
            wanted = count
            val running = instance
            if (running != null && pendingStarts == 0) {
                running.showCount()
                return
            }
            pendingStarts++
            try {
                ContextCompat.startForegroundService(context, Intent(context, BackgroundWorkService::class.java))
            } catch (_: Exception) {
                // Not allowed to start from the background now (Android 12+): the
                // work still runs, just without the protection
                pendingStarts--
            }
        }

        /**
         * Removes the operations' progress notifications: the Dart side that ran
         * them is gone (activity destroyed, or the process was killed earlier),
         * so they would stay "running" forever, with a Cancel that does nothing.
         */
        fun clearProgressNotifications(context: Context) {
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    nm.activeNotifications
                        .filter { it.notification.group == GROUP && it.isOngoing }
                        .forEach { nm.cancel(it.id) }
                }
            } catch (_: Exception) {}
        }

        fun stop(context: Context) {
            wanted = 0
            // A start is still on its way: stopping before it has called
            // startForeground crashes the app ("did not then call
            // Service.startForeground()"). onStartCommand stops it instead.
            if (pendingStarts > 0) return
            instance = null // (a start right after this one needs a real start again)
            context.stopService(Intent(context, BackgroundWorkService::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (pendingStarts > 0) pendingStarts--
        ensureChannel(this)
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0
        try {
            // (Also when it's to stop right away: every start has to get here)
            ServiceCompat.startForeground(this, SUMMARY_ID, buildNotification(wanted.coerceAtLeast(1)), type)
            instance = this
        } catch (_: Exception) {
            // Not allowed to start from the background now: the work still runs,
            // just without the protection
            stopSelf()
            return START_NOT_STICKY
        }
        // Everything ended before this start arrived
        if (wanted <= 0 && pendingStarts == 0) {
            instance = null // (a start before onDestroy needs a real start again)
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        // Process killed anyway: don't restart (the Dart work is gone with it)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    private fun showCount() {
        try {
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .notify(SUMMARY_ID, buildNotification(wanted.coerceAtLeast(1)))
        } catch (_: Exception) {}
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // Android 15+ limit for dataSync services: give up the protection
        if (instance === this) instance = null
        stopSelf()
    }

    private fun buildNotification(count: Int): Notification {
        var icon = applicationContext.resources.getIdentifier("ic_launcher", "mipmap", packageName)
        if (icon == 0) icon = android.R.drawable.ic_dialog_info
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val text = if (count == 1) "1 operation running" else "$count operations running"
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(icon)
            .setContentTitle("File Manager")
            .setContentText(text)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(open)
            .setGroup(GROUP)
            .setGroupSummary(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }
}
