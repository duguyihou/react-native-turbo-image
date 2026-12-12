package com.turboimage.loader

import android.graphics.BitmapFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import coil3.decode.DataSource
import coil3.memory.MemoryCache
import coil3.request.SuccessResult
import com.turboimage.core.CachePolicy
import com.turboimage.core.ImageRequest
import com.turboimage.core.LoadErrorCode
import com.turboimage.core.Processing
import com.turboimage.core.ResizeMode
import com.turboimage.core.ResolvedRequest
import com.turboimage.core.TurboImageCore
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The adapter's cache tiers: which policy reads and writes which tier, what
 * eviction reaches, and that only `urlCache` obeys `Cache-Control`. Network
 * hits are counted by the fixture server.
 */
@RunWith(AndroidJUnit4::class)
internal class CacheTest : AdapterTest() {
  // MARK: The policies (the core's cache matrix)

  @Test
  fun defaultKeepsTheImageInMemoryAndOnDisk() {
    val uri = photo()
    load(resolve(uri))

    assertTrue(load(resolve(uri)).succeeded)
    assertEquals("a memory hit", 1, requestsReceived(uri))

    clearMemoryCache()
    assertTrue(load(resolve(uri)).succeeded)
    assertEquals("a disk hit", 1, requestsReceived(uri))
  }

  @Test
  fun memoryOnlyNeverReachesTheDisk() {
    val uri = photo()
    load(resolve(uri, CachePolicy.MEMORY_ONLY))
    load(resolve(uri, CachePolicy.MEMORY_ONLY))
    assertEquals("a memory hit", 1, requestsReceived(uri))

    clearMemoryCache()
    assertFalse("nothing was written to disk", isCached(uri))
  }

  @Test
  fun noCacheFetchesEveryTimeAndStoresNothing() {
    val uri = photo()
    load(resolve(uri, CachePolicy.NO_CACHE))
    load(resolve(uri, CachePolicy.NO_CACHE))

    assertEquals(2, requestsReceived(uri))
    assertFalse(isCached(uri))
  }

  @Test
  fun cacheOnlyServesWhatAnotherPolicyStored() {
    val uri = photo()
    load(resolve(uri))
    clearMemoryCache()

    assertTrue(load(resolve(uri, CachePolicy.CACHE_ONLY)).succeeded)
    assertEquals(1, requestsReceived(uri))
  }

  /** The keyed disk tier ignores `Cache-Control`: only `urlCache` obeys it. */
  @Test
  fun defaultIgnoresNoStore() {
    val uri = photo("cache/nostore")
    load(resolve(uri))
    clearMemoryCache()

    assertTrue(isCached(uri))
    assertEquals(1, requestsReceived(uri))
  }

  // MARK: `urlCache`: an HTTP cache of its own

  @Test
  fun urlCacheServesAFreshResponseWithoutAsking() {
    val uri = photo("cache/fresh")
    load(resolve(uri, CachePolicy.URL_CACHE))
    clearMemoryCache()

    assertTrue(load(resolve(uri, CachePolicy.URL_CACHE)).succeeded)
    assertEquals("max-age=3600 is still fresh", 1, requestsReceived(uri))
  }

  @Test
  fun urlCacheNeverStoresNoStore() {
    val uri = photo("cache/nostore")
    load(resolve(uri, CachePolicy.URL_CACHE))
    clearMemoryCache()

    load(resolve(uri, CachePolicy.URL_CACHE))
    assertEquals(2, requestsReceived(uri))
    assertEquals("neither load was conditional", 0, conditionalRequestsReceived(uri))
  }

  @Test
  fun urlCacheRevalidatesAStaleResponse() {
    val uri = photo("cache/revalidate")
    load(resolve(uri, CachePolicy.URL_CACHE))
    clearMemoryCache()

    assertTrue(load(resolve(uri, CachePolicy.URL_CACHE)).succeeded)
    assertEquals(2, requestsReceived(uri))
    assertEquals("the second asked with If-None-Match, and got a 304", 1, conditionalRequestsReceived(uri))
  }

  /** The two disk stores never see each other's entries. */
  @Test
  fun urlCacheAndTheKeyedDiskCacheAreSeparate() {
    val uri = photo("cache/fresh")
    load(resolve(uri, CachePolicy.URL_CACHE))
    clearMemoryCache()

    assertFalse("cacheOnly reads the keyed store, which urlCache did not write", isCached(uri))
  }

  // MARK: Variants

