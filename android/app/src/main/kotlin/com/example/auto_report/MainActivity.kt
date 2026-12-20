package com.example.auto_report

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.net.Uri
import android.app.NotificationManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "auto_report/verification_reminder").setMethodCallHandler { call, result ->
            when (call.method) {
                "setPendingCount" -> {
                    val count = call.argument<Number>("count")?.toInt()
                    val startedAt = call.argument<Number>("startedAt")?.toLong()
                    if (count == null || count < 0) {
                        result.error("invalid_count", "Invalid pending verification count", null)
                    } else {
                        try {
                            VerificationReminderService.update(this, count, startedAt)
                            maybeRequestNotifications()
                            result.success(mapOf("notificationsAllowed" to notificationsAllowed()))
                        } catch (error: Exception) {
                            result.error("reminder_start_failed", error.message, null)
                        }
                    }
                }
                "openNotificationSettings" -> {
                    try {
                        val intent = if (Build.VERSION.SDK_INT >= 26)
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", packageName, null))
                        startActivity(intent)
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("notification_settings_failed", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) maybeRequestNotifications()
    }

    private fun notificationsAllowed(): Boolean =
        getSystemService(NotificationManager::class.java).areNotificationsEnabled() &&
        (Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)

    private fun maybeRequestNotifications() {
        if (Build.VERSION.SDK_INT < 33 || !hasWindowFocus() || notificationsAllowed() ||
            VerificationReminderService.pendingCount(this) == 0) return
        val prefs = getSharedPreferences("verification_reminder", MODE_PRIVATE)
        if (prefs.getBoolean("notification_permission_requested", false)) return
        prefs.edit().putBoolean("notification_permission_requested", true).apply()
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 110)
    }
}
