package com.turboimage.loader

import coil3.ImageLoader
import coil3.asImage
import coil3.decode.DataSource
import coil3.decode.DecodeResult
import coil3.decode.Decoder
import coil3.fetch.SourceFetchResult
import coil3.request.Options
import com.linecorp.apng.ApngDrawable
import java.lang.ref.WeakReference
import kotlinx.coroutines.runInterruptible
import okio.BufferedSource
import okio.ByteString.Companion.encodeUtf8
import okio.ByteString.Companion.toByteString

/**
 * APNG via LINE's `com.linecorp:apng`; Android's ImageDecoder shows only the
 * first frame. Static PNGs fall through to Coil's decoder.
 */
internal class ApngDecoder private constructor(
  private val result: SourceFetchResult,
  private val options: Options,
  private val live: LiveDecodes,
) : Decoder {

  override suspend fun decode(): DecodeResult = runInterruptible {
    val key = options.diskCacheKey
    // Coil never memory-caches a drawable, so without this every view
    // decodes all frames again (164 MB at 1000×1000, 10 frames). A copy
    // shares the native frames and adds one frame bitmap, with its own
    // playback. Reused only for bytes read from the cache entry under `key`
    // (or a local file): a network fetch, e.g. after `dispose`, may carry
    // new bytes, so it decodes and replaces the entry.
    val shown =
      if (key != null && result.dataSource == DataSource.DISK && options.memoryCachePolicy.readEnabled) live[key]
      else null
    val drawable =
      shown?.constantState?.newDrawable() as ApngDrawable?
        ?: result.source.source().inputStream().use { ApngDrawable.decode(it) }
    // The newest one handed out, so the entry outlives the first view.
    if (key != null && options.memoryCachePolicy.writeEnabled) live[key] = drawable
    // Coil's ImageViewTarget starts Animatable drawables when shown.
    DecodeResult(image = drawable.asImage(), isSampled = false)
  }

  /**
   * APNGs some view may still show, by disk-cache key. Weak, so the views
   * alone keep them alive and there is no budget to tune; each `Apng`
   * frees its native frames in `finalize`. Coil decodes on several threads.
   */
  private class LiveDecodes {
    private val drawables = HashMap<String, WeakReference<ApngDrawable>>()

    operator fun get(key: String): ApngDrawable? = synchronized(this) { drawables[key]?.get() }

    operator fun set(key: String, drawable: ApngDrawable) = synchronized(this) {
      // Pruned here so keys of drawables already collected don't pile up.
      drawables.values.removeAll { it.get() == null }
      drawables[key] = WeakReference(drawable)
    }
  }

  /** One per `ImageLoader`, so it owns that loader's [LiveDecodes]. */
  class Factory : Decoder.Factory {
    private val live = LiveDecodes()

    override fun create(result: SourceFetchResult, options: Options, imageLoader: ImageLoader): Decoder? =
      if (isApng(result.source.source())) ApngDecoder(result, options, live) else null
  }

  companion object {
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
        @Suppress("UNREACHABLE_CODE") false
      } catch (_: java.io.IOException) {
        false // truncated or not a PNG
      }
    }
  }
}
