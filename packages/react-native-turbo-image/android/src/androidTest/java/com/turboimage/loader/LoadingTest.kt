package com.turboimage.loader

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.drawable.Animatable
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.media.ExifInterface
import android.net.Uri
import android.view.ViewGroup
import android.widget.ImageView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.turboimage.core.CachePolicy
import com.turboimage.core.LoadErrorCode
import com.turboimage.core.Processing
import com.turboimage.core.ResizeMode
import com.turboimage.core.ResolvedRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

/**
 * A load through the adapter: the decode size, the failure codes, progress,
 * and silence after a cancel.
 */
@RunWith(AndroidJUnit4::class)
internal class LoadingTest : AdapterTest() {
  // MARK: Decode size

  /** A border or padding is the view's padding, and the image draws inside it. */
  @Test
  fun aPaddedViewIsDecodedForItsContentBox() {
    val view = addView()
    InstrumentationRegistry.getInstrumentation().runOnMainSync { view.setPadding(75, 50, 75, 50) }
    InstrumentationRegistry.getInstrumentation().waitForIdleSync()

    // 600×400 into the 150×100 inside the padding: a quarter, exactly.
    val outcome = loadInto(view, resolve(photo()))

    assertEquals(150 to 100, outcome.width to outcome.height)
    assertEquals("the bound is reported", 150 to 100, outcome.decodedFor)
  }

  /**
   * A view not laid out when its load starts is decoded for its first
   * layout. The view cannot tell that size at success, when it may have
   * resized again, so the adapter reports it.
   */
  @Test
  fun aViewLaidOutAfterItsLoadStartedReportsItsFirstLayoutAsTheBound() {
    val view = detachedView()
    val pending = start(view, resolve(photo()))
    attach(view, width = 300, height = 100)

    assertTrue(pending.await())
    assertEquals(300 to 100, pending.outcome().decodedFor)
  }

  @Test
  fun anImageLargerThanItsViewIsDecodedForTheView() {
    // 600×400 into 300×200: a half, exactly.
    val outcome = load(resolve(photo()))

    assertTrue(outcome.succeeded)
    assertEquals(VIEW_WIDTH to VIEW_HEIGHT, outcome.width to outcome.height)
    assertNotNull(outcome.view.drawable)
  }

  /** The view skips upgrades for animated images, so the adapter must say which they are. */
  @Test
  fun animatedImagesAreReportedAsAnimated() {
    for (path in listOf("anim.gif", "anim.png", "anim.webp")) {
      val outcome = load(resolve(fixture(path)))
      assertTrue(path, outcome.succeeded)
      assertTrue(path, outcome.animated)
    }
    assertFalse("a still", load(resolve(photo())).animated)
  }

  /**
   * A GIF prefetched around a view's load still plays in the view (#380:
   * on 1.x it showed a still when a list prefetched its own GIFs).
   */
  @Test
  fun aGifPrefetchedAroundAViewsLoadStillPlays() {
    fun assertPlays(order: String, outcome: Outcome) {
      assertTrue(order, outcome.succeeded && outcome.animated)
      val drawable = onMain { outcome.view.drawable }
      assertTrue("$order: $drawable", drawable is Animatable && onMain { drawable.isRunning })
    }

    // Prefetched to the end, then shown.
    val before = resolve(fixture("anim.gif"))
    assertTrue(prefetch(before))
    assertPlays("prefetch, then view", load(before))

    // Prefetch first, the view while it is in flight (one download, coalesced).
    val prefetchFirst = resolve(fixture("anim.gif"))
    val prefetched = CountDownLatch(1)
    onMain { adapter.prefetch(prefetchFirst) { prefetched.countDown() } }
    assertPlays("prefetch in flight, then view", loadInto(addView(), prefetchFirst))
    assertTrue(prefetched.await(TIMEOUT_SECONDS, TimeUnit.SECONDS))

    // The view first, the prefetch while it is in flight.
    val viewFirst = resolve(fixture("anim.gif"))
    val pending = start(addView(), viewFirst)
    assertTrue(prefetch(viewFirst))
    assertTrue(pending.await())
    assertPlays("view in flight, then prefetch", pending.outcome())

    // No disk tier: the prefetch keeps the bytes in memory, and the view
    // decodes its own drawable from them, which must play.
    val memoryOnly = resolve(fixture("anim.gif"), CachePolicy.MEMORY_ONLY, allowDownscaling = false)
    assertTrue(prefetch(memoryOnly))
    assertPlays("memoryOnly prefetch, then a full-size view", load(memoryOnly))
  }

