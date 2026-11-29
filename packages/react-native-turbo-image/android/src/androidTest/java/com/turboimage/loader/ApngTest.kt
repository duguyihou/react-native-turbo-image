package com.turboimage.loader

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Debug
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.PixelCopy
import android.view.View
import android.widget.ImageView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import coil3.ImageLoader
import coil3.decode.DataSource
import coil3.decode.Decoder
import coil3.decode.ImageSource
import coil3.fetch.SourceFetchResult
import coil3.request.Options
import com.turboimage.core.Processing
import kotlinx.coroutines.runBlocking
import okio.Buffer
import okio.FileSystem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.net.URL
import java.util.concurrent.CancellationException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.LockSupport

/**
 * APNGs play, each view on its own, and a view costs memory for its own
 * size, not the image's. Uses `/anim-large.png`: 1000×1000, ten frames of
 * 100 ms, each one flat red (20, 40, … 200).
 */
@RunWith(AndroidJUnit4::class)
internal class ApngTest : AdapterTest() {
  @Test
  fun anApngPlaysOnScreen() {
    val outcome = load(resolve(fixture("anim-large.png")))
    val view = outcome.view
    onMain { centreInWindow(view) }

    assertTrue(outcome.succeeded && outcome.animated)
    // Frames last 100 ms, so captures 130 ms apart land on different ones.
    val reds = List(6) { red(capture(view), view).also { settle(130) } }.toSet()
    assertTrue("frames shown: $reds", reds.size >= 3)
  }

  /**
   * The core processes one bitmap, so a processed APNG is a still of its
   * first frame, as on iOS. Coil drew the not-yet-started animated drawable
   * for the processor, which had rendered no frame: a blank image.
   */
  @Test
  fun aProcessedApngIsAStillOfItsFirstFrame() {
    val outcome = load(resolve(fixture("anim-large.png"), processing = Processing(blur = 2.0)))

    assertTrue(outcome.succeeded)
    assertFalse("a still", outcome.animated)
    val centre = onMain {
      val drawable = outcome.view.drawable
      val bitmap = Bitmap.createBitmap(drawable.intrinsicWidth, drawable.intrinsicHeight, Bitmap.Config.ARGB_8888)
      drawable.setBounds(0, 0, bitmap.width, bitmap.height)
      drawable.draw(Canvas(bitmap))
      bitmap.getPixel(bitmap.width / 2, bitmap.height / 2)
    }
    assertEquals("opaque", 0xff, centre ushr 24)
    assertEquals("frame 0's red", 20f, ((centre shr 16) and 0xff).toFloat(), 2f)
  }

  @Test
  fun aViewCostsMemoryForItsSizeNotTheImages() {
    val request = resolve(fixture("anim-large.png"))
    val views = List(VIEWS) { addView(SMALL_VIEW, SMALL_VIEW) }
    onMain { views.forEachIndexed { index, view -> view.translationX = index * 150f } }
    val start = heap()
    val outcomes = views.map { loadInto(it, request) }
    // Long enough for every frame to have been decoded, so each view holds
    // all the buffers it will ever use.
    settle(1500)
    val (native, java) = heap().let { it.first - start.first to it.second - start.second }
    Log.i(TAG, "$VIEWS views of ${SMALL_VIEW}x$SMALL_VIEW: native +${mb(native)}, Java +${mb(java)}")

    assertTrue(outcomes.all { it.succeeded && it.animated })
    // One frame of the image is 4 MB. A view holds about three frame
    // buffers, sampled by a power of two, so each is at most twice the
    // view's side: 160 KB here. Java also holds the file (44 KB).
    assertTrue("native per view: +${mb(native / VIEWS)}", native / VIEWS < 4 * VIEW_FRAME_BYTES)
    assertTrue("Java per view: +${mb(java / VIEWS)}", java / VIEWS < 4 * VIEW_FRAME_BYTES)
  }

  @Test
  fun eachViewGetsItsOwnDrawableForItsOwnSize() {
    val request = resolve(fixture("anim-large.png"))
    val small = load(request, SMALL_VIEW, SMALL_VIEW)
    // 300×200 under `contain`: the square image fits at 200×200.
    val large = load(request)

    assertTrue(small.succeeded && large.succeeded)
    assertEquals(SMALL_VIEW to SMALL_VIEW, small.width to small.height)
    assertEquals(VIEW_HEIGHT to VIEW_HEIGHT, large.width to large.height)
    onMain {
      assertNotSame(small.view.drawable, large.view.drawable)
      assertEquals(SMALL_VIEW, small.view.drawable.intrinsicWidth)
      assertEquals(VIEW_HEIGHT, large.view.drawable.intrinsicWidth)
    }
  }

