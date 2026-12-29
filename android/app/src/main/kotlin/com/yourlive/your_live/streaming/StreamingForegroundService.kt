package com.yourlive.your_live.streaming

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
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import com.yourlive.your_live.MainActivity

/**
 * Foreground Service compatível com Android 17 (API 37) e One UI 9.
 * Declara explicitamente os tipos `camera` e `microphone` em estado While-In-Use (WIU)
 * e mantém `PARTIAL_WAKE_LOCK` para evitar interrupção silenciosa de áudio, câmera ou socket
 * RTMP/RTMPS quando o app vai para segundo plano, Split-Screen ou bloqueio de tela.
 */
class StreamingForegroundService : Service() {

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            stopAndCleanupSelf()
            return START_NOT_STICKY
        }

        when (intent.action) {
            ACTION_STOP_FROM_NOTIFICATION -> {
                StreamSessionCoordinator.stopBroadcastFromNotification()
                stopAndCleanupSelf()
                return START_NOT_STICKY
            }

            ACTION_STOP_SERVICE -> {
                stopAndCleanupSelf()
                return START_NOT_STICKY
            }

            else -> {
                if (!StreamSessionCoordinator.isBroadcastSessionActive()) {
                    stopAndCleanupSelf()
                    return START_NOT_STICKY
                }
                val platform = intent.getStringExtra(EXTRA_PLATFORM) ?: "RTMP"
                val statusText = intent.getStringExtra(EXTRA_STATUS) ?: "Transmitindo ao vivo"
                promoteToForeground(platform, statusText)
                acquireWakeLock()
                return START_NOT_STICKY
            }
        }
    }

    private fun stopAndCleanupSelf() {
        releaseWakeLock()
        runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
        stopSelf()
    }

    private fun promoteToForeground(platform: String, statusText: String) {
        val notification = buildNotification(platform, statusText)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val fgsTypes =
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA or
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            startForeground(NOTIFICATION_ID, notification, fgsTypes)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(platform: String, statusText: String): Notification {
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            100,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val stopIntent = Intent(this, StreamingForegroundService::class.java).apply {
            action = ACTION_STOP_FROM_NOTIFICATION
        }
        val stopPending = PendingIntent.getService(
            this,
            101,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.presence_video_online)
            .setContentTitle("YourLive • $platform")
            .setContentText(statusText)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(openPending)
            .addAction(
                android.R.drawable.ic_media_pause,
                "Encerrar Live",
                stopPending,
            )
            .build()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Transmissão ao Vivo",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Mantém câmera, microfone e transmissão RTMP ativos em segundo plano."
                setShowBadge(false)
            }
            mgr.createNotificationChannel(channel)
        }
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "YourLive::StreamingWakeLock",
        ).apply {
            setReferenceCounted(false)
            // Timeout defensivo de 12 horas para evitar drenagem infinita em caso de crash externo
            acquire(12 * 60 * 60 * 1000L)
        }
    }

    private fun releaseWakeLock() {
        runCatching {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        }
        wakeLock = null
    }

    override fun onDestroy() {
        releaseWakeLock()
        runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_ID = "yourlive_broadcast_channel"
        private const val NOTIFICATION_ID = 4701

        const val ACTION_START_OR_UPDATE = "com.yourlive.app.ACTION_START_OR_UPDATE"
        const val ACTION_STOP_SERVICE = "com.yourlive.app.ACTION_STOP_SERVICE"
        const val ACTION_STOP_FROM_NOTIFICATION = "com.yourlive.app.ACTION_STOP_FROM_NOTIFICATION"
        const val EXTRA_PLATFORM = "extra_platform"
        const val EXTRA_STATUS = "extra_status"

        fun startOrUpdate(context: Context, platform: String, statusText: String) {
            val intent = Intent(context, StreamingForegroundService::class.java).apply {
                action = ACTION_START_OR_UPDATE
                putExtra(EXTRA_PLATFORM, platform)
                putExtra(EXTRA_STATUS, statusText)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            runCatching {
                context.stopService(Intent(context, StreamingForegroundService::class.java))
            }
        }
    }
}
