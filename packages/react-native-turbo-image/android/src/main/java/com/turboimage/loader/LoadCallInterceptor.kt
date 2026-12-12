package com.turboimage.loader

import okhttp3.Call
import okhttp3.Interceptor
import okhttp3.MediaType
import okhttp3.Response
import okhttp3.ResponseBody
import okio.Buffer
import okio.BufferedSource
import okio.ForwardingSource
import okio.buffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

/**
 * Ties an OkHttp call to the load that made it. Each request carries a
 * per-load token header, stripped here, for two things Coil does not do:
 *
 * - **Progress.** Coil has no progress API, so the body is counted here.
 * - **Cancel.** Coil cancels a load's coroutine, but once the response
 *   headers are in it reads the body in a blocking call nothing interrupts:
 *   a cancelled download ran to its last byte (measured: the fixture server
 *   saw no early close, and `onCancel` arrived when the body ended). The
 *   load cancels its call here instead, which closes the connection, as
 *   Nuke does on iOS.
 *
 * Known gap vs iOS: of deduplicated concurrent loads, only the leader gets
 * progress.
 */
internal class LoadCallInterceptor : Interceptor {
  override fun intercept(chain: Interceptor.Chain): Response {
    val original = chain.request()
    val token = original.header(TOKEN_HEADER)?.toLongOrNull()
    val request =
      if (token != null) original.newBuilder().removeHeader(TOKEN_HEADER).build() else original
    val load = token?.let { loads[it] }
    load?.attach(chain.call())
    val response = chain.proceed(request)
    val listener = load?.listener ?: return response
    val body = response.body ?: return response
    return response.newBuilder().body(CountingBody(body, listener)).build()
  }

  /** Called on an OkHttp thread; implementations must hop threads themselves. */
  fun interface Listener {
    fun onBytes(completed: Long, total: Long)
  }

  // Not named `delegate`: that would clash with ForwardingSource.delegate.
  private class CountingBody(
    private val body: ResponseBody,
    private val listener: Listener,
  ) : ResponseBody() {
    private val source: BufferedSource by lazy {
      object : ForwardingSource(body.source()) {
        var completed = 0L

        override fun read(sink: Buffer, byteCount: Long): Long {
          val read = super.read(sink, byteCount)
          if (read > 0) {
            completed += read
            listener.onBytes(completed, body.contentLength())
          }
          return read
        }
      }
        .buffer()
    }

    override fun contentType(): MediaType? = body.contentType()

    override fun contentLength(): Long = body.contentLength()

    override fun source(): BufferedSource = source
  }

  /** One load: who hears its progress, and the call to cancel with it. */
  private class Load(val listener: Listener?) {
    // Written on an OkHttp thread, cancelled from the main thread. Each
    // side writes its own field before reading the other's, so whichever
    // comes second sees the first.
    @Volatile private var call: Call? = null

    @Volatile private var cancelled = false

    fun attach(call: Call) {
      this.call = call
      // Cancelled while the call was still being set up.
      if (cancelled) call.cancel()
    }

    fun cancel() {
      cancelled = true
      call?.cancel()
    }
  }

  companion object {
    const val TOKEN_HEADER = "X-TurboImage-Load"

    private val nextToken = AtomicLong(1)
    private val loads = ConcurrentHashMap<Long, Load>()

    /**
     * Registers a load and returns the token to send with its request.
     * [listener] is null when nothing listens: the body is not counted.
     */
    fun register(listener: Listener?): Long = nextToken.getAndIncrement().also { loads[it] = Load(listener) }

    /** The load is over: its call is left alone. */
    fun unregister(token: Long) {
      loads.remove(token)
    }

    /** The tokens of every load still registered. Tests check that a finished load leaves none. */
    internal fun registeredTokens(): Set<Long> = loads.keys.toSet()

    /** The load was cancelled: closes its connection, if it has one. */
    fun cancel(token: Long) {
      loads.remove(token)?.cancel()
    }
  }
}
