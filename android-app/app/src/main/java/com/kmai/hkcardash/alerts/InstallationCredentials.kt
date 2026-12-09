package com.kmai.hkcardash.alerts

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Per-installation identity: UUIDv4 installId + 43-char canonical base64url
 * 32-byte random secret used as Bearer token for the bus alerts backend.
 */
@Serializable
data class InstallationCredentials(
    val installId: String,
    val secret: String,
) {
    companion object {
        private const val SECRET_BYTE_LENGTH = 32
        private const val SECRET_BASE64URL_LENGTH = 43
        private val BASE64URL_REGEX = Regex("^[A-Za-z0-9_-]{43}$")

        fun generate(random: SecureRandom = SecureRandom()): InstallationCredentials {
            val installId = UUID.randomUUID().toString().lowercase()
            val bytes = ByteArray(SECRET_BYTE_LENGTH)
            random.nextBytes(bytes)
            val secret = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
            return InstallationCredentials(installId = installId, secret = secret)
        }

        fun isValid(installId: String?, secret: String?): Boolean {
            if (BusAlertCanonical.normalizeUuid(installId) == null) return false
            if (secret == null || secret.length != SECRET_BASE64URL_LENGTH) return false
            if (!BASE64URL_REGEX.matches(secret)) return false
            return try {
                val decoded = Base64.getUrlDecoder().decode(secret)
                if (decoded.size != SECRET_BYTE_LENGTH) return false
                val reencoded = Base64.getUrlEncoder().withoutPadding().encodeToString(decoded)
                reencoded == secret
            } catch (_: Exception) {
                false
            }
        }
    }
}

@Serializable
data class TokenRegistrationState(
    val registeredInstallId: String? = null,
    val registeredToken: String? = null,
    val registeredBaseUrl: String? = null,
    val cachedFcmToken: String? = null,
)

@Serializable
data class PendingArmAttempt(
    val targetKey: String,
    val installId: String,
    val alertId: String,
    val leadMinutes: Int,
    val stopSequence: Int? = null,
    val notifyFromIso: String? = null,
    val notifyUntilIso: String? = null,
) {
    val notifyWindow: BusAlertNotifyWindow?
        get() = BusAlertNotifyWindow.fromOptionalIso(notifyFromIso, notifyUntilIso)

    fun sameArmIdentity(
        leadMinutes: Int,
        stopSequence: Int?,
        notifyWindow: BusAlertNotifyWindow?,
    ): Boolean {
        if (this.leadMinutes != leadMinutes || this.stopSequence != stopSequence) return false
        return this.notifyWindow == notifyWindow
    }
}

@Serializable
internal data class PersistedBusAlertsBundle(
    val registration: TokenRegistrationState = TokenRegistrationState(),
    val alertsByTargetKey: Map<String, BusAlertRecord> = emptyMap(),
    val pendingAttemptsByTargetKey: Map<String, PendingArmAttempt> = emptyMap(),
)

/**
 * Abstraction for device-private alert storage so repository logic can be
 * tested deterministically on the JVM without Android framework dependencies.
 */
interface BusAlertStorage {
    fun getOrCreateCredentials(): InstallationCredentials
    fun readRegistrationState(): TokenRegistrationState
    fun saveRegistrationState(state: TokenRegistrationState)
    fun readAllAlerts(): Map<String, BusAlertRecord>
    fun saveAllAlerts(alerts: Map<String, BusAlertRecord>)
    fun readPendingAttempts(): Map<String, PendingArmAttempt> = emptyMap()
    fun savePendingAttempts(attempts: Map<String, PendingArmAttempt>) {}
}

/**
 * Device-private, non-backed-up storage rooted in [Context.getNoBackupFilesDir].
 *
 * Installation credentials are encrypted with an Android Keystore AES-256-GCM key
 * when available, and always written exclusively inside `noBackupFilesDir` so
 * neither Android Auto Backup nor device-to-device transfer exports device secrets.
 */
