package com.turboimage.loader

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Rect
import android.graphics.drawable.Animatable
import android.graphics.drawable.Drawable
import android.graphics.drawable.DrawableWrapper
import android.view.View
import android.widget.ImageView
import coil3.Extras
import coil3.Image
import coil3.ImageLoader
import coil3.decode.Decoder
import coil3.fetch.SourceFetchResult
import coil3.getExtra
import coil3.network.NetworkHeaders
import coil3.request.CachePolicy
import coil3.request.ImageRequest
import coil3.request.Options
import coil3.request.transformations
import coil3.size.Dimension
import coil3.size.Precision
import coil3.size.Scale
import coil3.size.Size
import coil3.size.SizeResolver
import coil3.target.ImageViewTarget
import coil3.transform.Transformation
import coil3.transition.CrossfadeDrawable
import com.turboimage.core.ResolvedRequest
import com.turboimage.core.TurboImageCore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume

// Translates a resolved request into a Coil request, plus the Coil extension
// points it uses (target, transformation, size resolver, vector decoder).

/**
 * Mechanical translation; the core already decided policy, keys and size.
 * [view] is null for a prefetch.
 */
internal fun ResolvedRequest.toCoilRequest(context: Context, view: View?): ImageRequest.Builder = ImageRequest.Builder(context)
  .data(url)
  .memoryCacheKey(cacheKey)
  .apply {
    // An explicit memory key has no size, so tag original-size entries
    // with Coil's size extra to keep them apart from view-sized ones.
    // A processed SVG also keys by its vector size, or views of different
    // sizes would share one drawing. Trade-off: an unprocessed one does not.
    if (decode == ResolvedRequest.DecodeSize.Original) {
      val vectorKey = if (processorKey.isEmpty() || vectorDecode == decode) "" else vectorKey(vectorDecode, view)
      if (vectorKey != null) {
        memoryCacheKeyExtra(COIL_SIZE_EXTRA, Size.ORIGINAL.toString())
        if (vectorKey.isNotEmpty()) memoryCacheKeyExtra(VECTOR_SIZE_EXTRA, vectorKey)
      }
    } else if (vectorDecode == ResolvedRequest.DecodeSize.Original) {
      // `scale-down`: an SVG drawn at its own size must not share the entry
      // of one drawn for a `contain` view of the same size. Vector-ness is
      // unknown before decode, so a bitmap gets its own entry too.
      memoryCacheKeyExtra(VECTOR_SIZE_EXTRA, VECTOR_OWN_SIZE)
    }
  }
  .diskCacheKey(diskKey())
  .memoryCachePolicy(tierPolicy(memoryRead, memoryWrite))
  .diskCachePolicy(tierPolicy(diskRead, diskWrite))
  .networkCachePolicy(if (allowNetwork) CachePolicy.ENABLED else CachePolicy.DISABLED)
  .apply {
    // Read by PolicyCacheStrategy to apply HTTP freshness.
    if (httpCache) extras[PolicyCacheStrategy.HTTP_CACHE] = true
    // Options carry no memory key; animated images keep their bytes under it.
    extras[ENCODED_CACHE_KEY] = cacheKey
    applyDecodeSize(decode, view)
    // Only the decoder knows it's an SVG, so the vector size travels as an
    // extra for VectorSizeDecoderFactory.
    if (vectorDecode != decode) {
      vectorTarget(vectorDecode, view)?.let { extras[VectorTarget.KEY] = it }
    }
    if (processorKey.isNotEmpty()) {
      transformations(CoreProcessingTransformation(processorKey))
      // The processor takes one bitmap, the first frame (as on iOS).
      extras[ApngDecoder.STILL] = true
    }
  }

/**
 * Coil's internal memory-key extra for an entry's size (3.6.3).
 * `CacheTest.anOriginalSizeSvgIsServedFromMemory` catches a rename.
 */
internal const val COIL_SIZE_EXTRA = "coil#size"

/** The size a processed vector is drawn at, when that is not the decode's. */
private const val VECTOR_SIZE_EXTRA = "turboimage#vector"

/** [VECTOR_SIZE_EXTRA] for a vector drawn at its own size for a view-sized decode. */
private const val VECTOR_OWN_SIZE = "own"

/** [vector] as a key part, in pixels; null if the view has no size yet. */
private fun vectorKey(vector: ResolvedRequest.DecodeSize, view: View?): String? = when (vector) {
  ResolvedRequest.DecodeSize.Original -> ""

  is ResolvedRequest.DecodeSize.Width -> "w=${vector.pixels}"

  // The area inside the padding, which `LaidOutSizeResolver` draws for:
  // two views of one size, one with a border, need different drawings.
  is ResolvedRequest.DecodeSize.View ->
    view?.let {
      val width = it.width - it.paddingLeft - it.paddingRight
      val height = it.height - it.paddingTop - it.paddingBottom
      if (width > 0 && height > 0) "${width}x$height" + if (vector.fill) ",fill" else "" else null
    }
}

