package com.turboimage.loader

import android.app.Activity
import android.graphics.Bitmap
import android.os.Debug
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.PixelCopy
import android.view.View
import android.widget.ImageView
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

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
    onMain { view.translationY = BELOW_ACTION_BAR }

    assertTrue(outcome.succeeded && outcome.animated)
    // Frames last 100 ms, so captures 130 ms apart land on different ones.
    val reds = List(6) { red(capture(view), view).also { settle(130) } }.toSet()
    assertTrue("frames shown: $reds", reds.size >= 3)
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
      shown.translationY = BELOW_ACTION_BAR
      // ImageView tells its drawable it is no longer visible, which stops
      // it: as for a view scrolled away or under `display: none`.
      hidden.visibility = View.INVISIBLE
    }
    settle(200)

    val reds = List(6) { red(capture(shown), shown).also { settle(130) } }.toSet()
    assertTrue("frames shown: $reds", reds.size >= 3)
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
    PixelCopy.request(window, bitmap, { result = it; done.countDown() }, Handler(Looper.getMainLooper()))
    assertTrue("PixelCopy timed out", done.await(TIMEOUT_SECONDS, TimeUnit.SECONDS))
    assertEquals("PixelCopy", PixelCopy.SUCCESS, result)
    return bitmap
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
    /** Edge-to-edge (API 35+) draws the action bar over the top of the content. */
    const val BELOW_ACTION_BAR = 600f
  }
}
