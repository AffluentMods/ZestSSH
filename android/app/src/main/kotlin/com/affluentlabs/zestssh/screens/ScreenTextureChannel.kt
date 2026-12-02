package com.affluentlabs.zestssh.screens

import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

/**
 * The Rust library's JNI side (packages/zest_native/rust/src/screen/texture_android.rs). The
 * library is the one Dart loads (libzest_native.so, from the app's native libraries): loading it
 * here as well gives the same library, and lets the JVM find [attach].
 */
object ScreenTextureNative {
    /** Whether the library is there to call. */
    val loaded: Boolean =
        try {
            System.loadLibrary("zest_native")
            true
        } catch (e: UnsatisfiedLinkError) {
            false
        } catch (e: SecurityException) {
            false
        }

    /**
     * The library's texture [picture] is posted to [surface] from now on, or nowhere for null
     * (the surface going). True where the library took it.
     */
    @JvmStatic
    external fun attach(picture: Long, surface: Surface?): Boolean

    /**
     * Lets the library's texture [picture] go, as the Dart side does when its view goes: for an
     * engine that ends with textures still registered, when no Dart code is left to free them.
     */
    @JvmStatic
    external fun free(picture: Long)

    /** Ends every remote screen session of the process (the library's close for each): how many. */
    @JvmStatic
    external fun endSessions(): Int
}

/**
 * A remote screen's picture as one texture on Android (5.0), on "zestssh/screen_texture"
 * (lib/features/screens/view/screen_texture.dart): the engine makes a texture with a Surface of
 * its own (a SurfaceProducer), the Surface is handed to the Rust library, which posts what
 * changed in the picture to it from a thread of its own, and the engine draws the buffer posted
 * where it is. No image is made per frame.
 *
 * Calls: "register" {data: the library's texture} answers {texture, posts: true}, or null where
 * none can be made (the Dart side then draws the tiles' images); "size" {texture, width, height},
 * the picture's size, which the surface's buffers are made at, answers whether the library has
 * a surface of that size to post to (false: asked again, and after a few times the Dart side
 * draws the tiles' images); "unregister" {texture}. To the Dart side: "attachFailed" {texture},
 * a surface made again while the app was away that the library did not take (the Dart side
 * counts it as a refused size, and tells the size again or draws the tiles' images).
 */
class ScreenTextureChannel(engine: FlutterEngine) {
    private class Entry(val producer: TextureRegistry.SurfaceProducer, val picture: Long) {
        /** The size Dart told; the surface is handed over once there is one. */
        var sized = false
    }

    private val textures: TextureRegistry = engine.renderer
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
    private val entries = HashMap<Long, Entry>()
    private var disposed = false
    private val main = Handler(Looper.getMainLooper())