  // MARK: `paused`

  @Test
  fun aPausedAnimationStopsAndResumes() {
    val view = load(resolve(fixture("anim.gif"))).view
    fun playing() = onMain { playingAnimation(view.drawable)?.isRunning }
    assertEquals("plays once shown", true, playing())

    onMain { adapter.setAnimationPaused(view, true) }
    assertEquals(false, playing())

    onMain { adapter.setAnimationPaused(view, false) }
    assertEquals(true, playing())
  }

  /** Through a cross-fade, only the animation stops: the fade still ends. */
  @Test
  fun pausingAFadingAnimationStopsTheAnimationNotTheFade() {
    val faded = ImageLoaderAdapter.DisplayOptions(fadeMillis = 300, allowHardware = false)
    val view = loadInto(addView(), resolve(fixture("anim.gif")), faded).view

    onMain { adapter.setAnimationPaused(view, true) }
    // A plain sleep: `settle` waits for an idle main thread, and a view
    // holding a cross-faded animation never lets it go idle.
    Thread.sleep(600) // past the fade

    assertEquals(false, onMain { playingAnimation(view.drawable)?.isRunning })
    assertFalse("the fade ended", onMain { (view.drawable as Animatable).isRunning })
    // Out of the window, so the teardown's wait for idle can finish.
    onMain { (view.parent as ViewGroup).removeView(view) }
  }

  @Test
  fun pausingAStillChangesNothing() {
    val view = load(resolve(photo())).view
    val shown = onMain { view.drawable }

    onMain { adapter.setAnimationPaused(view, true) }

    assertSame(shown, onMain { view.drawable })
    assertNull(onMain { playingAnimation(view.drawable) })
  }

  /** `loadPlaceholder` returns a view-sized image; the view decides whether to show it. */
  @Test
  fun aPlaceholderLoadReturnsTheImageWithoutPaintingTheView() {
    val view = addView()
    val done = CountDownLatch(1)
    var drawable: Drawable? = null
    onMain {
      adapter.loadPlaceholder(view, resolve(photo()), allowHardware = true) {
        drawable = it
        done.countDown()
      }
    }
    assertTrue(done.await(TIMEOUT_SECONDS, TimeUnit.SECONDS))

    onMain {
      assertNotNull(drawable)
      assertEquals(VIEW_WIDTH to VIEW_HEIGHT, drawable!!.intrinsicWidth to drawable!!.intrinsicHeight)
      assertNull("the view is the caller's", view.drawable)
    }
  }

  /**
   * `allowHardware={false}` is for views drawn to a software canvas, which
   * throws on a hardware bitmap; the placeholder is drawn there too. The
   * hardware half proves the check can fail on this device.
   */
  @Test
  fun aPlaceholderIsASoftwareBitmapWhenHardwareIsNotAllowed() {
    val view = addView()
    fun placeholderConfig(uri: String, allowHardware: Boolean): Bitmap.Config? {
      val done = CountDownLatch(1)
      var drawable: Drawable? = null
      onMain {
        adapter.loadPlaceholder(view, resolve(uri), allowHardware) {
          drawable = it
          done.countDown()
        }
      }
      assertTrue(done.await(TIMEOUT_SECONDS, TimeUnit.SECONDS))
      return (drawable as BitmapDrawable).bitmap.config
    }

    val hardwareUri = photo()
    assertEquals(Bitmap.Config.HARDWARE, placeholderConfig(hardwareUri, allowHardware = true))
    assertNotEquals(Bitmap.Config.HARDWARE, placeholderConfig(photo(), allowHardware = false))

    // The `memoryCacheKey` lookup reads the cache directly, so it applies the
    // same rule itself: the hardware entry above is a miss for such a view.
    val cached = resolve(hardwareUri)
    assertNotNull(memoryCached(cached, allowHardware = true))
    assertNull(memoryCached(cached, allowHardware = false))
  }

