package com.kharch.kharch_mobile

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

class NotificationSyncWorker(
    appContext: Context,
    workerParams: WorkerParameters
) : Worker(appContext, workerParams) {

    companion object {
        private const val TAG = "KharchSyncWorker"
        private const val QUEUE_PREFS_NAME = "KharchPendingEvents"
        private const val KEY_PENDING_EVENTS = "pending_events"
        private const val LOCAL_PREFS_NAME = "KharchLocalEvents"
        private const val KEY_LOCAL_EVENTS = "local_events"
        private const val MAX_QUEUE_SIZE = 100
        private const val MAX_LOCAL_EVENTS = 200
        private const val UNIQUE_WORK_NAME = "kharch_notification_sync"
        private val queueLock = Any()

        /**
         * Persists every captured payment event to TWO places:
         *  1. pending_events -> durable queue retried to the server by WorkManager
         *  2. local_events   -> on-device history read by Flutter into SQLite cache
         *                       even when offline or before server sync succeeds
         */
        fun enqueueEvent(context: Context, eventJson: JSONObject) {
            synchronized(queueLock) {
                val newKey = eventJson.optString("idempotencyKey", "")
                val queuePrefs = context.getSharedPreferences(QUEUE_PREFS_NAME, Context.MODE_PRIVATE)
                val pending = parseArray(queuePrefs.getString(KEY_PENDING_EVENTS, "[]"))
                val updatedPending = appendDeduped(pending, eventJson, newKey, MAX_QUEUE_SIZE)
                queuePrefs.edit().putString(KEY_PENDING_EVENTS, updatedPending.toString()).apply()

                val localPrefs = context.getSharedPreferences(LOCAL_PREFS_NAME, Context.MODE_PRIVATE)
                val local = parseArray(localPrefs.getString(KEY_LOCAL_EVENTS, "[]"))
                val updatedLocal = appendDeduped(local, eventJson, newKey, MAX_LOCAL_EVENTS)
                localPrefs.edit().putString(KEY_LOCAL_EVENTS, updatedLocal.toString()).apply()

                val nativePrefs = context.getSharedPreferences(
                    KharchNotificationListenerService.PREFS_NAME,
                    Context.MODE_PRIVATE
                )
                nativePrefs.edit()
                    .putInt(KharchNotificationListenerService.KEY_PENDING_QUEUE_COUNT, updatedPending.length())
                    .putInt(KharchNotificationListenerService.KEY_LOCAL_EVENTS_COUNT, updatedLocal.length())
                    .putLong(KharchNotificationListenerService.KEY_LAST_CAPTURE_AT, System.currentTimeMillis())
                    .apply()
            }

            enqueueFlush(context)
        }

        private fun parseArray(raw: String?): JSONArray {
            return try {
                JSONArray(raw ?: "[]")
            } catch (_: Exception) {
                JSONArray()
            }
        }

        private fun appendDeduped(
            existing: JSONArray,
            eventJson: JSONObject,
            newKey: String,
            maxSize: Int
        ): JSONArray {
            val updated = JSONArray()
            for (i in 0 until existing.length()) {
                val obj = existing.optJSONObject(i) ?: continue
                if (newKey.isNotEmpty() && obj.optString("idempotencyKey", "") == newKey) {
                    continue
                }
                updated.put(obj)
            }
            updated.put(eventJson)

            val capped = JSONArray()
            val startIdx = maxOf(0, updated.length() - maxSize)
            for (i in startIdx until updated.length()) {
                capped.put(updated.getJSONObject(i))
            }
            return capped
        }

        /** Full on-device captured event history as a JSON string for Flutter. */
        fun getLocalEventsJson(context: Context): String {
            synchronized(queueLock) {
                val localPrefs = context.getSharedPreferences(LOCAL_PREFS_NAME, Context.MODE_PRIVATE)
                return localPrefs.getString(KEY_LOCAL_EVENTS, "[]") ?: "[]"
            }
        }

        fun getLocalEventCount(context: Context): Int {
            synchronized(queueLock) {
                val localPrefs = context.getSharedPreferences(LOCAL_PREFS_NAME, Context.MODE_PRIVATE)
                return parseArray(localPrefs.getString(KEY_LOCAL_EVENTS, "[]")).length()
            }
        }

        fun enqueueFlush(context: Context) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()

            val request = OneTimeWorkRequestBuilder<NotificationSyncWorker>()
                .setConstraints(constraints)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()

            WorkManager.getInstance(context).enqueueUniqueWork(
                UNIQUE_WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                request
            )
        }

        fun getPendingCount(context: Context): Int {
            synchronized(queueLock) {
                val queuePrefs = context.getSharedPreferences(QUEUE_PREFS_NAME, Context.MODE_PRIVATE)
                return parseArray(queuePrefs.getString(KEY_PENDING_EVENTS, "[]")).length()
            }
        }

        /** Drop one already-handled event from the upload queue (local history is kept). */
        fun removePendingEvent(context: Context, idempotencyKey: String) {
            if (idempotencyKey.isBlank()) return
            synchronized(queueLock) {
                val queuePrefs = context.getSharedPreferences(QUEUE_PREFS_NAME, Context.MODE_PRIVATE)
                val current = parseArray(queuePrefs.getString(KEY_PENDING_EVENTS, "[]"))
                val remaining = JSONArray()
                for (i in 0 until current.length()) {
                    val obj = current.optJSONObject(i) ?: continue
                    if (obj.optString("idempotencyKey", "") == idempotencyKey) continue
                    remaining.put(obj)
                }
                queuePrefs.edit().putString(KEY_PENDING_EVENTS, remaining.toString()).apply()

                val nativePrefs = context.getSharedPreferences(
                    KharchNotificationListenerService.PREFS_NAME,
                    Context.MODE_PRIVATE
                )
                nativePrefs.edit()
                    .putInt(KharchNotificationListenerService.KEY_PENDING_QUEUE_COUNT, remaining.length())
                    .apply()
            }
        }
    }

    override fun doWork(): Result {
        val nativePrefs = applicationContext.getSharedPreferences(
            KharchNotificationListenerService.PREFS_NAME,
            Context.MODE_PRIVATE
        )
        val token = nativePrefs.getString(KharchNotificationListenerService.KEY_AUTH_TOKEN, null)
        var backendUrl = nativePrefs.getString(
            KharchNotificationListenerService.KEY_BACKEND_URL,
            "https://kharch2026.vercel.app"
        ) ?: "https://kharch2026.vercel.app"

        if (token.isNullOrBlank()) {
            // Events stay safely in the local queue + local history. The app
            // triggers a flush as soon as the user signs in / token is saved.
            Log.w(TAG, "No auth_token available yet; keeping events locally")
            nativePrefs.edit()
                .putString(KharchNotificationListenerService.KEY_LAST_SYNC_STATUS, "NO_AUTH_TOKEN")
                .apply()
            return Result.success()
        }

        val eventsToSend: JSONArray
        synchronized(queueLock) {
            val queuePrefs = applicationContext.getSharedPreferences(QUEUE_PREFS_NAME, Context.MODE_PRIVATE)
            eventsToSend = parseArray(queuePrefs.getString(KEY_PENDING_EVENTS, "[]"))
        }

        if (eventsToSend.length() == 0) {
            nativePrefs.edit()
                .putInt(KharchNotificationListenerService.KEY_PENDING_QUEUE_COUNT, 0)
                .apply()
            return Result.success()
        }

        backendUrl = backendUrl.trimEnd('/')
        val endpoint = "$backendUrl/api/notifications/sync"

        return try {
            val url = URL(endpoint)
            val conn = url.openConnection() as HttpURLConnection
            conn.requestMethod = "POST"
            conn.setRequestProperty("Content-Type", "application/json")
            conn.setRequestProperty("Authorization", "Bearer $token")
            conn.doOutput = true
            conn.connectTimeout = 30000
            conn.readTimeout = 30000

            val body = JSONObject().apply {
                put("events", eventsToSend)
            }

            OutputStreamWriter(conn.outputStream).use { writer ->
                writer.write(body.toString())
                writer.flush()
            }

            val code = conn.responseCode
            conn.disconnect()

            when {
                code in 200..299 -> {
                    val syncedKeys = HashSet<String>()
                    for (i in 0 until eventsToSend.length()) {
                        val key = eventsToSend.optJSONObject(i)?.optString("idempotencyKey", "") ?: ""
                        if (key.isNotEmpty()) syncedKeys.add(key)
                    }
                    removeSyncedKeys(syncedKeys)

                    nativePrefs.edit()
                        .putLong(KharchNotificationListenerService.KEY_LAST_SYNC_TIMESTAMP, System.currentTimeMillis())
                        .putString(KharchNotificationListenerService.KEY_LAST_SYNC_STATUS, "OK")
                        .apply()

                    Log.d(TAG, "Batch synced ${eventsToSend.length()} notification(s) (HTTP $code)")
                    Result.success()
                }

                code == 401 -> {
                    nativePrefs.edit()
                        .putString(KharchNotificationListenerService.KEY_LAST_SYNC_STATUS, "AUTH_EXPIRED")
                        .apply()
                    Log.e(TAG, "Auth expired (HTTP 401) while syncing notifications")
                    Result.failure()
                }

                else -> {
                    nativePrefs.edit()
                        .putString(KharchNotificationListenerService.KEY_LAST_SYNC_STATUS, "RETRY_HTTP_$code")
                        .apply()
                    Log.w(TAG, "Sync returned HTTP $code; scheduling retry")
                    Result.retry()
                }
            }
        } catch (e: Exception) {
            nativePrefs.edit()
                .putString(KharchNotificationListenerService.KEY_LAST_SYNC_STATUS, "RETRY_NETWORK")
                .apply()
            Log.e(TAG, "Network error syncing notifications: ${e.message}")
            Result.retry()
        }
    }

    private fun removeSyncedKeys(syncedKeys: Set<String>) {
        synchronized(queueLock) {
            val queuePrefs = applicationContext.getSharedPreferences(QUEUE_PREFS_NAME, Context.MODE_PRIVATE)
            val current = parseArray(queuePrefs.getString(KEY_PENDING_EVENTS, "[]"))

            val remaining = JSONArray()
            for (i in 0 until current.length()) {
                val obj = current.optJSONObject(i) ?: continue
                val key = obj.optString("idempotencyKey", "")
                if (key.isEmpty() || !syncedKeys.contains(key)) {
                    remaining.put(obj)
                }
            }

            queuePrefs.edit().putString(KEY_PENDING_EVENTS, remaining.toString()).apply()

            val nativePrefs = applicationContext.getSharedPreferences(
                KharchNotificationListenerService.PREFS_NAME,
                Context.MODE_PRIVATE
            )
            nativePrefs.edit()
                .putInt(KharchNotificationListenerService.KEY_PENDING_QUEUE_COUNT, remaining.length())
                .apply()
        }
    }
}
