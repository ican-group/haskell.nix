package org.haskell.confluence

import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.os.Bundle
import android.view.Choreographer
import android.view.MotionEvent
import android.view.View

class MainActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The game lives in the Haskell heap, which outlives the activity
        // (on rotation, say), so only start one when the app starts.
        if (savedInstanceState == null) Native.new(0)
        setContentView(ConfluenceView(this))
    }
}

/**
 * Shows the game: Haskell renders into a 360x520 bitmap, which is drawn
 * scaled to fit the view.  Taps are mapped back to the bitmap's pixels.
 */
class ConfluenceView(context: Context) : View(context), Choreographer.FrameCallback {
    private val bitmap = Bitmap.createBitmap(Native.WIDTH, Native.HEIGHT, Bitmap.Config.ARGB_8888)
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val dst = Rect()
    private var ticking = false
    private var lastTick = 0L

    override fun onDraw(canvas: Canvas) {
        Native.render(bitmap)
        val scale = minOf(width.toFloat() / Native.WIDTH, height.toFloat() / Native.HEIGHT)
        val w = (Native.WIDTH * scale).toInt()
        val h = (Native.HEIGHT * scale).toInt()
        val left = (width - w) / 2
        val top = (height - h) / 2
        dst.set(left, top, left + w, top + h)
        canvas.drawColor(Color.BLACK)
        canvas.drawBitmap(bitmap, null, dst, paint)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN && dst.width() > 0) {
            val x = ((event.x - dst.left) * Native.WIDTH / dst.width()).toInt()
            val y = ((event.y - dst.top) * Native.HEIGHT / dst.height()).toInt()
            if (Native.tap(x, y)) startTicking()
            invalidate()
            performClick()
        }
        return true
    }

    override fun performClick(): Boolean = super.performClick()

    private fun startTicking() {
        if (ticking) return
        ticking = true
        lastTick = 0L
        Choreographer.getInstance().postFrameCallback(this)
    }

    override fun doFrame(frameTimeNanos: Long) {
        if (lastTick == 0L) lastTick = frameTimeNanos
        if (frameTimeNanos - lastTick >= Native.TICK_MILLIS * 1_000_000) {
            lastTick = frameTimeNanos
            val more = Native.tick()
            invalidate()
            if (!more) {
                ticking = false
                return
            }
        }
        Choreographer.getInstance().postFrameCallback(this)
    }

    override fun onDetachedFromWindow() {
        Choreographer.getInstance().removeFrameCallback(this)
        ticking = false
        super.onDetachedFromWindow()
    }
}
