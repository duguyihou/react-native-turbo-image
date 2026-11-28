package com.turboimage.loader

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.drawable.Drawable
import android.os.Debug
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.PixelCopy
import android.view.ViewGroup
import android.widget.ImageView
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.linecorp.apng.ApngDrawable
import com.turboimage.core.ResolvedRequest
import java.lang.ref.WeakReference
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Views showing the same APNG share its decoded frames: each later view
 * costs one frame bitmap, not a decode, and still plays on its own.
 * Uses `/anim-large.png`: 1000×1000, ten frames of one flat red each.
 */
@RunWith(AndroidJUnit4::class)
internal class ApngTest : AdapterTest() {
  @Test
  fun moreViewsOfAnApngCostAFrameEachNotADecode() {
    val request = resolve(fixture("anim-large.png"))
    val start = nativeHeap()
    val first = load(request)
    val oneDecode = nativeHeap() - start
    val more = List(4) { load(request) }
    val growth = nativeHeap() - start - oneDecode
    Log.i(TAG, "one decode: +${mb(oneDecode)}; 4 more views: +${mb(growth)}")

    assertTrue("a decode holds every frame (+${mb(oneDecode)})", oneDecode > FRAMES * FRAME_BYTES)
    // A copy adds one frame bitmap; twice that is slack, a decode is ten.
    assertTrue("4 more views: +${mb(growth)}", growth < more.size * 2 * FRAME_BYTES)
    val drawables = onMain { (more + first).map { it.view.drawable } }
    assertTrue((more + first).all { it.succeeded && it.animated })
    assertTrue(drawables.all { it is ApngDrawable })
    assertEquals("a drawable per view", drawables.size, drawables.map(System::identityHashCode).toSet().size)
  }

  @Test
  fun viewsSharingAnApngShowTheirOwnFrames() {
    val request = resolve(fixture("anim-large.png"))
    val left = load(request).view
    val right = load(request).view
    onMain {
      right.translationX = VIEW_WIDTH.toFloat()
      // Below the action bar, which edge-to-edge (API 35+) draws over the
      // top of the content.
      left.translationY = 600f
      right.translationY = 600f
    }
    val (leftApng, rightApng) = onMain { left.drawable as ApngDrawable to right.drawable as ApngDrawable }

    // Frames last 100 ms. Seek the right one first: the left's seek must
    // not move it.
    onMain {
      leftApng.stop()
      rightApng.stop()
      rightApng.seekTo(550)
      leftApng.seekTo(150)
      left.invalidate()
      right.invalidate()
    }
    settle(300)

    assertEquals(5, onMain { rightApng.currentFrameIndex })
    // On screen, since a frame is drawn through a bitmap the hardware
    // renderer reads later: shared, both would show the last one drawn.
    val screen = capture(left)
    assertEquals("frame 1", 40, red(screen, left))
    assertEquals("frame 5", 120, red(screen, right))
  }

  @Test
  fun anApngStillLoadsAfterTheViewThatDecodedItIsGone() {
    val request = resolve(fixture("anim-large.png"))
    val decoded = loadAndRemove(request)
    // A copy of the first; now the only one left.
    val second = load(request)
    val start = nativeHeap()
    assertNull("the first view's drawable was collected", decoded.get())

    val third = load(request)
    val growth = nativeHeap() - start
    Log.i(TAG, "a copy of a copy: +${mb(growth)}")

    assertTrue(second.succeeded && third.succeeded && third.animated)
    assertTrue("a copy, not a decode: +${mb(growth)}", growth < 2 * FRAME_BYTES)
  }

  /** Loads [request] into a view, then drops the view; returns its drawable. */
  private fun loadAndRemove(request: ResolvedRequest): WeakReference<Drawable> {
    val view = load(request).view
    return onMain {
      val drawable = WeakReference(view.drawable)
      (view.parent as ViewGroup).removeView(view)
      view.setImageDrawable(null)
      drawable
    }
  }

  /** Native heap in use, after collecting garbage and running finalizers (`Apng` frees there). */
  private fun nativeHeap(): Long {
    repeat(3) {
      Runtime.getRuntime().gc()
      System.runFinalization()
    }
    return Debug.getNativeHeapAllocatedSize()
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
    onMain { view.getLocationInWindow(location) }
    return (screen.getPixel(location[0] + VIEW_WIDTH / 2, location[1] + VIEW_HEIGHT / 2) shr 16) and 0xff
  }

  private fun mb(bytes: Long) = "%.1f MB".format(bytes / 1e6)

  private companion object {
    const val TAG = "ApngTest"
    const val FRAMES = 10
    /** One decoded 1000×1000 ARGB frame. */
    const val FRAME_BYTES = 1000L * 1000 * 4
  }
}
