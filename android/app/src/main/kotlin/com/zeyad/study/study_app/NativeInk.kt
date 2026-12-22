package com.zeyad.study.study_app

import android.app.Activity
import android.graphics.Canvas
import android.graphics.Paint
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.annotation.RequiresApi
import androidx.graphics.lowlatency.LowLatencyCanvasView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentLinkedQueue
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sin

/**
 * Low-latency pen ink. The stroke being written is drawn by Android straight
 * into a "front buffer" on top of the app (androidx.graphics
 * LowLatencyCanvasView), skipping Flutter's frame pipeline, so the line keeps
 * up with the pen tip. When the pen lifts, the page draws the finished stroke
 * as usual and this layer is cleared once that has reached the screen.
 *
 * Flutter decides what the pen is doing (writing, tapping a button, using
 * the lasso…): native ink only shows a stroke once the canvas confirms it is
 * ink ("begin", with the pen's colour and size). Until then the samples are
 * kept, and drawn the moment it confirms, a few milliseconds later.
 *
 * Channel "notes/ink":
 *  - available -> Boolean
 *  - begin {color, widthPx, style 0 pen / 1 fountain, pressure, feel 0-2,
 *    smoothing 0-2, unitPx (screen px per page unit)}: the current pen
 *    stroke is ink, draw it.
 *  - drop: stop drawing the current stroke and clear (shape snapped, stroke
 *    cancelled).
 *  - done: the page has drawn every finished stroke, clear when idle.
 *  - stats -> map, for tests.  testEvent {action, x, y, pressure}: sends a
 *    pen event through the app as if from the pen (tests on the emulator).
 */
