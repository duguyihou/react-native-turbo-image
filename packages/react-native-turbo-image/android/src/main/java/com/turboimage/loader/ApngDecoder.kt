package com.turboimage.loader

import android.graphics.Bitmap
import android.graphics.Rect
import coil3.Extras
import coil3.ImageLoader
import coil3.asImage
import coil3.decode.DecodeResult
import coil3.decode.DecodeUtils
import coil3.decode.Decoder
import coil3.fetch.SourceFetchResult
import coil3.getExtra
import coil3.request.Options
import coil3.size.Scale
import coil3.size.isOriginal
import coil3.size.pxOrElse
import com.github.penfeizhou.animation.apng.APNGDrawable
import com.github.penfeizhou.animation.apng.decode.APNGDecoder
import com.github.penfeizhou.animation.loader.ByteBufferLoader
import com.github.penfeizhou.animation.loader.Loader
import kotlinx.coroutines.runInterruptible
import okio.BufferedSource
import okio.ByteString.Companion.encodeUtf8
import okio.ByteString.Companion.toByteString
import java.nio.ByteBuffer
import kotlin.math.roundToInt

/**
 * APNG via APNG4Android; Android's ImageDecoder shows only the first frame.
 * Static PNGs fall through to Coil's decoder.
 *
 * Each load gets its own drawable, which decodes one frame at a time while
 * it plays, at a power-of-two sample of the image no smaller than the size
 * the view needs. So a view costs a few frame bitmaps at about its own size,
 * whatever the image's size and frame count, and nothing is shared between
 * views (Coil never memory-caches a drawable anyway).
 */
