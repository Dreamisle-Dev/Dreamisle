package org.dreamisledev.dreamisle

import android.content.Context

/**
 * Direct JNI bridge from Android native services (MediaSession / Notification actions)
 * into the process-wide Rust audio engine singleton.
 * Also initializes `ndk_context` on Android so `cpal`/`oboe` never panics at runtime.
 */
object RustEngineBridge {
    @Volatile
    private var loaded = false

    @Volatile
    private var contextInitialized = false

    fun ensureLoaded(): Boolean {
        if (loaded) return true
        return try {
            System.loadLibrary("rust_lib_dreamisle")
            loaded = true
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun initWithContext(context: Context): Boolean {
        if (!ensureLoaded()) return false
        if (contextInitialized) return true
        return try {
            nativeInitAndroidContext(context.applicationContext)
            contextInitialized = true
            true
        } catch (_: Throwable) {
            false
        }
    }

    external fun nativeInitAndroidContext(context: Context)
    external fun nativePlay()
    external fun nativePause()
    external fun nativeTogglePlay()
    external fun nativeNext()
    external fun nativePrevious()
    external fun nativeSeekMs(positionMs: Long)
}