  /** A processed image must never be handed to a view that asked for the plain one. */
  @Test
  fun eachProcessingIsItsOwnMemoryEntryOverOneOriginal() {
    val uri = photo()
    val blurred = load(resolve(uri, processing = Processing(blur = 4.0)))
    val plain = load(resolve(uri))

    assertTrue(blurred.succeeded && plain.succeeded)
    assertEquals("the plain image came from the disk original", 1, requestsReceived(uri))
    assertNotNull(memoryCached(resolve(uri)))
  }

  // MARK: Eviction (`TurboImage.dispose`, `clearMemoryCache`, `clearDiskCache`)

  @Test
  fun removingAnImageEvictsItFromBothTiers() {
    val uri = photo()
    val blurred = resolve(uri, processing = Processing(blur = 4.0))
    load(resolve(uri))
    load(blurred)

    remove(resolve(uri))

    assertNull(memoryCached(resolve(uri)))
    assertFalse(isCached(uri))
    load(blurred)
    assertEquals("the processed variant went too", 2, requestsReceived(uri))
  }

  @Test
  fun removingAnImageEvictsItsHttpCacheEntry() {
    val uri = photo("cache/fresh")
    load(resolve(uri, CachePolicy.URL_CACHE))

    remove(resolve(uri))
    load(resolve(uri, CachePolicy.URL_CACHE))

    assertEquals(2, requestsReceived(uri))
  }

  @Test
  fun removingAnImageLeavesOtherImagesAlone() {
    val kept = photo()
    val removed = photo()
    load(resolve(kept))
    load(resolve(removed))

    remove(resolve(removed))

    assertNotNull(memoryCached(resolve(kept)))
    assertTrue(isCached(kept))
  }

  @Test
  fun clearingTheDiskCacheLeavesMemory() {
    val uri = photo()
    load(resolve(uri))

    clearDiskCache()

    assertNotNull("memory is a separate call", memoryCached(resolve(uri)))
    clearMemoryCache()
    assertFalse(isCached(uri))
  }

  /**
   * `clearDiskCache` promises that an entry fully cached before the clear
   * is not served after it, from either disk tier. A load running during
   * the clear may cache its result afterwards. The promise allows that, so
   * no test checks it.
   */
  @Test
  fun aLoadRightAfterTheDiskCacheIsClearedGoesToTheNetwork() {
    val keyed = photo()
    val http = photo("cache/fresh")
    load(resolve(keyed))
    load(resolve(http, CachePolicy.URL_CACHE))

    clearDiskCache()
    // Memory is a separate call; without it the next loads are memory hits.
    clearMemoryCache()

    assertTrue(load(resolve(keyed)).succeeded)
    assertTrue(load(resolve(http, CachePolicy.URL_CACHE)).succeeded)
    assertEquals("the keyed tier missed", 2, requestsReceived(keyed))
    assertEquals("the HTTP cache missed", 2, requestsReceived(http))
  }

  // MARK: Animated images in memory

  /**
   * The memory tier holds animated images too, as on iOS, so `memoryOnly`
   * does not download one again for every view.
   */
  @Test
  fun memoryOnlyKeepsAnAnimatedImageInMemory() {
    for (format in listOf("gif", "png", "webp")) {
      val uri = animation(format)
      load(resolve(uri, CachePolicy.MEMORY_ONLY))

      val again = load(resolve(uri, CachePolicy.MEMORY_ONLY))
      assertTrue(format, again.succeeded && again.animated)
      assertEquals(format, CacheType.MEMORY, again.cacheType)
      assertEquals("$format: a memory hit", 1, requestsReceived(uri))
    }
  }

  @Test
  fun aMemoryOnlyPrefetchKeepsAnAnimatedImage() {
    val uri = animation("gif")
    assertTrue(prefetch(resolve(uri, CachePolicy.MEMORY_ONLY)))

    assertTrue(load(resolve(uri, CachePolicy.MEMORY_ONLY)).animated)
    assertEquals(1, requestsReceived(uri))
  }

  /**
   * With a disk tier the file is there to stream frames from, so memory
   * keeps no second copy of an animation.
   */
  @Test
  fun aDefaultAnimatedImageIsServedFromDisk() {
    val uri = animation("gif")
    load(resolve(uri))

    assertEquals(CacheType.DISK, load(resolve(uri)).cacheType)
    assertEquals(1, requestsReceived(uri))
  }