  @Test
  fun hidingOneViewLeavesAnotherPlaying() {
    val request = resolve(fixture("anim-large.png"))
    val hidden = load(request).view
    val shown = load(request).view
    onMain {
      centreInWindow(shown)
      // ImageView tells its drawable it is no longer visible, which stops
      // it: as for a view scrolled away or under `display: none`.
      hidden.visibility = View.INVISIBLE
    }
    settle(200)

    val reds = List(6) { red(capture(shown), shown).also { settle(130) } }.toSet()
    assertTrue("frames shown: $reds", reds.size >= 3)
  }

  /**
   * The library reads the header on its worker and parks the decoding
   * thread once, so any permit already on that thread wakes it early. A
   * cancelled decode can leave one on a pooled IO thread: the worker unparks
   * the thread after it has moved on. The next APNG decoded there used to
   * fail as `decode`.
   */
  @Test
  fun anApngDecodesOnAThreadThatHoldsAStrayPermit() {
    val decoder = apngDecoder()

    // As a cancelled decode's late unpark would.
    LockSupport.unpark(Thread.currentThread())
    val image = checkNotNull(runBlocking { decoder.decode() }).image

    assertEquals(1000 to 1000, image.width to image.height)
  }

  /** Cancellation interrupts the decoding thread; the decode ends there. */
  @Test
  fun anInterruptedApngDecodeIsCancelled() {
    val decoder = apngDecoder()

    Thread.currentThread().interrupt()
    val outcome = try {
      runCatching { runBlocking { decoder.decode() } }
    } finally {
      Thread.interrupted()
    }

    assertTrue("cancelled: $outcome", outcome.exceptionOrNull() is CancellationException)
  }

  /** Coil's APNG decoder for `/anim-large.png`, as Coil would create it. */
  private fun apngDecoder(): Decoder {
    val context = InstrumentationRegistry.getInstrumentation().targetContext
    val bytes = URL(fixture("anim-large.png")).readBytes()
    val fetched = SourceFetchResult(
      ImageSource(Buffer().write(bytes), FileSystem.SYSTEM),
      "image/png",
      DataSource.NETWORK,
    )
    return checkNotNull(ApngDecoder.Factory().create(fetched, Options(context), ImageLoader(context)))
  }

  /** Native and Java heap in use, after collecting garbage (bitmaps free their pixels then). */
  private fun heap(): Pair<Long, Long> {
    repeat(3) {
      Runtime.getRuntime().gc()
      System.runFinalization()
    }
    val runtime = Runtime.getRuntime()
    return Debug.getNativeHeapAllocatedSize() to runtime.totalMemory() - runtime.freeMemory()
  }

  private fun capture(view: ImageView): Bitmap {
    val window = onMain { (view.context as Activity).window }
    val size = onMain { window.decorView.width to window.decorView.height }
    val bitmap = Bitmap.createBitmap(size.first, size.second, Bitmap.Config.ARGB_8888)
    val done = CountDownLatch(1)
    var result = -1
    PixelCopy.request(window, bitmap, {
      result = it
      done.countDown()
    }, Handler(Looper.getMainLooper()))
    assertTrue("PixelCopy timed out", done.await(TIMEOUT_SECONDS, TimeUnit.SECONDS))
    assertEquals("PixelCopy", PixelCopy.SUCCESS, result)
    return bitmap
  }

  /**
   * Moves [view] to the middle of the window, clear of the action bar,
   * which edge-to-edge (API 35+) draws over the top of the content where
   * PixelCopy would read it. A fixed shift ran off the bottom of a short
   * screen, such as CI's default emulator device. Main thread.
   */
  private fun centreInWindow(view: View) {
    val location = IntArray(2)
    view.getLocationInWindow(location)
    view.translationY += (view.rootView.height - view.height) / 2f - location[1]
  }

  /** The red channel at [view]'s centre, where the fitted image draws. */
  private fun red(screen: Bitmap, view: ImageView): Int {
    val location = IntArray(2)
    val size = onMain {
      view.getLocationInWindow(location)
      view.width to view.height
    }
    return (screen.getPixel(location[0] + size.first / 2, location[1] + size.second / 2) shr 16) and 0xff
  }

  private fun mb(bytes: Long) = "%.2f MB".format(bytes / 1e6)

  private companion object {
    const val TAG = "ApngTest"
    const val VIEWS = 5
    const val SMALL_VIEW = 100

    /** A decoded ARGB frame at twice [SMALL_VIEW]'s side. */
    const val VIEW_FRAME_BYTES = 2L * SMALL_VIEW * 2 * SMALL_VIEW * 4
  }
}
