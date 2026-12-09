package com.kmai.hkcardash

import android.app.Application
import com.kmai.hkcardash.alerts.BusAlertNotificationHelper
import com.kmai.hkcardash.alerts.BusAlertRuntime

/**
 * Initializes the bus alert notification channel and optional FirebaseOptions
 * in [Application.onCreate] so cold-start FCM delivery works whenever local
 * Gradle build config is provided, while remaining fully functional without it.
 */
class HkCarDashApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        BusAlertNotificationHelper.ensureChannel(this)
        BusAlertRuntime.initializeFirebaseIfConfigured(this)
    }
}
