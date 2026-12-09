package com.kmai.hkcardash.alerts

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

data class BusAlertsHttpResponse(
    val statusCode: Int,
    val body: String,
)

interface BusAlertsHttpTransport {
    suspend fun request(
        method: String,
        url: String,
        bearerSecret: String,
        jsonBody: String? = null,
    ): BusAlertsHttpResponse
}

class UrlConnectionBusAlertsTransport(
    private val connectTimeoutMs: Int = 12_000,
    private val readTimeoutMs: Int = 12_000,
) : BusAlertsHttpTransport {
    override suspend fun request(
        method: String,
        url: String,
        bearerSecret: String,
        jsonBody: String?,
    ): BusAlertsHttpResponse = withContext(Dispatchers.IO) {
        val parsedUrl = URL(url)
        require("https".equals(parsedUrl.protocol, ignoreCase = true)) {
            "Bus alerts endpoint must use HTTPS"
        }
        val conn = (parsedUrl.openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutMs
            setRequestProperty("Accept", "application/json")
            setRequestProperty("Authorization", "Bearer $bearerSecret")
            setRequestProperty("User-Agent", "HKCarDash-Android/0.1")
            if (jsonBody != null) {
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
            }
        }
        try {
            if (jsonBody != null) {
                conn.outputStream.bufferedWriter(Charsets.UTF_8).use { writer ->
                    writer.write(jsonBody)
                }
            }
            val statusCode = conn.responseCode
            val stream = if (statusCode in 200..299) conn.inputStream else conn.errorStream
            val body = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            BusAlertsHttpResponse(statusCode = statusCode, body = body)
        } finally {
            conn.disconnect()
        }
    }
}

sealed interface BusAlertsApiResult<out T> {
    data class Success<T>(val value: T, val statusCode: Int) : BusAlertsApiResult<T>
    data class Conflict(val currentAlert: BusAlertRecord?, val message: String) : BusAlertsApiResult<Nothing>
    data class ValidationError(val message: String) : BusAlertsApiResult<Nothing>
    data class RateLimited(val message: String) : BusAlertsApiResult<Nothing>
    data class PushUnavailable(val message: String) : BusAlertsApiResult<Nothing>
    data class UpstreamUnavailable(val message: String) : BusAlertsApiResult<Nothing>
    data class NotFound(val message: String) : BusAlertsApiResult<Nothing>
    data class AuthError(val statusCode: Int, val message: String) : BusAlertsApiResult<Nothing>
    data class NetworkError(val message: String) : BusAlertsApiResult<Nothing>
}

/**
 * Shared HTTPS API client for the 香港有格 one-shot bus arrival alerts backend.
 *
 * Uses a single Bearer auth helper and strict canonical validation; never logs
 * device tokens or installation secrets.
 */
