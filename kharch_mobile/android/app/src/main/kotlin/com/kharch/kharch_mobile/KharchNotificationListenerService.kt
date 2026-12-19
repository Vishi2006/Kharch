package com.kharch.kharch_mobile

import android.Manifest
import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

class KharchNotificationListenerService : NotificationListenerService() {

    companion object {
        private const val TAG = "KharchNotifService"
        const val PREFS_NAME = "KharchNativePrefs"
        const val KEY_AUTH_TOKEN = "auth_token"
        const val KEY_BACKEND_URL = "backend_url"
        const val KEY_AUTO_SYNC_ENABLED = "auto_sync_enabled"

        // Debug diagnostic keys
        const val KEY_SERVICE_CONNECTED = "service_connected"
        const val KEY_SERVICE_CONNECTED_AT = "service_connected_at"
        const val KEY_LAST_NOTIFICATION_SEEN_AT = "last_notification_seen_at"
        const val KEY_LAST_CAPTURED_PACKAGE = "last_captured_package"
        const val KEY_LAST_CAPTURE_AT = "last_capture_at"
        const val KEY_LAST_SYNC_STATUS = "last_sync_status"
        const val KEY_LAST_SYNC_TIMESTAMP = "last_sync_timestamp"
        const val KEY_PENDING_QUEUE_COUNT = "pending_queue_count"
        const val KEY_LOCAL_EVENTS_COUNT = "local_events_count"
        const val KEY_LAST_SMS_SEEN_AT = "last_sms_seen_at"
        const val KEY_LAST_SMS_SENDER = "last_sms_sender"

        // Allowlisted UPI, banking, wallet & payment bank applications
        private val PAYMENT_ALLOWLIST = setOf(
            // UPI / wallets / fintech
            "com.phonepe.app",
            "com.google.android.apps.nbu.paisa.user",
            "net.one97.paytm",
            "in.org.npci.upiapp",
            "com.dreamplug.androidapp",              // CRED
            "com.dreamplug.android.cards",
            "money.super.app",                       // Super.money
            "money.jupiter",                         // Jupiter
            "com.epifi.paisa",                       // Fi
            "com.fampay.in",                         // FamPay
            "com.navi.app",                          // Navi
            "com.naviapp",
            "com.mobikwik_new",                      // MobiKwik
            "com.freecharge.android",                // Freecharge
            "com.samsung.android.spay",              // Samsung Pay
            "com.whatsapp",                          // Bank alerts over WhatsApp
            "in.amazon.mShop.android.shopping",      // Amazon Pay
            // Banks
            "com.sbi.upi",
            "com.sbi.lotusintouch",                  // SBI YONO
            "com.sbi.cardapp",
            "com.hdfcbank.android",
            "com.hdfcbank.android.now",              // HDFC Now
            "com.hdfcbank.payzapp",                  // PayZapp
            "com.csam.icici.bank.imobile",           // ICICI iMobile
            "com.icicibank.pockets",                 // ICICI Pockets
            "com.axis.mobile",
            "com.axis.bank.mobile",
            "com.msf.kbank.mobile",                  // Kotak
            "com.bankofbaroda.mconnect",
            "com.bankofbaroda.upi",
            "com.canarabank.mobility",
            "com.indusind.mobile",
            "in.co.yesbank",
            "com.idfcfirstbank.optimus",             // IDFC FIRST
            "com.fedmobile.fedmobile",               // Federal Bank
            "com.rblbank.mobilebanking",
            "com.pnb.mobilebanking",
            "com.unionbankofindia.mobilebanking",
            "com.dbs.dbstw",
            "com.hsbc.hsbcindia",
            "com.scb.scmobile",
            "com.citi.citimobile",
            "com.aubanking",
            "com.bandhanbank.mobilebanking"
        )

        // Allowlisted SMS & messaging applications (require banking keyword + amount)
        private val SMS_ALLOWLIST = setOf(
            "com.google.android.apps.messaging",
            "com.samsung.android.messaging",
            "com.android.mms",
            "com.truecaller",
            "com.microsoft.android.smsorganizer",
            "org.thoughtcrime.securesms",
            "com.oneplus.mms",
            "com.coloros.mms",
            "com.miui.sms",
            "com.vivo.mms",
            "com.transsion.sms"
        )
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        Log.d(TAG, "NotificationListenerService connected")
        CaptureEventReceiver.send(applicationContext, CaptureEventReceiver.ACTION_LISTENER_CONNECTED)
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        Log.w(TAG, "NotificationListenerService disconnected; requesting rebind")
        CaptureEventReceiver.send(applicationContext, CaptureEventReceiver.ACTION_LISTENER_DISCONNECTED)
        try {
            requestRebind(ComponentName(this, KharchNotificationListenerService::class.java))
        } catch (e: Exception) {
            Log.e(TAG, "Failed to requestRebind: ${e.message}")
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        try {
            requestRebind(ComponentName(this, KharchNotificationListenerService::class.java))
        } catch (_: Exception) {}
    }

    override fun onDestroy() {
        try {
            requestRebind(ComponentName(this, KharchNotificationListenerService::class.java))
        } catch (_: Exception) {}
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return

        val flags = sbn.notification.flags
        if ((flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        if ((flags and Notification.FLAG_ONGOING_EVENT) != 0) return

        val pkgName = sbn.packageName

        val isPaymentApp = PAYMENT_ALLOWLIST.contains(pkgName)
        val isSmsApp = SMS_ALLOWLIST.contains(pkgName)
        val isKnownApp = isPaymentApp || isSmsApp

        // Avoid double-capturing the same bank SMS: when RECEIVE_SMS is granted,
        // SmsTransactionReceiver handles SMS directly and more reliably.
        if (isSmsApp && ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.RECEIVE_SMS
            ) == PackageManager.PERMISSION_GRANTED
        ) {
            return
        }

        CaptureEventReceiver.send(
            applicationContext,
            CaptureEventReceiver.ACTION_NOTIFICATION_SEEN,
            pkg = pkgName
        )

        val extras = sbn.notification.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        val bigTitle = extras.getCharSequence(Notification.EXTRA_TITLE_BIG)?.toString() ?: ""
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString() ?: ""
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString() ?: ""
        val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString() ?: ""
        val summaryText = extras.getCharSequence(Notification.EXTRA_SUMMARY_TEXT)?.toString() ?: ""
        val textLines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.mapNotNull { it?.toString()?.trim() }
            ?.filter { it.isNotEmpty() }
            ?: emptyList()

        val messagingStyle = try {
            NotificationCompat.MessagingStyle
                .extractMessagingStyleFromNotification(sbn.notification)
        } catch (_: Exception) {
            null
        }
        val latestMessageText = messagingStyle?.messages?.lastOrNull()?.text?.toString() ?: ""

        val bodyParts = ArrayList<String>()
        if (bigText.isNotBlank()) bodyParts.add(bigText.trim())
        if (text.isNotBlank()) bodyParts.add(text.trim())
        if (latestMessageText.isNotBlank()) bodyParts.add(latestMessageText.trim())
        if (subText.isNotBlank()) bodyParts.add(subText.trim())
        if (summaryText.isNotBlank()) bodyParts.add(summaryText.trim())
        bodyParts.addAll(textLines)

        val body = bodyParts
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()
            .joinToString(" ")
            .trim()
        val displayTitle = title.ifBlank { bigTitle }.trim()

        if (displayTitle.isEmpty() && body.isEmpty()) return

        // Unknown package: capture only if the alert clearly uses a financial rail
        // (UPI/bank/card/debited/paid-to etc.). This covers every installed payment
        // or bank app without hardcoding its package name.
        if (!isKnownApp && !TransactionParser.matchesFinancialRail("$displayTitle $body")) {
            return
        }

        val event = TransactionParser.buildEvent(
            sourceApp = pkgName,
            title = displayTitle,
            body = body,
            timestamp = sbn.postTime,
            requireBankKeyword = isSmsApp
        )

        if (event == null) {
            Log.d(TAG, "Ignored non-transaction notification from $pkgName")
            return
        }

        Log.d(TAG, "Captured payment notification from $pkgName: ${event.optDouble("amount")}")
        CaptureEventReceiver.send(
            applicationContext,
            CaptureEventReceiver.ACTION_CAPTURE_EVENT,
            pkg = pkgName,
            eventJson = event.toString()
        )
    }
}