  @Test
  fun withDownscalingOffTheImageKeepsItsSize() {
    val outcome = load(resolve(photo(), allowDownscaling = false))

    assertEquals(PHOTO_WIDTH to PHOTO_HEIGHT, outcome.width to outcome.height)
    assertNull("not bounded by the view", outcome.decodedFor)
  }

  @Test
  fun decodingNeverUpscales() {
    val outcome = load(resolve(photo()), width = 4 * PHOTO_WIDTH, height = 4 * PHOTO_HEIGHT)

    assertEquals(PHOTO_WIDTH to PHOTO_HEIGHT, outcome.width to outcome.height)
  }

  /** Under `cover` the shorter side binds. */
  @Test
  fun aViewTheImageMustCoverGetsMorePixelsThanOneItFitsInside() {
    // A 300×100 view: fitting inside it takes 150×100, covering it 300×200.
    val contained = load(resolve(photo(), resizeMode = ResizeMode.CONTAIN), width = 300, height = 100)
    val covering = load(resolve(photo(), resizeMode = ResizeMode.COVER), width = 300, height = 100)

    assertEquals(150 to 100, contained.width to contained.height)
    assertEquals(300 to 200, covering.width to covering.height)
  }

  /**
   * `scale-down` draws an SVG smaller than its view at its own size, even
   * after a `contain` view of the same size drew it to fill: the two
   * drawings must not share a memory entry.
   */
  @Test
  fun underScaleDownAnSvgSmallerThanItsViewIsDrawnAtItsOwnSize() {
    val density = InstrumentationRegistry.getInstrumentation().targetContext.resources.displayMetrics.density
    // logo.svg is 120×80 dp; the view is wider than that on any screen.
    val uri = fixture("logo.svg")
    val width = (120 * density * 3).roundToInt()
    val height = (80 * density * 3).roundToInt()
    val contained = load(resolve(uri, resizeMode = ResizeMode.CONTAIN), width, height)

    val scaledDown = load(resolve(uri, resizeMode = ResizeMode.SCALE_DOWN), width, height)

    // One pixel of slack for rounding.
    assertEquals("contain fills the view", width.toFloat(), checkNotNull(contained.width).toFloat(), 1f)
    assertEquals(120 * density, checkNotNull(scaledDown.width).toFloat(), 1f)
    assertEquals(80 * density, checkNotNull(scaledDown.height).toFloat(), 1f)
  }

  /** `resize` bounds the width, whatever the view's size. */
  @Test
  fun aResizeWidthBoundsTheDecode() {
    val outcome = load(resolve(photo(), processing = Processing(resize = 150.0)))

    assertEquals(150 to 100, outcome.width to outcome.height)
  }

  // MARK: Cross-fade

