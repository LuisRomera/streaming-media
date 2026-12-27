package media.streaming.app.ui

import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat

private val dark = darkColorScheme(
    primary = Color(0xFF86B0FF), onPrimary = Color(0xFF071A3D), primaryContainer = Color(0xFF20344F), onPrimaryContainer = Color(0xFFD9E5FF),
    secondary = Color(0xFFB9C4D9), onSecondary = Color(0xFF1B2433), secondaryContainer = Color(0xFF263448), onSecondaryContainer = Color(0xFFDCE6F8),
    background = Color(0xFF0B0C0F), onBackground = Color(0xFFF4F5F7), surface = Color(0xFF0B0C0F), onSurface = Color(0xFFF4F5F7),
    surfaceVariant = Color(0xFF1D2027), onSurfaceVariant = Color(0xFFB9BDC7),
    surfaceContainerLowest = Color(0xFF07080A), surfaceContainerLow = Color(0xFF121419), surfaceContainer = Color(0xFF16181E),
    surfaceContainerHigh = Color(0xFF1D2027), surfaceContainerHighest = Color(0xFF262A32), outline = Color(0xFF6F7480), outlineVariant = Color(0xFF2C303A),
    error = Color(0xFFFF938A), onError = Color(0xFF3D0905),
)
private val light = lightColorScheme(
    primary = Color(0xFF2B5DB8), onPrimary = Color.White, primaryContainer = Color(0xFFD9E5FF), onPrimaryContainer = Color(0xFF071A3D),
    secondary = Color(0xFF4F5D75), secondaryContainer = Color(0xFFDCE6F8), onSecondaryContainer = Color(0xFF1B2433),
    background = Color(0xFFF8F9FB), surface = Color(0xFFF8F9FB), surfaceContainer = Color(0xFFEEF0F4), surfaceContainerHigh = Color(0xFFE7E9EF),
    surfaceContainerLow = Color(0xFFF3F4F8), surfaceVariant = Color(0xFFE4E7ED), onSurfaceVariant = Color(0xFF515662), outlineVariant = Color(0xFFD3D7DF),
)

/** For screens that are always dark: the clock and the battery in white. */
@Composable
fun DarkBars() {
    val window = LocalActivity.current?.window ?: return
    DisposableEffect(window) {
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        val before = bars.isAppearanceLightStatusBars
        bars.isAppearanceLightStatusBars = false
        onDispose { bars.isAppearanceLightStatusBars = before }
    }
}

@Composable
fun Theme(isDark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    val base = Typography()
    MaterialTheme(
        colorScheme = if (isDark) dark else light,
        typography = base.copy(
            headlineMedium = base.headlineMedium.copy(fontWeight = FontWeight.Bold, letterSpacing = (-0.5).sp),
            headlineSmall = base.headlineSmall.copy(fontWeight = FontWeight.Bold, letterSpacing = (-0.3).sp),
            titleLarge = base.titleLarge.copy(fontWeight = FontWeight.Bold, letterSpacing = (-0.2).sp),
            titleMedium = base.titleMedium.copy(fontWeight = FontWeight.SemiBold),
        ),
        content = content,
    )
}
