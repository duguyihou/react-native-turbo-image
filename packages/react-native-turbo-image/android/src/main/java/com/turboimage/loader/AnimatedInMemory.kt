package com.turboimage.loader

import android.graphics.Canvas
import coil3.Extras
import coil3.Image
import coil3.ImageLoader
import coil3.Uri
import coil3.decode.DataSource
import coil3.decode.Decoder
import coil3.decode.ImageSource
import coil3.fetch.Fetcher
import coil3.fetch.SourceFetchResult
import coil3.getExtra
import coil3.memory.MemoryCache
import coil3.request.Options
import okio.Buffer

// Animated images in the memory tier.
//
// Coil's memory cache keeps only `shareable` images. An animated drawable is
// not shareable, because it holds its own frame and playback state, so every
// view needs its own. Coil therefore kept nothing for one: under `memoryOnly`
// a view downloaded it again on every load, and a prefetch kept nothing.
//
// iOS keeps the encoded data in its memory cache and decodes per view. This
// does the same where it matters, for downloads with no disk tier
// ([KeepEncodedInMemory] says why only those). The bytes go into Coil's
// memory cache itself, under the image's cache key plus [ENCODED_EXTRA].
// They share its size limit, `clearMemoryCache`, `TurboImage.dispose`
// (which removes every entry with the key) and its trimming under memory
// pressure.
//
// A hit skips the network and the disk but still decodes, on Coil's decode
// thread. So unlike a still, it is not shown inside the load call.

/** Marks an entry as an animated image's encoded bytes, not a decoded image. */
internal const val ENCODED_EXTRA = "turboimage#encoded"

/** Carries the request's cache key to the fetcher and the decoders. */
internal val ENCODED_CACHE_KEY = Extras.Key<String?>(default = null)

private fun encodedKey(cacheKey: String) = MemoryCache.Key(cacheKey, mapOf(ENCODED_EXTRA to ""))

/** An animated image's file, kept in memory. Never drawn. */
private class EncodedImage(val bytes: ByteArray) : Image {
  override val size: Long get() = bytes.size.toLong()

  // Unknown without a decode, and never read: nothing draws this.
  override val width: Int get() = -1
  override val height: Int get() = -1

  // The bytes never change, and each view decodes its own drawable.
  override val shareable: Boolean get() = true

  override fun draw(canvas: Canvas) = Unit
}

/**
 * Serves an animated image's bytes from memory, ahead of the disk and the
 * network. It reports `MEMORY_CACHE`, so the load's `cacheType` is `memory`.
 */
internal class EncodedMemoryFetcher private constructor(private val bytes: ByteArray, private val options: Options) : Fetcher {
  override suspend fun fetch() = SourceFetchResult(
    ImageSource(Buffer().write(bytes), options.fileSystem),
    mimeType = null,
    DataSource.MEMORY_CACHE,
  )

  class Factory : Fetcher.Factory<Uri> {
    override fun create(data: Uri, options: Options, imageLoader: ImageLoader): Fetcher? {
      if (!options.memoryCachePolicy.readEnabled) return null
      // A prefetch that fills the disk tier must reach the disk, or there
      // would be nothing there once memory lets the bytes go.
      if (options.diskCachePolicy.writeEnabled && !options.memoryCachePolicy.writeEnabled) return null
      val cacheKey = options.getExtra(ENCODED_CACHE_KEY) ?: return null
      val image = imageLoader.memoryCache?.get(encodedKey(cacheKey))?.image as? EncodedImage ?: return null
      return EncodedMemoryFetcher(image.bytes, options)
    }
  }
}

/**
 * Wraps an animated decoder to keep the bytes of a download that nothing
 * else keeps: the request writes the memory tier but not the disk
 * (`memoryOnly`). With a disk tier, or for a local file, the decoder streams
 * frames from the file, and a copy in memory would only cost memory.
 */
internal class KeepEncodedInMemory(private val delegate: Decoder.Factory) : Decoder.Factory {
  override fun create(result: SourceFetchResult, options: Options, imageLoader: ImageLoader): Decoder? {
    val plain = delegate.create(result, options, imageLoader) ?: return null
    val cacheKey = options.getExtra(ENCODED_CACHE_KEY)
    val memoryCache = imageLoader.memoryCache
    if (cacheKey == null || memoryCache == null || result.dataSource != DataSource.NETWORK ||
      !options.memoryCachePolicy.writeEnabled || options.diskCachePolicy.writeEnabled
    ) {
      return plain
    }
    return Decoder {
      // A peek leaves the source whole for the decoder, and for the next
      // decoder Coil tries if this one gives up.
      val bytes = result.source.source().peek().readByteArray()
      val decoded = plain.decode()
      // After the decode, so a broken file fails again from the network
      // instead of from memory. Only what Coil cannot keep itself: a GIF
      // with one frame decodes to a bitmap, which Coil caches.
      if (decoded != null && !decoded.image.shareable) {
        memoryCache[encodedKey(cacheKey)] = MemoryCache.Value(EncodedImage(bytes))
      }
      decoded
    }
  }
}
