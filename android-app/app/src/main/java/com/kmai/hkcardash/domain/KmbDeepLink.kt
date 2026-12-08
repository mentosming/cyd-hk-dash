package com.kmai.hkcardash.domain

import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * Pure URI helper for deep-linking from the Glance Home Screen Widget into
 * the Compose Today KMB bus screen without Android framework dependencies so
 * it can be unit-tested on JVM.
 */
object KmbDeepLink {
    const val SCHEME = "hkcardash"
    const val HOST = "today"
    const val PATH_KMB = "/kmb"

    data class Payload(
        val route: String? = null,
        val bound: String? = null,
        val serviceType: String? = null,
        val stopId: String? = null,
        val openPicker: Boolean = false,
        val triggerRefresh: Boolean = true,
    )

    fun buildUriString(
        route: String? = null,
        bound: String? = null,
        serviceType: String? = null,
        stopId: String? = null,
        openPicker: Boolean = false,
        triggerRefresh: Boolean = true,
    ): String {
        val params = buildList {
            if (!route.isNullOrBlank()) add("route=${encode(route.trim().uppercase())}")
            if (!bound.isNullOrBlank()) add("bound=${encode(bound.trim().uppercase())}")
            if (!serviceType.isNullOrBlank()) add("serviceType=${encode(serviceType.trim())}")
            if (!stopId.isNullOrBlank()) add("stop=${encode(stopId.trim())}")
            if (openPicker) add("picker=1")
            add(if (triggerRefresh) "refresh=1" else "refresh=0")
        }
        val query = if (params.isEmpty()) "" else "?${params.joinToString("&")}"
        return "$SCHEME://$HOST$PATH_KMB$query"
    }

    fun parse(uriString: String?): Payload? {
        if (uriString.isNullOrBlank()) return null
        val uri = try {
            URI(uriString)
        } catch (_: Exception) {
            return null
        }
        if (!SCHEME.equals(uri.scheme, ignoreCase = true)) return null
        if (!HOST.equals(uri.host, ignoreCase = true)) return null
        if (uri.path != PATH_KMB && uri.path != "" && uri.path != "/") return null

        val queryMap = LinkedHashMap<String, String>()
        val rawQuery = uri.rawQuery.orEmpty()
        if (rawQuery.isNotEmpty()) {
            for (pair in rawQuery.split('&')) {
                if (pair.isEmpty()) continue
                val eq = pair.indexOf('=')
                if (eq <= 0) continue
                val k = decode(pair.substring(0, eq))
                val v = decode(pair.substring(eq + 1))
                queryMap[k] = v
            }
        }

        return Payload(
            route = queryMap["route"]?.takeIf { it.isNotBlank() },
            bound = queryMap["bound"]?.takeIf { it.isNotBlank() },
            serviceType = queryMap["serviceType"]?.takeIf { it.isNotBlank() },
            stopId = queryMap["stop"]?.takeIf { it.isNotBlank() },
            openPicker = queryMap["picker"] == "1" || queryMap["picker"].equals("true", ignoreCase = true),
            triggerRefresh = queryMap["refresh"] != "0" && !queryMap["refresh"].equals("false", ignoreCase = true),
        )
    }

    private fun encode(s: String): String = URLEncoder.encode(s, Charsets.UTF_8.name())
    private fun decode(s: String): String = URLDecoder.decode(s, Charsets.UTF_8.name())
}