  /** A prefetch for the disk tier writes it, though memory has the bytes. */
  @Test
  fun aDiskPrefetchOfAnAnimationInMemoryStillWritesTheDisk() {
    val uri = animation("gif")
    load(resolve(uri, CachePolicy.MEMORY_ONLY))

    val toDisk = TurboImageCore.resolveForCache(uri, null, CachePolicy.DEFAULT, emptyList(), prefetch = true)
    assertTrue(prefetch(toDisk as ResolvedRequest))
    assertNotNull(cachedFilePath(resolve(uri)))
  }

  /** Two views of one animation each play their own copy. */
  @Test
  fun viewsOfAnAnimationInMemoryDoNotShareADrawable() {
    val request = resolve(animation("gif"), CachePolicy.MEMORY_ONLY)
    val first = load(request).view
    val second = load(request).view

    assertNotSame(onMain { first.drawable }, onMain { second.drawable })
  }

  @Test
  fun anAnimatedImageInMemoryIsEvictedWithTheRest() {
    val uri = animation("gif")
    val request = resolve(uri, CachePolicy.MEMORY_ONLY)
    load(request)

    remove(request)
    load(request)
    assertEquals("disposed", 2, requestsReceived(uri))

    clearMemoryCache()
    load(request)
    assertEquals("cleared", 3, requestsReceived(uri))
  }

  /** `placeholder={{ memoryCacheKey }}` shows decoded images only. */
  @Test
  fun anAnimatedImageInMemoryIsNotAPlaceholder() {
    val request = resolve(animation("gif"), CachePolicy.MEMORY_ONLY)
    load(request)

    assertNull(memoryCached(request))
  }

  // MARK: Original-size entries

  /** An SVG under `center` must hit memory, not be redrawn from disk each load. */
  @Test
  fun anOriginalSizeSvgIsServedFromMemory() {
    val context = InstrumentationRegistry.getInstrumentation().targetContext
    val request = resolve(fixture("logo.svg"), resizeMode = ResizeMode.CENTER)
    val sources =
      (1..2).map {
        val result = runBlocking { adapter.imageLoader.execute(request.toCoilRequest(context, view = null).build()) }
        (result as SuccessResult).dataSource
      }

    assertEquals(listOf(DataSource.NETWORK, DataSource.MEMORY_CACHE), sources)
  }

  /** A full-size entry is not reused for a view-sized load; it decodes from disk. */
  @Test
  fun aViewIsNotGivenAPrefetchedFullSizeBitmap() {
    val uri = photo()
    assertTrue(prefetch(resolve(uri, allowDownscaling = false)))

    val thumbnail = load(resolve(uri))

    assertEquals(VIEW_WIDTH to VIEW_HEIGHT, thumbnail.width to thumbnail.height)
    assertEquals("from the disk", 1, requestsReceived(uri))
  }

  // MARK: Prefetching

  /** A prefetch resolves the original, under the view's key. */
  @Test
  fun aPrefetchResolvesTheOriginalUnderTheViewsKey() {
    val uri = photo()
    val prefetched = TurboImageCore.resolveForCache(uri, null, CachePolicy.DEFAULT, emptyList()) as ResolvedRequest
    val view = resolve(uri, processing = Processing(resize = 120.0, blur = 4.0), resizeMode = ResizeMode.COVER)

    assertEquals(view.cacheKey, prefetched.cacheKey)
    assertEquals("", prefetched.processorKey)
    assertEquals(ResolvedRequest.DecodeSize.Original, prefetched.decode)
  }

  /** The core turns a prefetch's memory writes off, so it decodes nothing, but not under `memoryOnly`. */
  @Test
  fun aPrefetchWritesMemoryOnlyWithoutADiskTier() {
    val uri = photo()
    fun prefetch(policy: CachePolicy) = TurboImageCore.resolveForCache(uri, null, policy, emptyList(), prefetch = true) as ResolvedRequest

    assertFalse(prefetch(CachePolicy.DEFAULT).memoryWrite)
    assertTrue(prefetch(CachePolicy.DEFAULT).diskWrite)
    assertTrue(prefetch(CachePolicy.MEMORY_ONLY).memoryWrite)
  }

  // MARK: The `memoryCacheKey` placeholder

  @Test
  fun aCachedImageIsFoundByItsKey() {
    val uri = photo()
    load(resolve(uri))

    assertNotNull(memoryCached(resolve(uri)))
    assertNull(memoryCached(resolve(photo())))
  }

