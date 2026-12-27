package app.neemba.translation

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

class ListenService : Service() {
    companion object {
        const val ACTION_START = "app.neemba.translation.action.LISTEN_START"
        const val EXTRA_TYPE = "type"
        const val CHANNEL_ID = "neemba_listen"
        const val NOTIFICATION_ID = 1001

        /** Set by MainActivity right before startService; called once on the main thread. */
        var onStartResult: ((Boolean) -> Unit)? = null

        /** Token of the MainActivity that last started the service. */
        var owner: Any? = null
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val type = intent?.getStringExtra(EXTRA_TYPE) ?: "mediaPlayback"
        try {
            ensureChannel()
            val notification = buildNotification()
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTIFICATION_ID, notification, typeMask(type))
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            reportResult(true)
        } catch (e: Exception) {
            // SecurityException, ForegroundServiceStartNotAllowedException, ...
            reportResult(false)
            stopSelf()
        }
        // A dead process means a dead session — do not resurrect it.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    private fun reportResult(ok: Boolean) {
        val callback = onStartResult
        onStartResult = null
        callback?.invoke(ok)
    }

    private fun typeMask(type: String): Int {
        var mask = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        // MICROPHONE exists from API 30; API 29 gets MEDIA_PLAYBACK only.
        if (type == "microphoneMediaPlayback" && Build.VERSION.SDK_INT >= 30) {
            mask = mask or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        }
        return mask
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < 26) return
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Live translation", NotificationManager.IMPORTANCE_LOW),
        )
    }

    private fun buildNotification(): Notification {
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Neemba is translating")
            .setContentText("Translation continues with the screen off")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setContentIntent(open)
            .build()
    }
}
