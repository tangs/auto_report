package com.example.auto_report

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.util.Log

/** One reminder cadence for the entire queue, never one alarm per account. */
class VerificationReminderService : Service() {
    companion object {
        private const val PREFS = "verification_reminder"
        private const val COUNT = "pending_count"
        private const val STARTED_AT = "started_at"
        private const val CHANNEL = "pending_verification"
        private const val NOTIFICATION_ID = 110

        fun pendingCount(context: Context): Int =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getInt(COUNT, 0)

        fun update(context: Context, count: Int, startedAt: Long? = null) {
            // Commit before starting: a delayed start must read the latest count,
            // including a subsequent zero, rather than replaying a stale Intent.
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val start = if (count == 0) 0L else startedAt
                ?: prefs.getLong(STARTED_AT, 0L).takeIf { prefs.getInt(COUNT, 0) > 0 && it > 0 }
                ?: System.currentTimeMillis()
            check(prefs.edit().putInt(COUNT, count).putLong(STARTED_AT, start).commit()) {
                "Could not save reminder queue count"
            }
            val intent = Intent(context, VerificationReminderService::class.java)
            if (count == 0) context.stopService(intent)
            else if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
            else context.startService(intent)
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private var scheduledStart: Long? = null
    private var player: MediaPlayer? = null
    private var wakeLock: PowerManager.WakeLock? = null
    @Suppress("DEPRECATION")
    private val vibrator by lazy { getSystemService(Context.VIBRATOR_SERVICE) as Vibrator }
    private val audioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
    private val stopBurst = Runnable { stopAlert() }
    private val tick = object : Runnable {
        override fun run() {
            if (pendingCount(this@VerificationReminderService) <= 0) {
                stopSelf()
                return
            }
            val start = getSharedPreferences(PREFS, Context.MODE_PRIVATE).getLong(STARTED_AT, System.currentTimeMillis())
            val phase = VerificationReminderSchedule.at(start, System.currentTimeMillis())
            // Hold only until the next phase boundary, with a bounded timeout.
            wakeLock?.acquire(phase.nextTickMs + 5_000L)
            if (phase.ringForMs > 0) playAlert(phase.ringForMs) else stopAlert()
            handler.postDelayed(this, phase.nextTickMs)
        }
    }

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            val channel = NotificationChannel(CHANNEL, "待处理验证码", NotificationManager.IMPORTANCE_LOW)
            channel.setSound(null, null)
            channel.enableVibration(false)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
        val notification = notification(pendingCount(this))
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else startForeground(NOTIFICATION_ID, notification)
        wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:VerificationReminder")
            .apply { setReferenceCounted(false) }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val count = pendingCount(this)
        if (count <= 0) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(count))
        val start = getSharedPreferences(PREFS, Context.MODE_PRIVATE).getLong(STARTED_AT, 0L)
        if (scheduledStart != start) {
            scheduledStart = start
            handler.removeCallbacks(tick)
            stopAlert()
            handler.post(tick)
        }
        return START_STICKY
    }

    private fun notification(count: Int): Notification {
        val launch = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val pendingIntent = PendingIntent.getActivity(this, 0, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else @Suppress("DEPRECATION") Notification.Builder(this)
        return builder.setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("待处理验证码：$count 项")
            .setContentText("前150秒持续提醒，之后每分钟5秒；请打开应用点击“我来处理”")
            .setContentIntent(pendingIntent).setOngoing(true).setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setCategory(Notification.CATEGORY_REMINDER).build()
    }

    private fun playAlert(durationMs: Long) {
        stopAlert()
        handler.postDelayed(stopBurst, durationMs)
        try {
            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val media = MediaPlayer()
            player = media
            media.setAudioAttributes(audioAttributes)
            media.setDataSource(this, uri)
            media.isLooping = true
            media.setOnPreparedListener {
                if (player === it && pendingCount(this) > 0) it.start()
            }
            media.setOnErrorListener { failed, _, _ ->
                if (player === failed) {
                    player = null
                    failed.release()
                }
                true
            }
            media.prepareAsync()
        } catch (error: Exception) {
            Log.w("VerificationReminder", "System ringtone unavailable", error)
            player?.release()
            player = null
        }
        try {
            if (vibrator.hasVibrator()) {
                if (Build.VERSION.SDK_INT >= 26) vibrator.vibrate(
                    VibrationEffect.createOneShot(durationMs, VibrationEffect.DEFAULT_AMPLITUDE), audioAttributes)
                else @Suppress("DEPRECATION") vibrator.vibrate(durationMs, audioAttributes)
            }
        } catch (error: Exception) {
            Log.w("VerificationReminder", "Vibration unavailable", error)
        }
    }

    private fun stopAlert() {
        handler.removeCallbacks(stopBurst)
        player?.run { runCatching { stop() }; release() }
        player = null
        runCatching { vibrator.cancel() }
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        stopAlert()
        wakeLock?.let { if (it.isHeld) it.release() }
        @Suppress("DEPRECATION")
        stopForeground(true)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