  /**
   * A fade from an image of another shape still places the new image by its
   * own size. Coil's `CrossfadeDrawable` reports the larger of the two images
   * in each dimension, and the view places a drawable by that size.
   */
  @Test
  fun aFadeFromAnImageOfAnotherShapePlacesTheNewImageByItsOwnSize() {
    // Software bitmaps, so the view can be drawn into a bitmap below.
    val still = NO_FADE.copy(allowHardware = false)
    val faded = ImageLoaderAdapter.DisplayOptions(fadeMillis = 100, allowHardware = false)
    val view = addView() // 300×200, fit-centre (contain)
    // At full size (as `allowDownscaling={false}` or `resize` decode), 200×300.
    val portrait = resolve(solidPng(200, 300, Color.RED), allowDownscaling = false)
    assertTrue(loadInto(view, portrait, still).succeeded)

    assertTrue(loadInto(view, resolve(solidPng(300, 200, Color.BLUE)), faded).succeeded)
    settle(400) // past the fade

    // A 300×200 image fills a 300×200 view, edge to edge.
    val drawn = onMain {
      Bitmap.createBitmap(VIEW_WIDTH, VIEW_HEIGHT, Bitmap.Config.ARGB_8888).also { view.draw(Canvas(it)) }
    }
    assertEquals("left edge", Color.BLUE, drawn.getPixel(2, VIEW_HEIGHT / 2))
    assertEquals("right edge", Color.BLUE, drawn.getPixel(VIEW_WIDTH - 3, VIEW_HEIGHT / 2))
  }

  /**
   * `stretch` after a fade fills the view, as a memory hit (no fade) does
   * (#414). `CrossfadeDrawable` keeps its images' aspect ratio inside its
   * bounds, also once the fade is done, and under `FIT_XY` those bounds are
   * the whole view, so the image was cropped as under `cover`.
   */
  @Test
  fun aFadedImageUnderStretchFillsTheView() {
    val faded = ImageLoaderAdapter.DisplayOptions(fadeMillis = 100, allowHardware = false)
    val view = addView() // 300×200
    onMain { view.scaleType = ImageView.ScaleType.FIT_XY }
    // Square, with a blue band over its top fifth. Stretched to 300×200 the
    // band is rows 0-39; cropped as under `cover` (×1.5, 50 rows cut off the
    // top) it would be rows 0-9 only.
    val banded = resolve(bandedPng(200, 200, bandHeight = 40), resizeMode = ResizeMode.STRETCH)

    assertTrue(loadInto(view, banded, faded).succeeded)
    settle(400) // past the fade

    val drawn = onMain {
      Bitmap.createBitmap(VIEW_WIDTH, VIEW_HEIGHT, Bitmap.Config.ARGB_8888).also { view.draw(Canvas(it)) }
    }
    assertEquals("inside the stretched band", Color.BLUE, drawn.getPixel(VIEW_WIDTH / 2, 30))
    assertEquals("below the band", Color.RED, drawn.getPixel(VIEW_WIDTH / 2, 50))
  }

  /**
   * Under `stretch` the image faded from (a placeholder, the previous source)
   * stays stretched while it fades out, instead of jumping to a `cover` crop.
   */
  @Test
  fun underStretchTheImageFadedFromStaysStretched() {
    // Long enough that, just after success, the start is still near opaque.
    val slowFade = ImageLoaderAdapter.DisplayOptions(fadeMillis = 10_000, allowHardware = false)
    val view = addView() // 300×200
    val shown = onMain {
      val banded = BitmapFactory.decodeFile(Uri.parse(bandedPng(200, 200, 40)).path)
      BitmapDrawable(view.resources, banded)
    }
    onMain {
      view.scaleType = ImageView.ScaleType.FIT_XY
      view.setImageDrawable(shown)
    }
    val green = resolve(solidPng(200, 200, Color.GREEN), resizeMode = ResizeMode.STRETCH)

    assertTrue(loadInto(view, green, slowFade).succeeded)

    // Stretched, the start's blue band is rows 0-39; cropped as `cover`, 0-9.
    val pixel = onMain {
      Bitmap.createBitmap(VIEW_WIDTH, VIEW_HEIGHT, Bitmap.Config.ARGB_8888)
        .also { view.draw(Canvas(it)) }
        .getPixel(VIEW_WIDTH / 2, 30)
    }
    assertTrue(
      "row 30 should be mostly the start's blue band, was #${Integer.toHexString(pixel)}",
      Color.blue(pixel) > Color.red(pixel) && Color.blue(pixel) > Color.green(pixel),
    )
  }

