package com.kmai.hkcardash.alerts

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * Non-exported FCM service handling token rotation and data-only high-priority
 * bus arrival alert pushes in both foreground and background states.
 */
class BusAlertMessagingService : FirebaseMessagingService() {

    override fun onNewToken(token: String) {
        super.onNewToken(token)
        // Never log FCM tokens; hand off to shared runtime for installation update.
        BusAlertRuntime.onNewFcmToken(applicationContext, token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        super.onMessageReceived(message)
        val data = message.data
        if (data.isEmpty()) return

        val payload = BusAlertPushPayload.parseAndValidate(
            data = data,
            nowEpochMillis = System.currentTimeMillis(),
        ) ?: return

        BusAlertRuntime.onPushDelivered(applicationContext, payload)
        BusAlertNotificationHelper.showNotification(applicationContext, payload)
    }
}
