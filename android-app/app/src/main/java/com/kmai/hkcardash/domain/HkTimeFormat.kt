package com.kmai.hkcardash.domain

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

object HkTimeFormat {
    val HK_ZONE: ZoneId = ZoneId.of("Asia/Hong_Kong")

    private val clockHmsFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("HH:mm:ss").withZone(HK_ZONE)

    private val clockHmFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("HH:mm").withZone(HK_ZONE)

    fun formatClockHms(epochMillis: Long): String =
        clockHmsFormatter.format(Instant.ofEpochMilli(epochMillis))

    fun formatClockHm(epochMillis: Long): String =
        clockHmFormatter.format(Instant.ofEpochMilli(epochMillis))

    fun formatAgeTc(ageMillis: Long): String {
        val safeSeconds = (ageMillis.coerceAtLeast(0L)) / 1000L
        return when {
            safeSeconds < 15L -> "啱啱更新"
            safeSeconds < 60L -> "${safeSeconds} 秒前"
            safeSeconds < 3600L -> "${safeSeconds / 60L} 分鐘前"
            else -> "${safeSeconds / 3600L} 小時前"
        }
    }
}