  // MARK: Failures

  @Test
  fun anErrorStatusIsAnHttpError() {
    val outcome = load(resolve("$BASE/no-such-route/${UUID.randomUUID()}.jpg"))

    assertEquals(LoadErrorCode.HTTP, outcome.error)
    assertNull(outcome.view.drawable)
  }

  /** A gateway timeout may pass, as a dropped connection may. */
  @Test
  fun aGatewayTimeoutIsANetworkError() {
    val outcome = load(resolve("$BASE/status/504/${UUID.randomUUID()}.jpg"))

    assertEquals(LoadErrorCode.NETWORK, outcome.error)
  }

  /**
   * E.g. an HTML page with a 200. `ImageDecoder` throws an `IOException`
   * here, which must still map to `decode`, as on iOS.
   */
  @Test
  fun aBodyNoDecoderRecognisesIsADecodeError() {
    // 200 with the text "ok".
    val outcome = load(resolve(fixture("__ping")))

    assertEquals(outcome.message, LoadErrorCode.DECODE, outcome.error)
  }

  @Test
  fun aCacheMissUnderCacheOnlyIsNotCached() {
    val uri = photo()
    val outcome = load(resolve(uri, CachePolicy.CACHE_ONLY))

    assertEquals(LoadErrorCode.NOT_CACHED, outcome.error)
    assertEquals("cacheOnly must not reach the network", 0, requestsReceived(uri))
  }

  /** A failed load paints nothing; what stays on screen is the view's call. */
  @Test
  fun aFailedLoadLeavesTheViewsDrawableAlone() {
    val view = addView()
    val previous = ColorDrawable(0xff336699.toInt())
    onMain { view.setImageDrawable(previous) }

    val outcome = loadInto(view, resolve("$BASE/no-such-route/${UUID.randomUUID()}.jpg"))

    assertEquals(LoadErrorCode.HTTP, outcome.error)
    assertSame(previous, view.drawable)
  }

  // MARK: Progress

  @Test
  fun progressIsReportedBeforeCompletionAndNeverAfter() {
    // Sent in 4 KB pieces with pauses, so several reads see progress.
    val outcome = load(resolve(photo("slow/photo"), CachePolicy.NO_CACHE))

    assertTrue(outcome.succeeded)
    assertTrue("expected progress callbacks, got none", outcome.progress.isNotEmpty())
    val (received, expected) = outcome.progress.last()
    assertTrue("progress ${outcome.progress} should end within the body", received <= expected)
    assertEquals(outcome.progress.map { it.first }.sorted(), outcome.progress.map { it.first })
    settle(200)
    assertFalse(outcome.progressAfterCompletion)
  }

  // MARK: Cancel

  /** The adapter paints the view itself, so a late load would show a stale image. */
  @Test
  fun aCancelledLoadNeitherCompletesNorPaints() {
    val view = addView()
    val pending = start(view, resolve(photo("slow/photo"), CachePolicy.NO_CACHE))

    onMain { pending.handle.cancel() }

    // Well past the slow photo's normal load time.
    assertFalse("a cancelled load called back", pending.await(seconds = 2))
    assertNull(view.drawable)
    assertFalse(pending.outcome().completed)
  }

  /**
   * Coil cancels the coroutine but reads the response body in a blocking
   * call, so on its own a cancelled download runs to its last byte.
   */
  @Test
  fun aCancelledLoadClosesItsDownload() {
    val uri = photo("slow/large")
    val pending = start(addView(), resolve(uri))
    awaitFirstProgress(pending)

    onMain { pending.handle.cancel() }

    // The server learns of the close on a later write, about a second on
    // through `adb reverse`. A download left to finish never counts.
    awaitUntil(seconds = 5) { downloadsClosedEarly(uri) == 1 }
    assertEquals("the server saw the connection close", 1, downloadsClosedEarly(uri))
    assertFalse("half a download is not cached", isCached(uri))
  }