  /**
   * `memoryCachedDrawable`'s single lookup relies on this; if a Coil upgrade
   * breaks it, lookups silently fall back to scanning every key.
   */
  @Test
  fun anUnprocessedEntryIsKeyedByTheCacheKeyAlone() {
    val request = resolve(photo())
    load(request)

    val keys = onMain { adapter.imageLoader.memoryCache!!.keys }
    assertTrue(MemoryCache.Key(request.cacheKey) in keys)
  }

  /** A blurred or tinted variant must not stand in for the image. */
  @Test
  fun aProcessedVariantIsNotAPlaceholder() {
    val uri = photo()
    load(resolve(uri, processing = Processing(blur = 4.0)))

    assertNull(memoryCached(resolve(uri)))
  }

  @Test
  fun aFailedLoadCachesNothing() {
    val uri = "$BASE/no-such-route/${java.util.UUID.randomUUID()}.jpg"
    assertEquals(LoadErrorCode.HTTP, load(resolve(uri)).error)

    assertNull(memoryCached(resolve(uri)))
  }

  // MARK: Sizes (`TurboImage.configureCache`)

  @Test
  fun aConfiguredMemorySizeIsTheOneCoilIsBuiltWith() {
    // Memory only: a second disk cache would clash with the shared adapter's.
    val loader = buildImageLoader(context(), CacheSizes(maxMemoryCost = 4_000_000))
    assertEquals(4_000_000L, loader.memoryCache?.maxSize)
  }

  @Test
  fun sizesAreRefusedOnceTheAdapterExists() {
    onMain { TurboImageLoaders.get(context()) }
    assertFalse(onMain { TurboImageLoaders.configureCache(CacheSizes(maxDiskSize = 1)) })
  }

  // MARK: `onSuccess`'s `cacheType`

  @Test
  fun cacheTypeSaysWhichCacheServedTheImage() {
    val request = resolve(photo())

    assertEquals("downloaded", CacheType.NONE, load(request).cacheType)
    assertEquals("memory hit", CacheType.MEMORY, load(request).cacheType)
    clearMemoryCache()
    assertEquals("from the disk cache", CacheType.DISK, load(request).cacheType)
  }

  /** Only TurboImage's own disk cache is `disk`, as on iOS. */
  @Test
  fun aUrlCacheHitIsNotTheDiskCache() {
    val request = resolve(photo("cache/fresh"), CachePolicy.URL_CACHE)
    assertTrue(load(request).succeeded)
    clearMemoryCache()

    val again = load(request)

    assertTrue(again.succeeded)
    assertEquals("max-age=3600: not fetched again", 1, requestsReceived(request.url))
    assertEquals(CacheType.NONE, again.cacheType)
  }

  // MARK: `getCachePath`: the keyed disk tier's file

  /** The file is what was downloaded: it decodes to the 600×400 photo. */
  @Test
  fun aLoadedImagesCachePathIsTheDownloadedFile() {
    val request = resolve(photo())
    assertTrue(load(request).succeeded)

    val path = cachedFilePath(request)

    assertNotNull(path)
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, bounds)
    assertEquals(PHOTO_WIDTH to PHOTO_HEIGHT, bounds.outWidth to bounds.outHeight)
  }

  /** A prefetch caches to disk only, so it is the usual way to get a path. */
  @Test
  fun aPrefetchedImageHasACachePath() {
    val request = resolve(photo())
    assertTrue(prefetch(request))

    assertNotNull(cachedFilePath(request))
  }

  @Test
  fun onlyTheKeyedDiskTierHasACachePath() {
    assertNull("never loaded", cachedFilePath(resolve(photo())))

    val memoryOnly = resolve(photo(), CachePolicy.MEMORY_ONLY)
    assertTrue(load(memoryOnly).succeeded)
    assertNull("memoryOnly", cachedFilePath(memoryOnly))

    // Stored, but in the HTTP tier, under the URL.
    val urlCache = resolve(photo("cache/fresh"), CachePolicy.URL_CACHE)
    assertTrue(load(urlCache).succeeded)
    assertTrue("cached in the HTTP tier", isCached(urlCache.url))
    assertNull("urlCache", cachedFilePath(urlCache))
  }

  @Test
  fun aDisposedImageHasNoCachePath() {
    val request = resolve(photo())
    assertTrue(load(request).succeeded)

    remove(request)

    assertNull(cachedFilePath(request))
  }

  private fun context() = InstrumentationRegistry.getInstrumentation().targetContext
}