internal class ApngDecoder private constructor(
  private val result: SourceFetchResult,
  private val options: Options,
) : Decoder {

  override suspend fun decode(): DecodeResult = runInterruptible {
    // The bytes, not the file, even when Coil hands over a disk-cache file.
    // The library re-opens its source by path every time playback starts
    // (a view re-attached, or shown again), and the cache entry may be gone
    // by then: evicted, `dispose`d or cleared. A copy costs the file's
    // compressed size per view and can't go stale.
    val bytes = result.source.source().readByteArray()
    val decoder = SampledApngDecoder(BytesLoader(bytes))
    // Reads the header on the decoder's worker, so the main thread never
    // waits for it when the view first asks for the size.
    val image = decoder.awaitBounds()
    if (image.isEmpty) throw IllegalStateException("Not a decodable APNG")
    val (width, height) = fitted(image.width(), image.height())
    // Picks the frame sample now, so playback never starts at full size.
    // The view sets the drawable's bounds to this same size (or to its
    // own, under `stretch`), which keeps or re-picks the sample.
    decoder.setDesiredSize(width, height)
    // Coil's ImageViewTarget starts Animatable drawables when shown.
    DecodeResult(
      image = FittedApngDrawable(decoder, width, height).asImage(),
      isSampled = width < image.width(),
    )
  }

  /**
   * The image's size fitted into Coil's target, as its bitmap decoder does
   * (`options.size` under `options.scale`), keeping the aspect ratio and
   * never larger than the image: the frames are never sharper than that.
   */
  private fun fitted(width: Int, height: Int): Pair<Int, Int> {
    if (options.size.isOriginal) return width to height
    // A side the target leaves open (a width-only decode) must not decide
    // the scale; Coil's decoders treat it the same way.
    val open = if (options.scale == Scale.FIT) Int.MAX_VALUE else Int.MIN_VALUE
    val multiplier =
      DecodeUtils.computeSizeMultiplier(
        width,
        height,
        options.size.width.pxOrElse { open },
        options.size.height.pxOrElse { open },
        options.scale,
      )
        .coerceAtMost(1.0)
    return (width * multiplier).roundToInt().coerceAtLeast(1) to
      (height * multiplier).roundToInt().coerceAtLeast(1)
  }

  /**
   * Reports the fitted size as its own. The library reports the image's,
   * and ImageView sets a drawable's bounds to its intrinsic size, which the
   * library then takes as the size to decode for: every view would play
   * full-size frames (five 100×100 views of a 1000×1000 APNG: +60 MB
   * native, +40 MB Java). The view still places it by this size, so
   * `contentFit` sees the image's aspect ratio.
   */
  private class FittedApngDrawable(decoder: SampledApngDecoder, private val width: Int, private val height: Int) : APNGDrawable(decoder) {
    override fun getIntrinsicWidth() = width

    override fun getIntrinsicHeight() = height

    // Coil starts it just after ImageView's visibility change has. The
    // library restarts a running animation as stop, then start, each
    // posted to its worker; if the worker starts in between, the second
    // start sees it running and returns, and the stop wins: frame 0 only.
    // Like the platform's animated drawables, a start while running does
    // nothing.
    override fun start() {
      if (!isRunning) super.start()
    }
  }

  /**
   * Decodes each frame into a buffer of the sampled size. 3.0.5's
   * `renderFrame` asks the pool for the canvas at the sampled size, but for
   * the frame's decode buffer (BitmapFactory's `inBitmap`) at the frame's
   * full size. BitmapFactory then decodes the sampled frame into a corner of
   * it, and the pool keeps it for the drawable's life: one or two 4 MB
   * buffers per view of a 1000×1000 APNG, whatever the view's size.
   * TODO: drop once APNG4Android samples that request itself.
   */
  private class SampledApngDecoder(loader: Loader) : APNGDecoder(loader, null) {
    /**
     * The canvas, read on the worker; empty if the header could not be read.
     * 3.0.5's `getBounds()` parks this thread once, and any permit already on
     * it ends the wait before the worker has read anything. Our own decodes
     * can leave such permits: a cancelled one is interrupted out of the park,
     * and the worker unparks the thread later, by when it is back in the pool.
     * The worker sets `fullRect` (to the canvas or `RECT_EMPTY`) before it
     * unparks, so null means woken early. Each retry posts another read,
     * which finds the canvas set and only unparks.
     */
    fun awaitBounds(): Rect {
      while (true) {
        fullRect?.let { return it }
        // `park` returns at once on an interrupted thread: without this, a
        // cancelled decode would spin, posting a read each pass, until the
        // worker finished.
        if (Thread.interrupted()) throw InterruptedException()
        bounds
      }
    }

    override fun obtainBitmap(width: Int, height: Int): Bitmap? {
      val canvas = fullRect
      val sample = sampleSize
      // The canvas request is already sampled; any other is a frame's
      // size in image pixels. Rounded up, as BitmapFactory rounds down.
      val sampled = canvas == null || sample <= 1 ||
        (width == canvas.width() / sample && height == canvas.height() / sample)
      return if (sampled) {
        super.obtainBitmap(width, height)
      } else {
        super.obtainBitmap((width + sample - 1) / sample, (height + sample - 1) / sample)
      }
    }
  }

  /** A fresh buffer per read, so no two readers share a position. */
  private class BytesLoader(private val bytes: ByteArray) : ByteBufferLoader() {
    override fun getByteBuffer(): ByteBuffer = ByteBuffer.wrap(bytes)
  }

  class Factory : Decoder.Factory {
    override fun create(result: SourceFetchResult, options: Options, imageLoader: ImageLoader): Decoder? = if (!options.getExtra(STILL) && isApng(result.source.source())) ApngDecoder(result, options) else null
  }

  companion object {
    /**
     * Set for a processed request: Coil hands a transformation the drawable
     * drawn into a bitmap, and this drawable draws nothing until it has
     * started and rendered a frame. Coil's bitmap decoder decodes the first
     * frame instead.
     */
    val STILL = Extras.Key(default = false)

    private val PNG_SIGNATURE = byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10).toByteString()
    private val ACTL = "acTL".encodeUtf8()
    private val IDAT = "IDAT".encodeUtf8()

    /** True if `acTL` comes before the first `IDAT`. Peeks; consumes nothing. */
    fun isApng(source: BufferedSource): Boolean {
      val peek = source.peek()
      return try {
        if (!peek.rangeEquals(0, PNG_SIGNATURE)) return false
        peek.skip(PNG_SIGNATURE.size.toLong())
        while (true) {
          val length = peek.readInt().toLong() and 0xffffffffL
          val type = peek.readByteString(4)
          when (type) {
            ACTL -> return true
            IDAT -> return false
          }
          peek.skip(length + 4) // data + CRC
        }
        @Suppress("UNREACHABLE_CODE")
        false
      } catch (_: java.io.IOException) {
        false // truncated or not a PNG
      }
    }
  }
}
