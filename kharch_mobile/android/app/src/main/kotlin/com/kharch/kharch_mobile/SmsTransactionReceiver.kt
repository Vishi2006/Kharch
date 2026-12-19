package com.kharch.kharch_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import android.telephony.SmsMessage
import android.util.Log

/**
 * Listens only for incoming bank / payment SMS alerts after the user grants
 * RECEIVE_SMS in the in-app permission screen. OTPs, personal chats, promos and
 * balance-only alerts are discarded on-device before anything is stored.
 */
class SmsTransactionReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "KharchSmsReceiver"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return

        val prefs = context.getSharedPreferences(
            KharchNotificationListenerService.PREFS_NAME,
            Context.MODE_PRIVATE
        )
        if (!prefs.getBoolean(KharchNotificationListenerService.KEY_AUTO_SYNC_ENABLED, true)) {
            return
        }

        val messages: Array<SmsMessage> = try {
            Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
        } catch (e: Exception) {
            Log.w(TAG, "Unable to read SMS intent: ${e.message}")
            return
        }
        if (messages.isEmpty()) return

        val sender = messages.firstOrNull()?.displayOriginatingAddress
            ?.trim()
            ?.ifEmpty { null }
            ?: "unknown_sender"

        val body = messages.joinToString(" ") { msg ->
            (msg.displayMessageBody ?: msg.messageBody ?: "").trim()
        }.replace(Regex("""\s+"""), " ").trim()
        if (body.isEmpty()) return

        val timestamp = messages.firstOrNull()?.timestampMillis
            ?.takeIf { it > 0L }
            ?: System.currentTimeMillis()

        prefs.edit()
            .putLong(KharchNotificationListenerService.KEY_LAST_SMS_SEEN_AT, System.currentTimeMillis())
            .putString(KharchNotificationListenerService.KEY_LAST_SMS_SENDER, sender)
            .apply()

        // requireBankKeyword=true prevents personal "I paid 500" messages from being captured.
        val event = TransactionParser.buildEvent(
            sourceApp = "sms:$sender",
            title = sender,
            body = body,
            timestamp = timestamp,
            requireBankKeyword = true
        )

        if (event == null) {
            Log.d(TAG, "Ignored non-financial SMS from $sender")
            return
        }

        Log.d(TAG, "Captured bank SMS transaction from $sender")
        NotificationSyncWorker.enqueueEvent(context.applicationContext, event)
    }
}
