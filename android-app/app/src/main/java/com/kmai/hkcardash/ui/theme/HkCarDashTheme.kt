package com.kmai.hkcardash.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.kmai.hkcardash.R

/**
 * Approved 香港有格 Android visual palette: off-white canvas, pale salmon bus-board
 * card, dark ink borders/text, vermilion route badges, and traffic blue accents.
 */
object HkPalette {
    val OffWhiteCanvas = Color(0xFFF6F2E9)
    val CardCream = Color(0xFFFAF6EE)
    val WarmStone = Color(0xFFE7DFCF)
    val DarkInk = Color(0xFF182026)
    val MutedInk = Color(0xFF56616B)

    // Pale salmon / pink bus-board treatment
    val PaleSalmonCard = Color(0xFFFBE4DE)
    val PaleSalmonBand = Color(0xFFF4CEC5)
    val PaleSalmonChip = Color(0xFFFFF2EE)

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

val YaugakDisplayFontFamily: FontFamily = FontFamily(
    Font(R.font.yaugak_display_extrabold, FontWeight.Bold),
    Font(R.font.yaugak_display_extrabold, FontWeight.ExtraBold),
    Font(R.font.yaugak_display_heavy, FontWeight.Black),
)

val YaugakTextFontFamily: FontFamily = FontFamily(
    Font(R.font.yaugak_text_regular, FontWeight.Normal),
    Font(R.font.yaugak_text_medium, FontWeight.Medium),
    Font(R.font.yaugak_text_medium, FontWeight.SemiBold),
    Font(R.font.yaugak_display_extrabold, FontWeight.Bold),
    Font(R.font.yaugak_display_extrabold, FontWeight.ExtraBold),
    Font(R.font.yaugak_display_heavy, FontWeight.Black),
)

private val HkColorScheme = lightColorScheme(
    primary = HkPalette.TrafficBlue,
    onPrimary = Color.White,
    primaryContainer = HkPalette.TrafficBlueTint,
    onPrimaryContainer = HkPalette.TrafficBlueDeep,
    secondary = HkPalette.Vermilion,
    onSecondary = Color.White,
    secondaryContainer = HkPalette.PaleSalmonCard,
    onSecondaryContainer = HkPalette.DarkInk,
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
    displaySmall = TextStyle(
        fontFamily = YaugakDisplayFontFamily,
        fontWeight = FontWeight.Black,
        fontSize = 36.sp,
        lineHeight = 40.sp,
        color = HkPalette.DarkInk,
    ),
    headlineMedium = TextStyle(
        fontFamily = YaugakDisplayFontFamily,
        fontWeight = FontWeight.ExtraBold,
        fontSize = 24.sp,
        lineHeight = 30.sp,
        color = HkPalette.DarkInk,
    ),
    titleLarge = TextStyle(
        fontFamily = YaugakDisplayFontFamily,
        fontWeight = FontWeight.ExtraBold,
        fontSize = 20.sp,
        lineHeight = 26.sp,
        color = HkPalette.DarkInk,
    ),
    titleMedium = TextStyle(
        fontFamily = YaugakTextFontFamily,
        fontWeight = FontWeight.Bold,
        fontSize = 17.sp,
        lineHeight = 22.sp,
        color = HkPalette.DarkInk,
    ),
    bodyLarge = TextStyle(
        fontFamily = YaugakTextFontFamily,
        fontWeight = FontWeight.Normal,
        fontSize = 15.sp,
        lineHeight = 22.sp,
        color = HkPalette.DarkInk,
    ),
    bodyMedium = TextStyle(
        fontFamily = YaugakTextFontFamily,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp,
        color = HkPalette.DarkInk,
    ),
    labelLarge = TextStyle(
        fontFamily = YaugakTextFontFamily,
        fontWeight = FontWeight.Medium,
        fontSize = 13.sp,
        lineHeight = 18.sp,
        color = HkPalette.DarkInk,
    ),
    labelMedium = TextStyle(
        fontFamily = YaugakTextFontFamily,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        color = HkPalette.MutedInk,
    ),
    labelSmall = TextStyle(
        fontFamily = YaugakTextFontFamily,
        fontWeight = FontWeight.Normal,
        fontSize = 11.sp,
        lineHeight = 15.sp,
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
