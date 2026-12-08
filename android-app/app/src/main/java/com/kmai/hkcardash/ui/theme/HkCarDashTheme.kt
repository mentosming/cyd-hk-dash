package com.kmai.hkcardash.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/**
 * Approved HK CarDash Android visual palette aligned to the off-white,
 * traffic blue, dark ink, and vermilion bus card concept.
 */
object HkPalette {
    val OffWhiteCanvas = Color(0xFFF6F2E9)
    val CardCream = Color(0xFFFAF6EE)
    val WarmStone = Color(0xFFE7DFCF)
    val DarkInk = Color(0xFF182026)
    val MutedInk = Color(0xFF56616B)

    val Vermilion = Color(0xFFC82E26)
    val VermilionDeep = Color(0xFFA22019)
    val VermilionSoft = Color(0xFFFBE9E7)

    val TrafficBlue = Color(0xFF1E5EA8)
    val TrafficBlueDeep = Color(0xFF154680)
    val TrafficBlueTint = Color(0xFFE6EFFA)

    val LiveJade = Color(0xFF167C58)
    val LiveJadeTint = Color(0xFFE4F4EE)
    val StaleAmber = Color(0xFFB56600)
    val StaleAmberTint = Color(0xFFFFF2DB)
    val ExpiredSlate = Color(0xFF5C6670)
    val ExpiredSlateTint = Color(0xFFECEFF2)
    val DemoInk = Color(0xFF22303C)
    val DemoGold = Color(0xFFFFD873)

    val BusWindowTint = Color(0xFF7FA4BE)
    val BusSkyTint = Color(0xFFDDE8EE)
    val BusBuildingTint = Color(0xFFC8D5DC)
}

private val HkColorScheme = lightColorScheme(
    primary = HkPalette.TrafficBlue,
    onPrimary = Color.White,
    primaryContainer = HkPalette.TrafficBlueTint,
    onPrimaryContainer = HkPalette.TrafficBlueDeep,
    secondary = HkPalette.Vermilion,
    onSecondary = Color.White,
    secondaryContainer = HkPalette.VermilionSoft,
    onSecondaryContainer = HkPalette.VermilionDeep,
    background = HkPalette.OffWhiteCanvas,
    onBackground = HkPalette.DarkInk,
    surface = HkPalette.CardCream,
    onSurface = HkPalette.DarkInk,
    surfaceVariant = HkPalette.WarmStone,
    onSurfaceVariant = HkPalette.MutedInk,
    outline = HkPalette.DarkInk,
    outlineVariant = HkPalette.WarmStone,
)

private val HkTypography = Typography(
    headlineMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.ExtraBold,
        fontSize = 24.sp,
        lineHeight = 30.sp,
        color = HkPalette.DarkInk,
    ),
    titleMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Bold,
        fontSize = 17.sp,
        lineHeight = 22.sp,
        color = HkPalette.DarkInk,
    ),
    bodyMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp,
        color = HkPalette.DarkInk,
    ),
    labelMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        color = HkPalette.MutedInk,
    ),
)

@Composable
fun HkCarDashTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = HkColorScheme,
        typography = HkTypography,
        content = content,
    )
}