class BusAlertsApiClient(
    baseUrl: String,
    private val transport: BusAlertsHttpTransport = UrlConnectionBusAlertsTransport(),
) {
    val normalizedBaseUrl: String = requireNotNull(BusAlertConfig.normalizeHttpsBaseUrl(baseUrl)) {
        "BUS_ALERTS_BASE_URL must be a valid HTTPS URL"
    }

    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    suspend fun registerInstallation(
        credentials: InstallationCredentials,
        fcmToken: String,
    ): BusAlertsApiResult<Unit> {
        if (!InstallationCredentials.isValid(credentials.installId, credentials.secret)) {
            return BusAlertsApiResult.AuthError(400, "裝置憑證格式無效")
        }
        val trimmedToken = fcmToken.trim()
        if (trimmedToken.isEmpty()) {
            return BusAlertsApiResult.ValidationError("尚未取得推送裝置權杖")
        }

        val payload = buildJsonObject {
            put("platform", "android")
            put("token", trimmedToken)
        }.toString()

        val response = executeSafely(
            method = "PUT",
            path = "/v1/installations/${credentials.installId}",
            bearerSecret = credentials.secret,
            jsonBody = payload,
        ) ?: return BusAlertsApiResult.NetworkError("無法連接到站提醒伺服器")

        return when (response.statusCode) {
            in 200..299 -> BusAlertsApiResult.Success(Unit, response.statusCode)
            401, 403 -> BusAlertsApiResult.AuthError(
                response.statusCode,
                extractServerMessage(response.body) ?: "裝置驗證失敗（HTTP ${response.statusCode}）",
            )
            422 -> BusAlertsApiResult.ValidationError(extractErrorMessage(response.body) ?: "裝置註冊資料無效")
            429 -> BusAlertsApiResult.RateLimited(
                extractServerMessage(response.body) ?: "請求過於頻密，請稍後再試",
            )
            503 -> map503(
                body = response.body,
                defaultUpstreamMessage = "提醒服務暫時未能連線，請稍後再試",
                defaultPushMessage = "推送通知服務暫時不可用，未能完成裝置註冊，請稍後再試",
            )
            else -> BusAlertsApiResult.NetworkError(
                extractErrorMessage(response.body) ?: "裝置註冊失敗（HTTP ${response.statusCode}）"
            )
        }
    }

    suspend fun upsertAlert(
        credentials: InstallationCredentials,
        alertId: String,
        target: BusAlertTarget,
        leadMinutes: Int,
    ): BusAlertsApiResult<BusAlertRecord> {
        if (!InstallationCredentials.isValid(credentials.installId, credentials.secret)) {
            return BusAlertsApiResult.AuthError(400, "裝置憑證格式無效")
        }
        val normalizedAlertId = BusAlertCanonical.normalizeUuid(alertId)
            ?: return BusAlertsApiResult.ValidationError("提醒編號格式無效")
        val normalizedStopId = BusAlertCanonical.normalizeStopId(target.stopId)
            ?: return BusAlertsApiResult.ValidationError("車站編號格式無效")
        val normalizedRoute = BusAlertCanonical.normalizeRoute(target.route)
            ?: return BusAlertsApiResult.ValidationError("路線編號格式無效")
        val normalizedDirection = BusAlertCanonical.normalizeDirection(target.direction)
            ?: return BusAlertsApiResult.ValidationError("方向格式無效")
        val normalizedServiceType = BusAlertCanonical.normalizeServiceType(target.serviceType)
            ?: return BusAlertsApiResult.ValidationError("班次類型無效")
        val normalizedLead = BusAlertCanonical.normalizeLeadMinutes(leadMinutes)
            ?: return BusAlertsApiResult.ValidationError("提醒提前時間必須為 3、5 或 10 分鐘")
        if (target.stopSequence != null && target.stopSequence < 1) {
            return BusAlertsApiResult.ValidationError("站序格式無效")
        }

        val payload = buildJsonObject {
            put("stopId", normalizedStopId)
            put("route", normalizedRoute)
            put("direction", normalizedDirection)
            put("serviceType", normalizedServiceType)
            target.stopSequence?.let { put("stopSequence", it) }
            put("leadMinutes", normalizedLead)
        }.toString()

        val response = executeSafely(
            method = "PUT",
            path = "/v1/installations/${credentials.installId}/alerts/$normalizedAlertId",
            bearerSecret = credentials.secret,
            jsonBody = payload,
        ) ?: return BusAlertsApiResult.NetworkError("無法連接到站提醒伺服器，請重試")

        return mapAlertResponse(response, allowEmptyCancel = false)
    }

    /**
     * Creates a scheduled window alert. Never falls back to the immediate `/alerts/` PUT:
     * a legacy server that does not know this path must not silently arm an instant alert.
     */
    suspend fun upsertScheduledAlert(
        credentials: InstallationCredentials,
        alertId: String,
        target: BusAlertTarget,
        leadMinutes: Int,
        notifyWindow: BusAlertNotifyWindow,
    ): BusAlertsApiResult<BusAlertRecord> {
        if (!InstallationCredentials.isValid(credentials.installId, credentials.secret)) {
            return BusAlertsApiResult.AuthError(400, "裝置憑證格式無效")
        }
        val normalizedAlertId = BusAlertCanonical.normalizeUuid(alertId)
            ?: return BusAlertsApiResult.ValidationError("提醒編號格式無效")
        val normalizedStopId = BusAlertCanonical.normalizeStopId(target.stopId)
            ?: return BusAlertsApiResult.ValidationError("車站編號格式無效")
        val normalizedRoute = BusAlertCanonical.normalizeRoute(target.route)
            ?: return BusAlertsApiResult.ValidationError("路線編號格式無效")
        val normalizedDirection = BusAlertCanonical.normalizeDirection(target.direction)
            ?: return BusAlertsApiResult.ValidationError("方向格式無效")
        val normalizedServiceType = BusAlertCanonical.normalizeServiceType(target.serviceType)
            ?: return BusAlertsApiResult.ValidationError("班次類型無效")
        val normalizedLead = BusAlertCanonical.normalizeLeadMinutes(leadMinutes)
            ?: return BusAlertsApiResult.ValidationError("提醒提前時間必須為 3、5 或 10 分鐘")
        if (target.stopSequence != null && target.stopSequence < 1) {
            return BusAlertsApiResult.ValidationError("站序格式無效")
        }
        if (notifyWindow.notifyUntilEpochMillis <= notifyWindow.notifyFromEpochMillis) {
            return BusAlertsApiResult.ValidationError("結束時間必須晚於開始時間。")
        }

        val (notifyFrom, notifyUntil) = notifyWindow.toWireIso()
        val payload = buildJsonObject {
            put("stopId", normalizedStopId)
            put("route", normalizedRoute)
            put("direction", normalizedDirection)
            put("serviceType", normalizedServiceType)
            target.stopSequence?.let { put("stopSequence", it) }
            put("leadMinutes", normalizedLead)
            put("notifyFrom", notifyFrom)
            put("notifyUntil", notifyUntil)
        }.toString()

        val response = executeSafely(
            method = "PUT",
            path = "/v1/installations/${credentials.installId}/scheduled-alerts/$normalizedAlertId",
            bearerSecret = credentials.secret,
            jsonBody = payload,
        ) ?: return BusAlertsApiResult.NetworkError("無法連接到站提醒伺服器，請重試")

        if (response.statusCode == 404 || response.statusCode == 405) {
            return BusAlertsApiResult.NotFound("伺服器尚未支援指定時段提醒，未有改為即時提醒。")
        }
        return mapAlertResponse(response, allowEmptyCancel = false)
    }

    suspend fun getAlert(
        credentials: InstallationCredentials,
        alertId: String,
    ): BusAlertsApiResult<BusAlertRecord> {
        if (!InstallationCredentials.isValid(credentials.installId, credentials.secret)) {
            return BusAlertsApiResult.AuthError(400, "裝置憑證格式無效")
        }
        val normalizedAlertId = BusAlertCanonical.normalizeUuid(alertId)
            ?: return BusAlertsApiResult.ValidationError("提醒編號格式無效")

        val response = executeSafely(
            method = "GET",
            path = "/v1/installations/${credentials.installId}/alerts/$normalizedAlertId",
            bearerSecret = credentials.secret,
        ) ?: return BusAlertsApiResult.NetworkError("無法讀取提醒狀態")

        return mapAlertResponse(response, allowEmptyCancel = false)
    }

    suspend fun cancelAlert(
        credentials: InstallationCredentials,
        alertId: String,
    ): BusAlertsApiResult<BusAlertRecord?> {
        if (!InstallationCredentials.isValid(credentials.installId, credentials.secret)) {
            return BusAlertsApiResult.AuthError(400, "裝置憑證格式無效")
        }
        val normalizedAlertId = BusAlertCanonical.normalizeUuid(alertId)
            ?: return BusAlertsApiResult.ValidationError("提醒編號格式無效")

        val response = executeSafely(
            method = "DELETE",
            path = "/v1/installations/${credentials.installId}/alerts/$normalizedAlertId",
            bearerSecret = credentials.secret,
        ) ?: return BusAlertsApiResult.NetworkError("無法取消提醒，請稍後再試")

        return when (response.statusCode) {
            204 -> BusAlertsApiResult.Success(null, 204)
            200 -> {
                val parsed = parseAlertRecord(response.body)
                if (parsed != null) {
                    BusAlertsApiResult.Success(parsed, 200)
                } else {
                    BusAlertsApiResult.NetworkError("伺服器取消回應格式異常")
                }
            }
            404 -> BusAlertsApiResult.NotFound(extractServerMessage(response.body) ?: "找不到此提醒")
            409 -> BusAlertsApiResult.Conflict(
                currentAlert = parseAlertRecord(response.body),
                message = extractServerMessage(response.body) ?: "提醒正在傳送中，未能取消",
            )
            401, 403 -> BusAlertsApiResult.AuthError(
                response.statusCode,
                extractServerMessage(response.body) ?: "裝置驗證失敗（HTTP ${response.statusCode}）",
            )
            429 -> BusAlertsApiResult.RateLimited(
                extractServerMessage(response.body) ?: "請求過於頻密，請稍後再試",
            )
            503 -> map503(
                body = response.body,
                defaultUpstreamMessage = "提醒服務暫時未能連線",
                defaultPushMessage = "推送通知服務暫時不可用，請稍後再試",
            )
            else -> BusAlertsApiResult.NetworkError(
                extractErrorMessage(response.body) ?: "取消提醒失敗（HTTP ${response.statusCode}）"
            )
        }
    }

    private suspend fun executeSafely(
        method: String,
        path: String,
        bearerSecret: String,
        jsonBody: String? = null,
    ): BusAlertsHttpResponse? = try {
        transport.request(
            method = method,
            url = "$normalizedBaseUrl$path",
            bearerSecret = bearerSecret,
            jsonBody = jsonBody,
        )
    } catch (_: IOException) {
        null
    } catch (_: Exception) {
        null
    }

    private fun mapAlertResponse(
        response: BusAlertsHttpResponse,
        allowEmptyCancel: Boolean,
    ): BusAlertsApiResult<BusAlertRecord> = when (response.statusCode) {
        200, 201 -> {
            val record = parseAlertRecord(response.body)
            if (record != null) {
                BusAlertsApiResult.Success(record, response.statusCode)
            } else {
                BusAlertsApiResult.NetworkError("伺服器回應格式異常")
            }
        }
        401, 403 -> BusAlertsApiResult.AuthError(
            response.statusCode,
            extractServerMessage(response.body) ?: "裝置驗證失敗（HTTP ${response.statusCode}）",
        )
        404 -> BusAlertsApiResult.NotFound(extractServerMessage(response.body) ?: "找不到此提醒")
        409 -> BusAlertsApiResult.Conflict(
            currentAlert = parseAlertRecord(response.body),
            message = extractServerMessage(response.body) ?: "提醒狀態已變更或參數衝突",
        )
        422 -> BusAlertsApiResult.ValidationError(
            extractErrorMessage(response.body) ?: "未能核對路線與車站資料（請由車站清單選擇準確站序）"
        )
        429 -> BusAlertsApiResult.RateLimited(
            extractServerMessage(response.body) ?: "已達提醒上限或請求過密，請稍後再試",
        )
        503 -> map503(
            body = response.body,
            defaultUpstreamMessage = "九巴數據或提醒服務暫時未能連線，未有設定提醒",
            defaultPushMessage = "推送通知服務暫時不可用，未有設定提醒，請稍後再試",
        )
        else -> {
            if (allowEmptyCancel && response.statusCode == 204) {
                BusAlertsApiResult.NotFound("已取消")
            } else {
                BusAlertsApiResult.NetworkError(
                    extractErrorMessage(response.body) ?: "提醒請求失敗（HTTP ${response.statusCode}）"
                )
            }
        }
    }

    internal fun parseAlertRecord(rawJson: String): BusAlertRecord? {
        if (rawJson.isBlank()) return null
        val root = try {
            json.parseToJsonElement(rawJson) as? JsonObject
        } catch (_: Exception) {
            null
        } ?: return null

        val alertObj = (root["alert"] as? JsonObject) ?: root
        val id = BusAlertCanonical.normalizeUuid(alertObj.stringOrNull("id")) ?: return null
        val state = BusAlertState.fromWire(alertObj.stringOrNull("state")) ?: return null
        val expiresAtIso = alertObj.stringOrNull("expiresAt")?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val expiresAtEpochMillis = BusAlertCanonical.parseIsoEpochMillis(expiresAtIso) ?: return null
        val stopId = BusAlertCanonical.normalizeStopId(alertObj.stringOrNull("stopId")) ?: return null
        val route = BusAlertCanonical.normalizeRoute(alertObj.stringOrNull("route")) ?: return null
        val direction = BusAlertCanonical.normalizeDirection(alertObj.stringOrNull("direction")) ?: return null
        val serviceType = BusAlertCanonical.normalizeServiceType(alertObj.scalarAsString("serviceType")) ?: return null
        val (seqValid, stopSequence) = BusAlertCanonical.parseOptionalStopSequence(alertObj.scalarAsString("stopSequence"))
        if (!seqValid) return null
        val leadMinutes = BusAlertCanonical.normalizeLeadMinutes(
            alertObj.scalarAsString("leadMinutes")?.toIntOrNull()
        ) ?: return null
        val notifyFromIso = alertObj.stringOrNull("notifyFrom")?.trim()?.takeIf { it.isNotEmpty() }
        val notifyUntilIso = alertObj.stringOrNull("notifyUntil")?.trim()?.takeIf { it.isNotEmpty() }
        if (notifyFromIso != null && BusAlertCanonical.parseIsoEpochMillis(notifyFromIso) == null) return null
        if (notifyUntilIso != null && BusAlertCanonical.parseIsoEpochMillis(notifyUntilIso) == null) return null
        if (notifyFromIso != null || notifyUntilIso != null) {
            val window = BusAlertNotifyWindow.fromOptionalIso(notifyFromIso, notifyUntilIso) ?: return null
            if (window.notifyUntilEpochMillis != expiresAtEpochMillis) return null
        }

        return BusAlertRecord(
            id = id,
            state = state,
            expiresAtIso = expiresAtIso,
            expiresAtEpochMillis = expiresAtEpochMillis,
            stopId = stopId,
            route = route,
            direction = direction,
            serviceType = serviceType,
            stopSequence = stopSequence,
            leadMinutes = leadMinutes,
            notifyFromIso = notifyFromIso,
            notifyUntilIso = notifyUntilIso,
        )
    }

    private fun map503(
        body: String,
        defaultUpstreamMessage: String,
        defaultPushMessage: String,
    ): BusAlertsApiResult<Nothing> {
        val errorCode = extractErrorCode(body)?.lowercase()
        val serverMessage = extractServerMessage(body)
        return if (errorCode == "push_unavailable") {
            val message = if (serverMessage != null) {
                "推送通知服務暫時不可用：$serverMessage"
            } else {
                defaultPushMessage
            }
            BusAlertsApiResult.PushUnavailable(message)
        } else {
            BusAlertsApiResult.UpstreamUnavailable(serverMessage ?: defaultUpstreamMessage)
        }
    }

    private fun extractServerMessage(rawJson: String): String? {
        if (rawJson.isBlank()) return null
        val root = try {
            json.parseToJsonElement(rawJson) as? JsonObject
        } catch (_: Exception) {
            null
        } ?: return null
        return root.stringOrNull("message")?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun extractErrorCode(rawJson: String): String? {
        if (rawJson.isBlank()) return null
        val root = try {
            json.parseToJsonElement(rawJson) as? JsonObject
        } catch (_: Exception) {
            null
        } ?: return null
        return root.stringOrNull("error")?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun extractErrorMessage(rawJson: String): String? =
        extractServerMessage(rawJson) ?: extractErrorCode(rawJson)

    private fun JsonObject.stringOrNull(key: String): String? {
        val elem: JsonElement = this[key] ?: return null
        if (elem is JsonNull) return null
        return (elem as? JsonPrimitive)?.takeIf { it.isString }?.content
    }

    private fun JsonObject.scalarAsString(key: String): String? {
        val elem: JsonElement = this[key] ?: return null
        if (elem is JsonNull) return null
        return (elem as? JsonPrimitive)?.content
    }
}
