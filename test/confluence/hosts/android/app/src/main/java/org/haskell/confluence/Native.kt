package org.haskell.confluence

import android.graphics.Bitmap

/**
 * The Haskell game in libconfluence.so.  Each method is a plain Haskell
 * `foreign export ccall "Java_org_haskell_confluence_Native_<name>"`
 * (platform/android/jni/Exports.hs); loading the library runs its
 * JNI_OnLoad, which starts the GHC runtime.
 */
object Native {
    init {
        System.loadLibrary("confluence")
    }

    /** Starts a game at [level]; below 1 picks a random level. */
    @JvmStatic external fun new(level: Int)

    /** A tap in the 360x520 game screen; true when it started an animation. */
    @JvmStatic external fun tap(x: Int, y: Int): Boolean

    /** Advances the animation one step; true while it needs more ticks. */
    @JvmStatic external fun tick(): Boolean

    /** Draws the game into a 360x520 ARGB_8888 bitmap; false if it can't. */
    @JvmStatic external fun render(bitmap: Bitmap): Boolean

    const val WIDTH = 360
    const val HEIGHT = 520
    /** Confluence.App.tickMillis. */
    const val TICK_MILLIS = 120L
}