/** The core's decode target as Coil sizing (sampled while decoding). */
private fun ImageRequest.Builder.applyDecodeSize(decode: ResolvedRequest.DecodeSize, view: View?) {
  when (decode) {
    ResolvedRequest.DecodeSize.Original -> size(Size.ORIGINAL)

    is ResolvedRequest.DecodeSize.View -> {
      // No view (prefetch): no bound. The core never asks for this anyway.
      if (view != null) size(LaidOutSizeResolver(view)) else size(Size.ORIGINAL)
      scale(if (decode.fill) Scale.FILL else Scale.FIT)
    }

    is ResolvedRequest.DecodeSize.Width -> {
      size(Dimension(decode.pixels), Dimension.Undefined)
      scale(Scale.FIT)
    }
  }
  // Targets are upper bounds; EXACT would upscale smaller images.
  precision(Precision.INEXACT)
}

/** Where to draw a vector; null to follow the request's own size. */
private fun vectorTarget(decode: ResolvedRequest.DecodeSize, view: View?): VectorTarget? = when (decode) {
  // Its own size (`scale-down`), when the bitmap decode is for the view.
  ResolvedRequest.DecodeSize.Original -> VectorTarget(SizeResolver(Size.ORIGINAL), Scale.FIT)

  // A prefetch has no view.
  is ResolvedRequest.DecodeSize.View ->
    view?.let { VectorTarget(LaidOutSizeResolver(it), if (decode.fill) Scale.FILL else Scale.FIT) }

  is ResolvedRequest.DecodeSize.Width ->
    VectorTarget(SizeResolver(Size(Dimension(decode.pixels), Dimension.Undefined)), Scale.FIT)
}

/** HTTP-cache entries share the DiskCache under their own URL-keyed prefix. */
private fun ResolvedRequest.diskKey() = if (httpCache) httpDiskKey(url) else cacheKey

internal fun httpDiskKey(url: String) = "turboimage-http:$url"

/** The request's headers, in order; `add` keeps repeated names. */
internal fun ResolvedRequest.networkHeaders(): NetworkHeaders.Builder = NetworkHeaders.Builder().apply { headers.forEach { (name, value) -> add(name, value) } }

private fun tierPolicy(read: Boolean, write: Boolean): CachePolicy = when {
  read && write -> CachePolicy.ENABLED
  read -> CachePolicy.READ_ONLY
  write -> CachePolicy.WRITE_ONLY
  else -> CachePolicy.DISABLED
}

/**
 * Sets only the loaded image; Coil's default would wipe our placeholder on
 * start and error (RFC rule 3). Subclassed to keep Coil's detach/attach
 * cancel/restart.
 */
internal class KeepCurrentImageTarget(view: ImageView) : ImageViewTarget(view) {
  override fun onStart(placeholder: Image?) = Unit

  override fun onError(error: Image?) = Unit

  // Every image Coil shows, faded or not, is set through here.
  override var drawable: Drawable?
    get() = super.drawable
    set(value) {
      super.drawable = if (value is CrossfadeDrawable) SizedAsItsEnd(value, view) else value
    }
}

/**
 * The animation [drawable] plays, or null for a still. Through a cross-fade,
 * the image it fades to: stopping the cross-fade itself would end the fade
 * and leave the image half shown.
 */
internal fun playingAnimation(drawable: Drawable?): Animatable? = when (drawable) {
  is SizedAsItsEnd -> drawable.end as? Animatable
  is Animatable -> drawable
  else -> null
}

/**
 * A cross-fade that reports the size of the image it fades to.
 *
 * `CrossfadeDrawable` fixes its intrinsic size when it is built, at the
 * larger of the two images in each dimension, and stays the view's drawable
 * after the fade. The view places a drawable by its intrinsic size, so a
 * landscape image fading in over a portrait one was drawn in a square box
 * (too small under `contain`, zoomed under `cover`), stayed so, and the next
 * fade inherited the box. Sized as its end, the new image is placed exactly;
 * the old one is fitted or cropped into that box (Coil's `scale`) for the
 * length of the fade only.
 *
 * [view] is read for its scale type only: see [onBoundsChange].
 */
private class SizedAsItsEnd(private val crossfade: CrossfadeDrawable, private val view: ImageView) :
  DrawableWrapper(crossfade),
  Animatable {
  /** The image faded to. */
  val end: Drawable? get() = crossfade.end

  override fun getIntrinsicWidth() = crossfade.end?.intrinsicWidth ?: -1

  override fun getIntrinsicHeight() = crossfade.end?.intrinsicHeight ?: -1

  /**
   * Under `stretch` (`FIT_XY`) both images fill the view (#414).
   * `CrossfadeDrawable` keeps each image's aspect ratio inside its bounds,
   * also after the fade, which under `FIT_XY` are the whole view: the new
   * image stayed cropped as under `cover` until a memory hit set it without
   * a fade, and the one faded from jumped from stretched to cropped. Under
   * every other mode Coil's placement stands; the scale type is read here,
   * not at construction, because changing it re-sets the bounds.
   */
  override fun onBoundsChange(bounds: Rect) {
    super.onBoundsChange(bounds)
    if (view.scaleType == ImageView.ScaleType.FIT_XY) {
      crossfade.start?.bounds = bounds
      crossfade.end?.bounds = bounds
    }
  }

  // Coil starts the fade (and an animated end) through `Animatable`.
  override fun start() = crossfade.start()

  override fun stop() = crossfade.stop()

  override fun isRunning() = crossfade.isRunning
}

