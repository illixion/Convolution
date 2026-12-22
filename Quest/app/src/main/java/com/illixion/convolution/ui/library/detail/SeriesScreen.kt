package com.illixion.convolution.ui.library.detail

import androidx.compose.runtime.Composable
import com.illixion.convolution.ui.contracts.AppContext

/** A series: for now the title page, whose Play continues with the next episode. */
@Composable
fun SeriesRoute(app: AppContext, seriesId: String) = DetailRoute(app, seriesId)

/** A collection: for now its own title page. */
@Composable
fun CollectionRoute(app: AppContext, collectionId: String) = DetailRoute(app, collectionId)
