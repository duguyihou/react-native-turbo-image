package com.turboimage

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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * `TurboImageModule` given sources from untyped JS. The module reads them on
 * the main thread, where an exception is a crash and leaves the promise
 * unsettled, so malformed input has to become a value the core rejects.
 */
@RunWith(AndroidJUnit4::class)
class TurboImageModuleTest {
  private val module =
    TurboImageModule(BridgeReactContext(InstrumentationRegistry.getInstrumentation().targetContext))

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