class NativeInk(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "notes/ink")
    private val main = Handler(Looper.getMainLooper())
    private var view: View? = null
    private var ink: Ink? = null

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "available" -> result.success(attach())
                    "begin" -> {
                        ink?.begin(
                            color = (call.argument<Number>("color") ?: 0xFF000000).toInt(),
                            widthPx = call.argument<Double>("widthPx") ?: 4.0,
                            style = call.argument<Int>("style") ?: 0,
                            pressureOn = call.argument<Boolean>("pressure") ?: true,
                            feel = call.argument<Int>("feel") ?: 1,
                            smoothing = call.argument<Int>("smoothing") ?: 1,
                            unitPx = call.argument<Double>("unitPx") ?: 1.0,
                        )
                        result.success(ink != null)
                    }
                    "drop" -> {
                        ink?.drop()
                        result.success(null)
                    }
                    "done" -> {
                        ink?.done()
                        result.success(null)
                    }
                    "stats" -> result.success(ink?.stats() ?: mapOf("available" to false))
                    "testEvent" -> {
                        testEvent(
                            call.argument<Int>("action")!!,
                            call.argument<Double>("x")!!.toFloat(),
                            call.argument<Double>("y")!!.toFloat(),
                            (call.argument<Double>("pressure") ?: 0.5).toFloat(),
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Throwable) {
                result.error("ink", e.message ?: e.toString(), null)
            }
        }
    }

    /** Adds the ink layer over the app (Android 10+). */
    private fun attach(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        if (ink != null) return true
        return try {
            val i = Ink()
            val v = i.makeView(activity)
            activity.addContentView(
                v,
                ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
            )
            view = v
            ink = i
            true
        } catch (e: Throwable) {
            false
        }
    }

    /** Called with every touch event before Flutter sees it. */
    fun onTouch(ev: MotionEvent) {
        val i = ink ?: return
        try {
            val v = view ?: return
            val loc = IntArray(2)
            v.getLocationInWindow(loc)
            i.onTouch(ev, loc[0].toFloat(), loc[1].toFloat())
        } catch (_: Throwable) {
        }
    }

    private var testDownTime = 0L

    private fun testEvent(action: Int, x: Float, y: Float, pressure: Float) {
        val now = SystemClock.uptimeMillis()
        if (action == MotionEvent.ACTION_DOWN) testDownTime = now
        val props = arrayOf(MotionEvent.PointerProperties().apply {
            id = 0
            toolType = MotionEvent.TOOL_TYPE_STYLUS
        })
        val coords = arrayOf(MotionEvent.PointerCoords().apply {
            this.x = x
            this.y = y
            this.pressure = pressure
            size = 0.01f
        })
        val ev = MotionEvent.obtain(
            testDownTime, now, action, 1, props, coords, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_STYLUS, 0,
        )
        activity.dispatchTouchEvent(ev)
        ev.recycle()
    }

    /** A piece of line to draw: from (x1, y1) to (x2, y2) in view pixels. */
    private class Seg(val x1: Float, val y1: Float, val x2: Float, val y2: Float, val w: Float, val color: Int)

    private inner class Ink {
        private var lv: Any? = null

        @RequiresApi(Build.VERSION_CODES.Q)
        fun makeView(activity: Activity): View {
            val v = LowLatencyCanvasView(activity)
            v.isClickable = false
            v.isFocusable = false
            v.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            v.setRenderCallback(object : LowLatencyCanvasView.Callback {
                private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    style = Paint.Style.STROKE
                    strokeCap = Paint.Cap.ROUND
                    strokeJoin = Paint.Join.ROUND
                }

                /** Everything on the layer now, to redraw it if Android asks. */
                private val shown = ArrayList<Seg>()

                override fun onRedrawRequested(canvas: Canvas, width: Int, height: Int) {
                    if (wipe) {
                        wipe = false
                        shown.clear()
                    }
                    canvas.drawColor(0, android.graphics.PorterDuff.Mode.CLEAR)
                    for (s in shown) draw(canvas, s)
                }

                override fun onDrawFrontBufferedLayer(canvas: Canvas, width: Int, height: Int) {
                    if (wipe) {
                        wipe = false
                        shown.clear()
                    }
                    while (true) {
                        val s = queue.poll() ?: break
                        shown.add(s)
                        draw(canvas, s)
                    }
                }

                private fun draw(canvas: Canvas, s: Seg) {
                    paint.color = s.color
                    paint.strokeWidth = s.w
                    canvas.drawLine(s.x1, s.y1, s.x2, s.y2, paint)
                }
            })
            lv = v
            // Start from a see-through layer.
            main.post { clearNow() }
            return v
        }

        private val queue = ConcurrentLinkedQueue<Seg>()

        @Volatile
        private var wipe = false

        // ---- the stroke being written ---------------------------------------

        private var pointerId = -1
        private var acked = false
        private var dropped = false
        private var pending = ArrayList<DoubleArray>() // x, y, pressure, time ms, before "begin"
        private var lastX = 0f
        private var lastY = 0f
        private var lastW = -1f
        private var pr = -1f
        private var started = false
        private var color = 0
        private var widthPx = 4f
        private var style = 0
        private var pressureOn = true
        private var feel = 1
        private var unitPx = 1.0
        private var filter: OneEuro? = null
        private var rawLastX = 0f
        private var rawLastY = 0f
        private var pMin = 0f
        private var pMax = 1f

        /** Something is drawn on the layer. */
        private var onScreen = false
        private val clearLater = Runnable { if (pointerId < 0 && onScreen) clearNow() }

        /** If the page never confirms a stroke (the pen tapped a button), forget it. */
        private val forget = Runnable {
            if (pointerId < 0 && !acked) {
                pending = ArrayList()
                if (onScreen) clearNow()
            }
        }

        // Stats for tests.
        private var segments = 0
        private var clears = 0
        private var begins = 0

        fun stats(): Map<String, Any> =
            mapOf("available" to true, "segments" to segments, "clears" to clears, "begins" to begins,
                "onScreen" to onScreen, "writing" to (pointerId >= 0))

        fun onTouch(ev: MotionEvent, vx: Float, vy: Float) {
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                    val idx = ev.actionIndex
                    if (pointerId >= 0 || ev.getToolType(idx) != MotionEvent.TOOL_TYPE_STYLUS) return
                    pointerId = ev.getPointerId(idx)
                    acked = false
                    dropped = false
                    started = false
                    pending = ArrayList()
                    // A stroke still on the layer stays until the page shows this
                    // one too (its "done").
                    main.removeCallbacks(clearLater)
                    main.removeCallbacks(forget)
                    val range = ev.device?.getMotionRange(MotionEvent.AXIS_PRESSURE)
                    pMin = range?.min ?: 0f
                    pMax = range?.max ?: 1f
                    add(ev.getX(idx) - vx, ev.getY(idx) - vy, ev.getPressure(idx), ev.eventTime.toDouble())
                }
                MotionEvent.ACTION_MOVE -> {
                    if (pointerId < 0) return
                    val idx = ev.findPointerIndex(pointerId)
                    if (idx < 0) return
                    for (h in 0 until ev.historySize) {
                        add(ev.getHistoricalX(idx, h) - vx, ev.getHistoricalY(idx, h) - vy,
                            ev.getHistoricalPressure(idx, h), ev.getHistoricalEventTime(h).toDouble())
                    }
                    add(ev.getX(idx) - vx, ev.getY(idx) - vy, ev.getPressure(idx), ev.eventTime.toDouble())
                    flush()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> {
                    if (pointerId < 0 || ev.getPointerId(ev.actionIndex) != pointerId) return
                    val idx = ev.actionIndex
                    add(ev.getX(idx) - vx, ev.getY(idx) - vy, ev.getPressure(idx), ev.eventTime.toDouble())
                    finishLine()
                    flush()
                    pointerId = -1
                    // The page may still confirm a quick stroke; if it doesn't,
                    // it wasn't ink. And if its "done" never comes, don't leave
                    // a copy of the line over the page.
                    main.postDelayed(if (acked) clearLater else forget, if (acked) 1500L else 300L)
                }
                MotionEvent.ACTION_CANCEL -> {
                    if (pointerId < 0) return
                    pointerId = -1
                    drop()
                }
            }
        }

        fun begin(color: Int, widthPx: Double, style: Int, pressureOn: Boolean, feel: Int, smoothing: Int, unitPx: Double) {
            if (dropped || acked) return
            acked = true
            begins++
            this.color = color
            this.widthPx = widthPx.toFloat()
            this.style = style
            this.pressureOn = pressureOn
            this.feel = feel
            this.unitPx = max(unitPx, 1e-3)
            filter = if (smoothing > 0) OneEuro.forLevel(smoothing) else null
            val was = pending
            pending = ArrayList()
            val writing = pointerId >= 0
            for ((k, p) in was.withIndex()) {
                // After the pen lifted, the last sample is where it lifted.
                if (!writing && k == was.size - 1 && was.size > 1) {
                    raw(p[0].toFloat(), p[1].toFloat(), p[2].toFloat(), p[3])
                    finishLine()
                } else {
                    raw(p[0].toFloat(), p[1].toFloat(), p[2].toFloat(), p[3])
                }
            }
            flush()
        }

        fun drop() {
            dropped = true
            acked = false
            pending = ArrayList()
            clearNow()
        }

        fun done() {
            if (pointerId >= 0) return // a new stroke is being written: clear with its "done"
            // The page's frame is built but may not be on screen yet: wait a
            // few frames so the line never blinks out.
            main.removeCallbacks(clearLater)
            main.postDelayed(clearLater, 50)
        }

        private fun clearNow() {
            queue.clear()
            wipe = true
            onScreen = false
            clears++
            (lv as? LowLatencyCanvasView)?.clear()
        }

        private fun add(x: Float, y: Float, p: Float, t: Double) {
            if (dropped) return
            if (!acked) {
                pending.add(doubleArrayOf(x.toDouble(), y.toDouble(), p.toDouble(), t))
                return
            }
            raw(x, y, p, t)
        }

        /** The pressure as the page sees it: scaled to 0..1, then the "pressure feel". */
        private fun pressureOf(raw: Float): Float {
            if (!pressureOn) return 0.5f
            val range = pMax - pMin
            val p = (if (range > 0) (raw - pMin) / range else raw).coerceIn(0f, 1f)
            return when (feel) {
                0 -> p.toDouble().pow(0.6).toFloat()
                2 -> p.toDouble().pow(1.6).toFloat()
                else -> p
            }
        }

        private fun raw(x: Float, y: Float, rawP: Float, t: Double) {
            rawLastX = x
            rawLastY = y
            val p = pressureOf(rawP)
            if (!started) {
                started = true
                pr = p
                // Smoothing works in page units, like the page's own.
                filter?.reset(x / unitPx, y / unitPx, t)
                lastX = x
                lastY = y
                lastW = -1f
                // A dot where the pen landed.
                segment(x, y, x + 0.01f, y + 0.01f)
                return
            }
            val f = filter
            var qx = x
            var qy = y
            if (f != null) {
                val (fx, fy) = f.filter(x / unitPx, y / unitPx, t)
                qx = (fx * unitPx).toFloat()
                qy = (fy * unitPx).toFloat()
            }
            if (hypot(qx - lastX, qy - lastY) < 0.5f) return
            pr += (p - pr) * 0.4f
            segment(lastX, lastY, qx, qy)
            lastX = qx
            lastY = qy
        }

        /** The last bit of line, to where the pen lifted (the page does the same). */
        private fun finishLine() {
            if (!started || !acked) return
            if (hypot(rawLastX - lastX, rawLastY - lastY) > 0.3f * unitPx.toFloat()) {
                segment(lastX, lastY, rawLastX, rawLastY)
                lastX = rawLastX
                lastY = rawLastY
            }
        }

        private fun segment(x1: Float, y1: Float, x2: Float, y2: Float) {
            // Width from pressure, as the page draws it.
            var w = widthPx * (0.4f + 0.9f * pr.coerceIn(0f, 1f))
            if (style == 1) {
                val ang = atan2((y2 - y1).toDouble(), (x2 - x1).toDouble())
                w *= (0.32 + 1.25 * abs(sin(ang - PI / 4))).toFloat()
                if (lastW > 0) w = lastW * 0.55f + w * 0.45f
            }
            lastW = w
            queue.add(Seg(x1, y1, x2, y2, max(w, 0.5f), color))
            segments++
            onScreen = true
        }

        private fun flush() {
            if (!queue.isEmpty()) (lv as? LowLatencyCanvasView)?.renderFrontBufferedLayer()
        }
    }
}