    init {
        live++
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "register" -> result.success(register(call.argument<Number>("data")?.toLong()))
                "size" -> {
                    val texture = call.argument<Number>("texture")?.toLong()
                    val width = call.argument<Number>("width")?.toInt() ?: 0
                    val height = call.argument<Number>("height")?.toInt() ?: 0
                    result.success(texture?.let { entries[it] }?.let { size(it, width, height) } ?: false)
                }
                "unregister" -> {
                    call.argument<Number>("texture")?.toLong()?.let { unregister(it) }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun register(picture: Long?): Map<String, Any>? {
        if (picture == null || picture == 0L || !ScreenTextureNative.loaded) return null
        val producer =
            try {
                textures.createSurfaceProducer()
            } catch (e: RuntimeException) {
                return null
            }
        val entry = Entry(producer, picture)
        producer.setCallback(
            object : TextureRegistry.SurfaceProducer.Callback {
                // The surface was let go while the app was away and is made again: the library
                // posts all of the picture to the new one.
                override fun onSurfaceAvailable() {
                    if (!entry.sized) return
                    val surface =
                        try {
                            entry.producer.surface
                        } catch (e: RuntimeException) {
                            null
                        }
                    // Not taken: nothing reaches the screen, and the Dart side is told.
                    if (surface == null || !handOver(entry, surface)) attachFailed(entry)
                }

                override fun onSurfaceCleanup() {
                    handOver(entry, null)
                }
            },
        )
        entries[producer.id()] = entry
        return mapOf("texture" to producer.id(), "posts" to true)
    }

    /** Whether the library now has a surface of this size to post to. */
    private fun size(entry: Entry, width: Int, height: Int): Boolean {
        if (width <= 0 || height <= 0) return false
        val surface =
            try {
                entry.producer.setSize(width, height)
                entry.sized = true
                // A new size makes a new surface (the producer's next reader): handed over, and
                // the library posts all of the picture to it.
                entry.producer.surface
            } catch (e: RuntimeException) {
                // No buffers of this size on this device (too large a side, no memory).
                return false
            }
        return handOver(entry, surface)
    }

    /**
     * Tells the Dart side that the surface made again for [entry] was not taken by the library,
     * on the main thread (the channel's), where the texture is still open.
     */
    private fun attachFailed(entry: Entry) {
        main.post {
            val id = entry.producer.id()
            if (disposed || entries[id] !== entry) return@post
            channel.invokeMethod("attachFailed", mapOf("texture" to id))
        }
    }

    /** Whether the library took [surface] (or let go of the one it had, for null). */
    private fun handOver(entry: Entry, surface: Surface?): Boolean =
        try {
            ScreenTextureNative.attach(entry.picture, surface)
        } catch (e: UnsatisfiedLinkError) {
            // A library without the function: the picture stays where it was.
            false
        }

    private fun unregister(texture: Long, freePicture: Boolean = false) {
        val entry = entries.remove(texture) ?: return
        entry.producer.setCallback(null)
        handOver(entry, null)
        release(entry)
        if (freePicture) {
            try {
                ScreenTextureNative.free(entry.picture)
            } catch (e: UnsatisfiedLinkError) {
                // A library without the function: the Dart side frees it, where it still runs.
            }
        }
    }

    /**
     * Lets the engine's texture go. A producer over a SurfaceTexture (Android 8 and 9, and some
     * Android 10 devices) releases a surface it only makes when asked for one, and throws where
     * it never was: a texture that got no size yet is asked for its surface first, and whatever
     * a release still throws stays here (this runs from the activity's onDestroy).
     */
    private fun release(entry: Entry) {
        try {
            if (!entry.sized && entry.producer is TextureRegistry.GLTextureConsumer) entry.producer.surface
        } catch (e: RuntimeException) {
            // No surface to be had: the release below says so again, and is caught too.
        }
        try {
            entry.producer.release()
        } catch (e: RuntimeException) {
            // Nothing more to let go.
        }
    }

    /**
     * The engine is going: its textures go with it, and the library's pictures behind them (the
     * Dart side that would free them ends with the engine).
     */
    fun dispose() {
        if (disposed) return
        disposed = true
        live--
        channel.setMethodCallHandler(null)
        for (id in entries.keys.toList()) unregister(id, freePicture = true)
    }

    companion object {
        const val CHANNEL = "zestssh/screen_texture"

        /** The channels made and not disposed: one for each engine of the app's that runs. */
        private var live = 0

        /**
         * Ends every remote screen session the library runs, once no engine of the app's is
         * left: for when the engine that opened them was destroyed and the process stays (a
         * service keeps it), so each session's thread, its picture and its connection do not
         * stay with nothing left to end them. Nothing while another engine runs (a second
         * activity of the app's): its sessions are among them.
         */
        fun endOrphanedSessions() {
            if (live > 0 || !ScreenTextureNative.loaded) return
            try {
                ScreenTextureNative.endSessions()
            } catch (e: UnsatisfiedLinkError) {
                // A library without the function.
            }
        }
    }
}