  /** The call is tied to the load whether or not anything hears its progress. */
  @Test
  fun aCancelledLoadWithNoProgressListenerClosesItsDownloadToo() {
    val uri = photo("slow/large")
    val pending = start(addView(), resolve(uri), NO_FADE.copy(reportProgress = false))
    // Under way: the server counts a request when it arrives.
    awaitUntil(seconds = 5) { requestsReceived(uri) == 1 }

    onMain { pending.handle.cancel() }

    awaitUntil(seconds = 5) { downloadsClosedEarly(uri) == 1 }
    assertEquals(1, downloadsClosedEarly(uri))
  }

  /**
   * Two views of one image share a download (Coil holds the second back
   * until the first is done). Closing the first's connection must not leave
   * the second without an image.
   */
  @Test
  fun cancellingOneOfTwoLoadsOfAnImageLeavesTheOtherToLoad() {
    val uri = photo("slow/large")
    val first = start(addView(), resolve(uri))
    awaitFirstProgress(first)
    val second = start(addView(), resolve(uri))

    onMain { first.handle.cancel() }

    assertTrue("the other view never got its image", second.await())
    assertTrue(second.outcome().succeeded)
    assertFalse(first.outcome().completed)
  }

  @Test
  fun cancellingTwiceOrAfterCompletionIsHarmless() {
    val view = addView()
    val pending = start(view, resolve(photo()))
    assertTrue(pending.await())
    val shown = view.drawable

    onMain {
      pending.handle.cancel()
      pending.handle.cancel()
    }

    assertSame("cancelling a finished load must not clear the view", shown, view.drawable)
  }

  // MARK: Detach and reattach

  /*
   * A list takes a cell's view out of the window and may put it back. Coil
   * cancels the view's request on the detach and enqueues it again on the
   * reattach. That cancel does not end the load. The load goes on with the
   * same progress listener, and only its handle cancels it. On the slow
   * fixture, Coil reports the cancel when the first body ends, because it
   * blocks in the read. It sends the second request after that.
   */

  /**
   * Before the fix, this was the one case where JS saw progress stall. The
   * download breaks while the view is detached, so the reattach downloads
   * again from the start.
   */
  @Test
  fun aDownloadThatBreaksWhileDetachedReportsTheRestartedDownload() {
    // The server cuts the first request off 40% into the body.
    val uri = photo("slow/drop-once")
    val view = addView()
    val pending = start(view, resolve(uri))
    awaitFirstProgress(pending)

    detach(view)
    // Wait past the cut, which comes about 0.8 s into the slow body.
    Thread.sleep(1500)
    attach(view, VIEW_WIDTH, VIEW_HEIGHT)

    assertTrue("the reattached load never completed", pending.await())
    val outcome = pending.outcome()
    assertTrue(outcome.succeeded)
    assertEquals(1, outcome.completions)
    assertEquals("the reattach downloaded again", 2, requestsReceived(uri))
    val js = jsProgress(outcome)
    val (_, total) = js.last()
    assertTrue(
      "JS saw no progress from the restarted download past the cut: $js",
      js.any { (completed, _) -> completed > total / 2 && completed < total },
    )
    assertEquals(js.map { it.first }.sorted(), js.map { it.first })
    assertEquals(listOf(total to total), js.filter { it.first == total })
  }