/** The same "One Euro" smoothing as the page's (lib/canvas/smoothing.dart). */
class OneEuro(private val minCutoff: Double, private val beta: Double, private val dCutoff: Double = 1.0) {
    private var t: Double? = null
    private var x = 0.0
    private var y = 0.0
    private var dx = 0.0
    private var dy = 0.0

    fun reset(x: Double, y: Double, timeMs: Double) {
        this.x = x
        this.y = y
        dx = 0.0
        dy = 0.0
        t = timeMs
    }

    fun filter(nx: Double, ny: Double, timeMs: Double): Pair<Double, Double> {
        val t0 = t
        if (t0 == null) {
            reset(nx, ny, timeMs)
            return Pair(nx, ny)
        }
        val dt = max(timeMs - t0, 1.0) / 1000.0
        t = max(timeMs, t0)
        val ad = alpha(dCutoff, dt)
        dx += ad * ((nx - x) / dt - dx)
        dy += ad * ((ny - y) / dt - dy)
        val speed = hypot(dx, dy)
        val a = alpha(minCutoff + beta * speed, dt)
        x += a * (nx - x)
        y += a * (ny - y)
        return Pair(x, y)
    }

    companion object {
        fun forLevel(level: Int) = if (level >= 2) OneEuro(4.0, 0.06) else OneEuro(10.0, 0.2)

        private fun alpha(cutoff: Double, dt: Double): Double {
            val tau = 1.0 / (2 * PI * cutoff)
            return 1.0 / (1.0 + tau / dt)
        }
    }
}
