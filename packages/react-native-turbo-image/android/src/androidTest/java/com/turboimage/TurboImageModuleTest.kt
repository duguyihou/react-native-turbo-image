package com.turboimage

import android.graphics.Bitmap
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.facebook.react.bridge.BridgeReactContext
import com.facebook.react.bridge.JavaOnlyArray
import com.facebook.react.bridge.JavaOnlyMap
import com.facebook.react.bridge.PromiseImpl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * `TurboImageModule`'s promises settle once per call, given sources from
 * untyped JS or other calls in flight. The module reads sources on the main
 * thread, where an exception is a crash and leaves the promise unsettled, so
 * malformed input has to become a value the core rejects.
 */
@RunWith(AndroidJUnit4::class)
class TurboImageModuleTest {
  private val context = InstrumentationRegistry.getInstrumentation().targetContext
  private val module = TurboImageModule(BridgeReactContext(context))

  /** A promise that records its first value; null until then. */
  private class Recorded {
    val settled = CountDownLatch(1)
    var result: Any? = null
    val promise =
      PromiseImpl(
        { args ->
          result = args[0]
          settled.countDown()
        },
        { settled.countDown() },
      )

    fun await(): Any? {
      assertTrue("the promise never settled", settled.await(10, TimeUnit.SECONDS))
      return result
    }
  }

  @Test
  fun prefetchingAnEmptyListResolvesTrue() {
    // 1.x #396: an empty list never settled on Android.
    val recorded = Recorded()
    module.prefetch(JavaOnlyArray(), "default", recorded.promise)
    assertEquals(true, recorded.await())
  }

  @Test
  fun overlappingPrefetchesSettleIndependently() {
    // 1.x #425: a second call while one was in flight left the first
    // unsettled. Local files, so no fixture server: one that loads, one
    // that does not exist.
    val image = File(context.cacheDir, "prefetch-${UUID.randomUUID()}.png")
    image.outputStream().use { Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, it) }
    val missing = File(context.cacheDir, "missing-${UUID.randomUUID()}.png")
    val failing = Recorded()
    val loading = Recorded()

    // Both calls start before either finishes: the module posts each to the
    // main thread, and the loads complete on it later.
    module.prefetch(
      JavaOnlyArray.of(JavaOnlyMap.of("uri", "file://${image.path}"), JavaOnlyMap.of("uri", "file://${missing.path}")),
      "default",
      failing.promise,
    )
    module.prefetch(JavaOnlyArray.of(JavaOnlyMap.of("uri", "file://${image.path}")), "default", loading.promise)

    assertEquals(false, failing.await())
    assertEquals("the first call's failure is not the second's", true, loading.await())
    image.delete()
  }

  @Test
  fun prefetchingASourceWhoseUriIsNotAStringResolvesFalse() {
    val settled = CountDownLatch(1)
    var result: Any? = null
    val promise =
      PromiseImpl(
        { args ->
          result = args[0]
          settled.countDown()
        },
        { settled.countDown() },
      )

    // `uri: 5`, as `prefetch([{ uri: photo.id }])` would send.
    module.prefetch(JavaOnlyArray.of(JavaOnlyMap.of("uri", 5.0)), "default", promise)

    assertTrue("the promise never settled", settled.await(5, TimeUnit.SECONDS))
    assertEquals(false, result)
  }

  @Test
  fun aSourceWhoseCacheKeyIsNotAStringStillResolves() {
    val settled = CountDownLatch(1)
    val promise = PromiseImpl({ settled.countDown() }, { settled.countDown() })

    // JS sends the key as text; this is a caller that bypassed it.
    module.getCachePath(JavaOnlyMap.of("uri", "https://images.example.com/a.jpg", "cacheKey", 7.0), promise)

    assertTrue("the promise never settled", settled.await(5, TimeUnit.SECONDS))
  }
}