class DevicePrivateBusAlertStorage(
    context: Context,
) : BusAlertStorage {
    private val appContext = context.applicationContext
    private val noBackupDir: File = appContext.noBackupFilesDir
    private val lock = Any()

    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    private val encryptedCredsFile: File
        get() = File(noBackupDir, CREDENTIALS_ENCRYPTED_FILE)

    private val fallbackCredsFile: File
        get() = File(noBackupDir, CREDENTIALS_FALLBACK_FILE)

    private val stateFile: File
        get() = File(noBackupDir, STATE_FILE)

    override fun getOrCreateCredentials(): InstallationCredentials = synchronized(lock) {
        readCredentialsLocked()?.let { return it }
        val generated = InstallationCredentials.generate()
        writeCredentialsLocked(generated)
        generated
    }

    override fun readRegistrationState(): TokenRegistrationState = synchronized(lock) {
        readBundleLocked().registration
    }

    override fun saveRegistrationState(state: TokenRegistrationState) = synchronized(lock) {
        val current = readBundleLocked()
        writeBundleLocked(current.copy(registration = state))
    }

    override fun readAllAlerts(): Map<String, BusAlertRecord> = synchronized(lock) {
        readBundleLocked().alertsByTargetKey
    }

    override fun saveAllAlerts(alerts: Map<String, BusAlertRecord>) = synchronized(lock) {
        val current = readBundleLocked()
        writeBundleLocked(current.copy(alertsByTargetKey = alerts))
    }

    override fun readPendingAttempts(): Map<String, PendingArmAttempt> = synchronized(lock) {
        readBundleLocked().pendingAttemptsByTargetKey
    }

    override fun savePendingAttempts(attempts: Map<String, PendingArmAttempt>) = synchronized(lock) {
        val current = readBundleLocked()
        writeBundleLocked(current.copy(pendingAttemptsByTargetKey = attempts))
    }

    private fun readCredentialsLocked(): InstallationCredentials? {
        if (encryptedCredsFile.isFile) {
            val decrypted = try {
                decryptWithKeystore(encryptedCredsFile.readBytes())
            } catch (_: Exception) {
                null
            }
            val parsed = decrypted?.let(::decodeCredentials)
            if (parsed != null && InstallationCredentials.isValid(parsed.installId, parsed.secret)) {
                return parsed
            }
        }
        if (fallbackCredsFile.isFile) {
            val raw = try {
                fallbackCredsFile.readText(Charsets.UTF_8)
            } catch (_: Exception) {
                null
            }
            val parsed = raw?.let(::decodeCredentials)
            if (parsed != null && InstallationCredentials.isValid(parsed.installId, parsed.secret)) {
                return parsed
            }
        }
        return null
    }

    private fun writeCredentialsLocked(credentials: InstallationCredentials) {
        noBackupDir.mkdirs()
        val encoded = json.encodeToString(credentials)
        val encrypted = try {
            encryptWithKeystore(encoded.toByteArray(Charsets.UTF_8))
        } catch (_: Exception) {
            null
        }
        if (encrypted != null) {
            atomicWriteBytes(encryptedCredsFile, encrypted)
            if (fallbackCredsFile.exists()) {
                fallbackCredsFile.delete()
            }
        } else {
            atomicWriteBytes(fallbackCredsFile, encoded.toByteArray(Charsets.UTF_8))
            if (encryptedCredsFile.exists()) {
                encryptedCredsFile.delete()
            }
        }
    }

    private fun decodeCredentials(raw: String): InstallationCredentials? = try {
        json.decodeFromString<InstallationCredentials>(raw)
    } catch (_: Exception) {
        null
    }

    private fun readBundleLocked(): PersistedBusAlertsBundle {
        if (!stateFile.isFile) return PersistedBusAlertsBundle()
        return try {
            val raw = stateFile.readText(Charsets.UTF_8)
            json.decodeFromString<PersistedBusAlertsBundle>(raw)
        } catch (_: Exception) {
            PersistedBusAlertsBundle()
        }
    }

    private fun writeBundleLocked(bundle: PersistedBusAlertsBundle) {
        noBackupDir.mkdirs()
        val encoded = json.encodeToString(bundle).toByteArray(Charsets.UTF_8)
        atomicWriteBytes(stateFile, encoded)
    }

    private fun atomicWriteBytes(target: File, bytes: ByteArray) {
        val temp = File(target.parentFile, "${target.name}.tmp")
        temp.writeBytes(bytes)
        if (!temp.renameTo(target)) {
            target.writeBytes(bytes)
            temp.delete()
        }
    }

    private fun getOrCreateKeystoreKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = keyStore.getKey(KEYSTORE_ALIAS, null) as? SecretKey
        if (existing != null) return existing

        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            ANDROID_KEYSTORE,
        )
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    private fun encryptWithKeystore(plaintext: ByteArray): ByteArray {
        val key = getOrCreateKeystoreKey()
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(plaintext)
        return ByteArray(1 + iv.size + ciphertext.size).apply {
            this[0] = iv.size.toByte()
            System.arraycopy(iv, 0, this, 1, iv.size)
            System.arraycopy(ciphertext, 0, this, 1 + iv.size, ciphertext.size)
        }
    }

    private fun decryptWithKeystore(blob: ByteArray): String? {
        if (blob.size < 2) return null
        val ivLen = blob[0].toInt() and 0xFF
        if (ivLen <= 0 || blob.size <= 1 + ivLen) return null
        val iv = blob.copyOfRange(1, 1 + ivLen)
        val ciphertext = blob.copyOfRange(1 + ivLen, blob.size)
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val key = keyStore.getKey(KEYSTORE_ALIAS, null) as? SecretKey ?: return null
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
        return cipher.doFinal(ciphertext).toString(Charsets.UTF_8)
    }

    private companion object {
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val KEYSTORE_ALIAS = "hkcardash_bus_alerts_install_key_v1"
        const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
        const val GCM_TAG_BITS = 128
        const val CREDENTIALS_ENCRYPTED_FILE = "bus_alerts_install.enc"
        const val CREDENTIALS_FALLBACK_FILE = "bus_alerts_install.dat"
        const val STATE_FILE = "bus_alerts_state.json"
    }
}
