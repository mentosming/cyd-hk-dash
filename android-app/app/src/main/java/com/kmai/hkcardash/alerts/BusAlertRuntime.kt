package com.kmai.hkcardash.alerts

import android.content.Context
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/**
 * Process-scoped runtime holder that initializes FirebaseOptions programmatically
 * only when Gradle-supplied build config exists, and shares a single
 * [BusAlertRepository] / auth / API client across UI and [BusAlertMessagingService].
 */
object BusAlertRuntime {
    private val lock = Any()
    private val backgroundScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var sharedRepository: BusAlertRepository? = null

    fun initializeFirebaseIfConfigured(
        context: Context,
        config: BusAlertConfig = BusAlertConfig.fromBuildConfig(),
    ): Boolean {
        if (!config.isFirebaseConfigured) return false
        val appContext = context.applicationContext
        return synchronized(lock) {
            if (FirebaseApp.getApps(appContext).isNotEmpty()) {
                true
            } else {
                try {
                    val options = FirebaseOptions.Builder()
                        .setProjectId(config.firebaseProjectId)
                        .setGcmSenderId(config.firebaseSenderId)
                        .setApplicationId(config.firebaseAppId)
                        .setApiKey(config.firebaseApiKey)
                        .build()
                    FirebaseApp.initializeApp(appContext, options) != null
                } catch (_: Exception) {
                    false
                }
            }
        }
    }

    fun repository(context: Context): BusAlertRepository {
        sharedRepository?.let { return it }
        return synchronized(lock) {
            sharedRepository ?: createRepository(context.applicationContext).also {
                sharedRepository = it
            }
        }
    }

    fun onNewFcmToken(context: Context, token: String) {
        val repo = repository(context)
        backgroundScope.launch {
            repo.onTokenRotated(token)
        }
    }

    fun onPushDelivered(context: Context, payload: BusAlertPushPayload) {
        val repo = repository(context)
        backgroundScope.launch {
            repo.onPushDelivered(payload)
        }
    }

    private fun createRepository(appContext: Context): BusAlertRepository {
        val config = BusAlertConfig.fromBuildConfig()
        val storage = DevicePrivateBusAlertStorage(appContext)
        val tokenProvider = FirebaseFcmTokenProvider(appContext, config)
        val apiClient = config.normalizedBaseUrl?.let { BusAlertsApiClient(it) }
        return BusAlertRepository(
            config = config,
            storage = storage,
            tokenProvider = tokenProvider,
            apiClient = apiClient,
        )
    }
}

private class FirebaseFcmTokenProvider(
    private val appContext: Context,
    private val config: BusAlertConfig,
) : FcmTokenProvider {
    override suspend fun getToken(): String? {
        if (!config.isFirebaseConfigured) return null
        if (!BusAlertRuntime.initializeFirebaseIfConfigured(appContext, config)) return null
        return suspendCancellableCoroutine { continuation ->
            try {
                FirebaseMessaging.getInstance().token
                    .addOnSuccessListener { token ->
                        if (continuation.isActive) {
                            continuation.resume(token?.trim()?.takeIf { it.isNotEmpty() })
                        }
                    }
                    .addOnFailureListener {
                        if (continuation.isActive) {
                            continuation.resume(null)
                        }
                    }
                    .addOnCanceledListener {
                        if (continuation.isActive) {
                            continuation.resume(null)
                        }
                    }
            } catch (_: Exception) {
                if (continuation.isActive) {
                    continuation.resume(null)
                }
            }
        }
    }
}