  /**
   * Under `noCache` the reattach downloads the whole body again after the
   * first one ends. Both downloads report progress, and JS must still see
   * one run to 100%.
   */
  @Test
  fun aReattachedLoadThatDownloadsAgainShowsOneRunOfProgress() {
    val uri = photo("slow/large")
    val view = addView()
    val pending = start(view, resolve(uri, CachePolicy.NO_CACHE))
    awaitFirstProgress(pending)

    detach(view)
    Thread.sleep(100)
    attach(view, VIEW_WIDTH, VIEW_HEIGHT)

    assertTrue("the reattached load never completed", pending.await())
    settle(200)
    val outcome = pending.outcome()
    assertTrue(outcome.succeeded)
    assertEquals(1, outcome.completions)
    assertFalse(outcome.progressAfterCompletion)
    assertEquals("both downloads ran", 2, requestsReceived(uri))
    // The adapter's own callbacks start again from zero for the second body.
    val received = outcome.progress.map { it.first }
    assertTrue("the restarted download reported nothing", received.zipWithNext().any { (a, b) -> b < a })
    // The throttle keeps JS's view monotonic, with one 100% event.
    val js = jsProgress(outcome)
    val (_, total) = js.last()
    assertEquals(js.map { it.first }.sorted(), js.map { it.first })
    assertEquals(listOf(total to total), js.filter { it.first == total })
  }

  /** After a reattach, cancelling the load still closes its download. */
  @Test
  fun cancellingAReattachedLoadClosesItsRestartedDownload() {
    val uri = photo("slow/large")
    val view = addView()
    val pending = start(view, resolve(uri, CachePolicy.NO_CACHE))
    awaitFirstProgress(pending)
    detach(view)
    Thread.sleep(100)
    attach(view, VIEW_WIDTH, VIEW_HEIGHT)
    awaitUntil(seconds = 10) { requestsReceived(uri) == 2 }
    assertEquals("the reattach never sent its request", 2, requestsReceived(uri))

    onMain { pending.handle.cancel() }

    awaitUntil(seconds = 5) { downloadsClosedEarly(uri) == 1 }
    assertEquals("the server saw the restarted download close", 1, downloadsClosedEarly(uri))
    assertFalse("a cancelled load called back", pending.await(seconds = 1))
  }

  /** The token stays registered after Coil's cancel and goes when the load ends. */
  @Test
  fun aDetachedLoadLeavesNothingRegisteredOnceItEnds() {
    val before = LoadCallInterceptor.registeredTokens()
    fun leftover() = LoadCallInterceptor.registeredTokens() - before

    // Reattached, then loaded.
    val shown = addView()
    val loaded = start(shown, resolve(photo("slow/large"), CachePolicy.NO_CACHE))
    awaitFirstProgress(loaded)
    detach(shown)
    Thread.sleep(100)
    attach(shown, VIEW_WIDTH, VIEW_HEIGHT)
    assertTrue(loaded.await())
    assertEquals(emptySet<Long>(), leftover())

    // Never reattached: the view is dropped, which cancels through the handle.
    val dropped = addView()
    val abandoned = start(dropped, resolve(photo("slow/large"), CachePolicy.NO_CACHE))
    awaitFirstProgress(abandoned)
    detach(dropped)
    // Wait past the end of the first body, when Coil's cancel arrives.
    settle(3000)
    assertEquals("Coil's cancel ended the load", 1, leftover().size)
    onMain { abandoned.handle.cancel() }
    assertEquals(emptySet<Long>(), leftover())
  }

  // MARK: Prefetch

  @Test
  fun prefetchReportsWhetherTheImageLoaded() {
    assertTrue(prefetch(resolve(photo(), allowDownscaling = false)))
    assertFalse(prefetch(resolve("$BASE/no-such-route/${UUID.randomUUID()}.jpg", allowDownscaling = false)))
  }

  @Test
  fun aPrefetchedImageNeedsNoNetwork() {
    val uri = photo()
    assertTrue(prefetch(resolve(uri, allowDownscaling = false)))

    assertTrue(isCached(uri))
    assertEquals(1, requestsReceived(uri))
  }

  /** With memory writes off, a prefetch stores only the bytes on disk. */
  @Test
  fun aDiskOnlyPrefetchStoresTheBytesAndNoBitmap() {
    val uri = photo()
    val request = resolve(uri, allowDownscaling = false).copy(memoryWrite = false)
    assertTrue(prefetch(request))

    assertNull("nothing in memory", memoryCached(request))
    assertTrue(isCached(uri))
    assertEquals(1, requestsReceived(uri))
  }

