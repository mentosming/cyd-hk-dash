package com.kmai.hkcardash.ui.components

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import com.kmai.hkcardash.R

/**
 * Decorative Hong Kong double-decker bus artwork (`R.drawable.arrival_bus`).
 */
@Composable
fun DoubleDeckerBusArt(
    modifier: Modifier = Modifier,
) {
    Image(
        painter = painterResource(id = R.drawable.arrival_bus),
        contentDescription = null,
        contentScale = ContentScale.Fit,
        modifier = modifier.size(width = 148.dp, height = 104.dp),
    )
}
