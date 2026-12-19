package com.kharch.kharch_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import org.json.JSONObject

/**
 * Small main-process bridge for events captured by the isolated :capture
 * NotificationListenerService process. Keeps all SharedPreferences and
 * WorkManager writes inside the main app process.
 */
class CaptureEventReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "KharchCaptureBridge"
        const val ACTION_LISTENER_CONNECTED = "com.kharch.kharch_mobile.LISTENER_CONNECTED"
        const val ACTION_LISTENER_DISCONNECTED = "com.kharch.kharch_mobile.LISTENER_DISCONNECTED"
        const val ACTION_NOTIFICATION_SEEN = "com.kharch.kharch_mobile.NOTIFICATION_SEEN"
        const val ACTION_CAPTURE_EVENT = "com.kharch.kharch_mobile.CAPTURE_EVENT"
        const val EXTRA_PACKAGE = "package"
        const val EXTRA_EVENT_JSON = "event_json"

        fun send(context: Context, action: String, pkg: String? = null, eventJson: String? = null) {
            try {
                val intent = Intent(context, CaptureEventReceiver::class.java).apply {
                    this.action = action
                    addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
                    if (pkg != null) putExtra(EXTRA_PACKAGE, pkg)
                    if (eventJson != null) putExtra(EXTRA_EVENT_JSON, eventJson)
                }
                context.sendBroadcast(intent)
            } catch (e: Exception) {
                Log.w(TAG, "Unable to bridge capture event: ${e.message}")
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val appContext = context.applicationContext
        val prefs = appContext.getSharedPreferences(
            KharchNotificationListenerService.PREFS_NAME,
            Context.MODE_PRIVATE
        )
        val now = System.currentTimeMillis()

        when (intent.action) {
            ACTION_LISTENER_CONNECTED -> {
                prefs.edit()
                    .putBoolean(KharchNotificationListenerService.KEY_SERVICE_CONNECTED, true)
                    .putLong(KharchNotificationListenerService.KEY_SERVICE_CONNECTED_AT, now)
                    .apply()
                NotificationSyncWorker.enqueueFlush(appContext)
            }

            ACTION_LISTENER_DISCONNECTED -> {
                prefs.edit()
                    .putBoolean(KharchNotificationListenerService.KEY_SERVICE_CONNECTED, false)
                    .apply()
            }

            ACTION_NOTIFICATION_SEEN -> {
                prefs.edit()
                    .putLong(KharchNotificationListenerService.KEY_LAST_NOTIFICATION_SEEN_AT, now)
                    .apply()
            }

            ACTION_CAPTURE_EVENT -> {
                val json = intent.getStringExtra(EXTRA_EVENT_JSON) ?: return
                val event = try {
                    JSONObject(json)
                } catch (e: Exception) {
                    Log.w(TAG, "Invalid capture JSON: ${e.message}")
                    return
                }
                val pkg = intent.getStringExtra(EXTRA_PACKAGE)
                    ?: event.optString("sourceApp", "unknown")
                prefs.edit()
                    .putString(KharchNotificationListenerService.KEY_LAST_CAPTURED_PACKAGE, pkg)
                    .putLong(KharchNotificationListenerService.KEY_LAST_CAPTURE_AT, now)
                    .apply()
                NotificationSyncWorker.enqueueEvent(appContext, event)
            }
        }
    }
}