  @Test
  fun aDiskOnlyPrefetchStillReportsAFailure() {
    val request = resolve("$BASE/no-such-route/${UUID.randomUUID()}.jpg", allowDownscaling = false)
    assertFalse(prefetch(request.copy(memoryWrite = false)))
  }

  // MARK: Headers

  @Test
  fun requestHeadersAreSent() {
    // The route answers 406 unless `Accept` allows PNG.
    val refused = load(resolve(fixture("accept/png"), headers = listOf("Accept" to "image/jpeg")))
    val accepted = load(resolve(fixture("accept/png"), headers = listOf("Accept" to "image/png")))

    assertEquals(LoadErrorCode.HTTP, refused.error)
    assertTrue(accepted.succeeded)
  }

  // MARK: Image size (`TurboImage.getSize`)

  /** `imageSize`, as the cache module calls it: (width, height) or the error code. */
  private fun sizeOf(request: ResolvedRequest): Pair<Pair<Int, Int>?, LoadErrorCode?> {
    val done = CountDownLatch(1)
    var size: Pair<Int, Int>? = null
    var error: LoadErrorCode? = null
    onMain {
      adapter.imageSize(
        request,
        onSize = { width, height ->
          size = width to height
          done.countDown()
        },
        onError = { code, _ ->
          error = LoadErrorCode.entries.first { it.nativeValue == code }
          done.countDown()
        },
      )
    }
    assertTrue(done.await(TIMEOUT_SECONDS, TimeUnit.SECONDS))
    return size to error
  }

  /** The module's request: the original, no view to size it for. */
  private fun moduleRequest(uri: String) = resolve(uri, allowDownscaling = false)

  @Test
  fun theSizeIsTheImagesOwnInPixels() {
    assertEquals(PHOTO_WIDTH to PHOTO_HEIGHT, sizeOf(moduleRequest(photo())).first)
    assertEquals(3000 to 2000, sizeOf(moduleRequest(fixture("large/size.jpg"))).first)
  }

  @Test
  fun theSizeFollowsTheExifOrientation() {
    // 60x40 pixels, stored with orientation 6: shown 40x60.
    val file = File(InstrumentationRegistry.getInstrumentation().targetContext.cacheDir, "rotated-${UUID.randomUUID()}.jpg")
    file.outputStream().use {
      Bitmap.createBitmap(60, 40, Bitmap.Config.ARGB_8888)
        .compress(Bitmap.CompressFormat.JPEG, 90, it)
    }
    ExifInterface(file.absolutePath).apply {
      setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
      saveAttributes()
    }

    assertEquals(40 to 60, sizeOf(moduleRequest("file://${file.absolutePath}")).first)
  }

  @Test
  fun aBodyThatIsNotAnImageFailsAsADecodeError() {
    assertEquals(LoadErrorCode.DECODE, sizeOf(moduleRequest(fixture("not-an-image/size"))).second)
  }

  /** A [width]×[height] PNG of one [color], as a `file://` URI. */
  private fun solidPng(width: Int, height: Int, color: Int): String {
    val file =
      File(InstrumentationRegistry.getInstrumentation().targetContext.cacheDir, "solid-${UUID.randomUUID()}.png")
    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
    file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    return "file://${file.absolutePath}"
  }

  /** A red PNG whose top [bandHeight] rows are blue. */
  private fun bandedPng(width: Int, height: Int, bandHeight: Int): String {
    val file =
      File(InstrumentationRegistry.getInstrumentation().targetContext.cacheDir, "banded-${UUID.randomUUID()}.png")
    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).apply {
      eraseColor(Color.RED)
      Canvas(this).drawRect(0f, 0f, width.toFloat(), bandHeight.toFloat(), Paint().apply { color = Color.BLUE })
    }
    file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    return "file://${file.absolutePath}"
  }
}
