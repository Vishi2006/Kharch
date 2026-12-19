package com.kharch.kharch_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * After a reboot / app update, flush any locally queued notification or SMS
 * events so nothing captured before reboot is lost.
 */
class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            return
        }
        NotificationSyncWorker.enqueueFlush(context.applicationContext)
    }
}