/**
 * The core's processing as a Coil transformation. Variants get their own
 * memory entries; the disk keeps one original. A throw is a `decode` error.
 */
private class CoreProcessingTransformation(private val processorKey: String) : Transformation() {
  override val cacheKey: String = processorKey

  override suspend fun transform(input: Bitmap, size: Size): Bitmap = TurboImageCore.process(input, processorKey)
    ?: throw IllegalStateException("TurboImage processing failed ($processorKey)")
}

/**
 * The view's laid-out size in pixels. Not Coil's `ViewSizeResolver`: Fabric
 * leaves `WRAP_CONTENT` params, which Coil treats as unbounded.
 *
 * Waits for the first layout, or one main-loop turn: a view re-attached by
 * `removeClippedSubviews` may never get another layout pass. `View.post` runs
 * after attach, so a new view's first layout still lands first. An empty
 * view gets the original, as on iOS.
 */
private class LaidOutSizeResolver(private val view: View) : SizeResolver {
  /**
   * The size [size] last answered; null before it has, or when it gave the
   * original. Main thread. The view may have resized by the time the load
   * ends, so this, not its size then, is what the decode was bounded by.
   */
  var resolved: Size? = null
    private set

  // On the main thread: the vector decoder asks from Coil's decode thread,
  // and the view's size and layout listeners are main-thread state.
  // `immediate` keeps a call already on main (the load's start) synchronous.
  override suspend fun size(): Size = withContext(Dispatchers.Main.immediate) {
    sizeOnMain().also { resolved = it.takeIf { size -> size != Size.ORIGINAL } }
  }

  private suspend fun sizeOnMain(): Size {
    if (view.isLaidOut) return currentSize()
    return suspendCancellableCoroutine { continuation ->
      lateinit var stopWaiting: () -> Unit
      val proceed = Runnable {
        stopWaiting()
        if (continuation.isActive) continuation.resume(currentSize())
      }
      val listener =
        object : View.OnLayoutChangeListener {
          override fun onLayoutChange(
            v: View,
            left: Int,
            top: Int,
            right: Int,
            bottom: Int,
            oldLeft: Int,
            oldTop: Int,
            oldRight: Int,
            oldBottom: Int,
          ) = proceed.run()
        }
      stopWaiting = {
        view.removeOnLayoutChangeListener(listener)
        view.removeCallbacks(proceed)
      }
      view.addOnLayoutChangeListener(listener)
      view.post(proceed)
      continuation.invokeOnCancellation { stopWaiting() }
    }
  }

  // Inside the padding, which is the view's border and padding (React
  // Native's `BackgroundStyleApplicator`): the image draws only there.
  private fun currentSize(): Size {
    val width = view.width - view.paddingLeft - view.paddingRight
    val height = view.height - view.paddingTop - view.paddingBottom
    return if (width > 0 && height > 0) Size(width, height) else Size.ORIGINAL
  }
}

/**
 * The view size, in pixels, that [this] finished request's decode was
 * bounded by; null if it was not bounded by the view's size. Main thread.
 */
internal fun ImageRequest.laidOutDecodeSize(): android.util.Size? = (sizeResolver as? LaidOutSizeResolver)?.resolved?.let { size ->
  val width = size.width as? Dimension.Pixels ?: return null
  val height = size.height as? Dimension.Pixels ?: return null
  android.util.Size(width.px, height.px)
}

/** Where to draw a vector image, when that is not the request's own size. */
internal class VectorTarget(val size: SizeResolver, val scale: Scale) {
  companion object {
    /** Absent when the request's size is the vector's too. */
    val KEY = Extras.Key<VectorTarget?>(default = null)
  }
}

/**
 * Draws a vector at its [VectorTarget]. With `allowDownscaling={false}`
 * Coil asks for `Size.ORIGINAL`, which for an SVG is often smaller than the
 * view; only the decoder knows the bytes are an SVG, so the size swaps here.
 */
internal class VectorSizeDecoderFactory(private val delegate: Decoder.Factory) : Decoder.Factory {
  override fun create(result: SourceFetchResult, options: Options, imageLoader: ImageLoader): Decoder? {
    val plain = delegate.create(result, options, imageLoader) ?: return null
    val target = options.getExtra(VectorTarget.KEY) ?: return plain
    return Decoder {
      // Resolved here: only `decode` can wait for layout.
      val atTarget = options.copy(size = target.size.size(), scale = target.scale)
      (delegate.create(result, atTarget, imageLoader) ?: plain).decode()
    }
  }
}
