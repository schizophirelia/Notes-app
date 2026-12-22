package com.zeyad.study.study_app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.InputDevice
import android.view.MotionEvent
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import java.io.File

/**
 * FlutterFragmentActivity so fingerprint unlock (local_auth) works.
 *
 * Also hands two kinds of launch to the app over the "notes/launch" channel:
 *  - the home-screen Quick note widget  -> "quickNote"
 *  - a PDF shared to / opened with Notes (from Google Drive, Files, Gmail…)
 *    -> "pdf:<path of a private copy>"
 */
class MainActivity : FlutterFragmentActivity() {
    private var channel: MethodChannel? = null
    private var pending: String? = null
    private var penHistory: BasicMessageChannel<Any>? = null
    private var nativeInk: NativeInk? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "notes/launch").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takePending" -> {
                        result.success(pending)
                        pending = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
        // The on-device calculator: formula reader and maths engine, off the UI thread.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "notes/math").setMethodCallHandler { call, result ->
            val main = android.os.Handler(mainLooper)
            fun work(job: () -> Any?) = Thread {
                try {
                    val r = job()
                    main.post { result.success(r) }
                } catch (e: Throwable) {
                    main.post { result.error("math", e.message ?: e.toString(), null) }
                }
            }.start()
            when (call.method) {
                "read" -> work {
                    MathNative.read(
                        call.argument<String>("encoder")!!,
                        call.argument<String>("decoder")!!,
                        call.argument<FloatArray>("pixels")!!,
                        call.argument<Int>("size")!!,
                        call.argument<Int>("maxTokens") ?: 200,
                    )
                }
                "jsSupported" -> result.success(MathNative.jsSupported())
                "js" -> work { MathNative.js(this, call.argument<String>("code")!!, call.argument<Boolean>("fresh") ?: false) }
                else -> result.notImplemented()
            }
        }
        nativeInk = NativeInk(this, flutterEngine.dartExecutor.binaryMessenger)
        penHistory = BasicMessageChannel(flutterEngine.dartExecutor.binaryMessenger, "notes/pen-history", StandardMessageCodec.INSTANCE)
        // Recordings to 16 kHz WAV for on-device transcription, off the UI thread.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "notes/audio").setMethodCallHandler { call, result ->
            when (call.method) {
                "toWav16k" -> {
                    val input = call.argument<String>("input")!!
                    val output = call.argument<String>("output")!!
                    val main = android.os.Handler(mainLooper)
                    Thread {
                        try {
                            val ms = AudioToWav.convert(input, output)
                            main.post { result.success(ms) }
                        } catch (e: Exception) {
                            main.post { result.error("audio", e.message ?: e.toString(), null) }
                        }
                    }.start()
                }
                "holdMic" -> try {
                    RecordingService.start(this)
                    result.success(null)
                } catch (e: Exception) {
                    result.error("audio", e.message ?: e.toString(), null)
                }
                "releaseMic" -> {
                    RecordingService.stop(this)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * A pen reports its position several times per screen frame, and Android
     * packs the in-between samples into each move event as "history". Flutter
     * only reads the newest one, so fast curves turned into straight pieces.
     * The in-between samples go to the canvas here, just before Flutter sees
     * the event: [event time ms, event x, event y, then x, y, pressure, time ms
     * for each sample], in screen pixels.
     */
    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        // The low-latency ink layer sees the pen first (see NativeInk).
        nativeInk?.onTouch(ev)
        val ch = penHistory
        if (ch != null && ev.actionMasked == MotionEvent.ACTION_MOVE && ev.historySize > 0) {
            try {
                for (i in 0 until ev.pointerCount) {
                    val tool = ev.getToolType(i)
                    if (tool != MotionEvent.TOOL_TYPE_STYLUS && tool != MotionEvent.TOOL_TYPE_ERASER) continue
                    val n = ev.historySize
                    val out = DoubleArray(3 + n * 4)
                    out[0] = ev.eventTime.toDouble()
                    out[1] = ev.getX(i).toDouble()
                    out[2] = ev.getY(i).toDouble()
                    for (h in 0 until n) {
                        out[3 + h * 4] = ev.getHistoricalX(i, h).toDouble()
                        out[4 + h * 4] = ev.getHistoricalY(i, h).toDouble()
                        out[5 + h * 4] = ev.getHistoricalPressure(i, h).toDouble()
                        out[6 + h * 4] = ev.getHistoricalEventTime(h).toDouble()
                    }
                    ch.send(out)
                    break
                }
            } catch (_: Exception) {
            }
        }
        return super.dispatchTouchEvent(ev)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) pending = actionFor(intent)
        useFastestRefreshRate()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // Pen events arrive as soon as the digitiser reports them instead
            // of once per frame: lower ink latency on Lenovo Tab P-series pens.
            window.decorView.requestUnbufferedDispatch(InputDevice.SOURCE_STYLUS)
        }
    }

    override fun onResume() {
        super.onResume()
        useFastestRefreshRate() // some tablets drop back to 60 Hz after sleep
        noSystemHandwriting()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) noSystemHandwriting()
    }

    /**
     * Android 13+ turns pen strokes into typed text whenever a text field is
     * connected to the keyboard, and to Android the whole Flutter screen is
     * that field. Writing on the page then drew a thin system line, threw the
     * stroke away and opened the keyboard. Notes has its own ink, so that is
     * off for every view in the window (the keyboard still opens normally
     * when typing with the text tool).
     */
    private fun noSystemHandwriting() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val root = window?.decorView ?: return
        fun off(v: android.view.View) {
            if (v.isAutoHandwritingEnabled) v.isAutoHandwritingEnabled = false
            if (v is android.view.ViewGroup) for (i in 0 until v.childCount) off(v.getChildAt(i))
        }
        try {
            off(root)
            if (!handwritingWatch) {
                handwritingWatch = true
                // Flutter can add views later (platform views, dialogs' surfaces).
                root.viewTreeObserver.addOnGlobalLayoutListener { try { off(root) } catch (_: Exception) {} }
            }
        } catch (_: Exception) {
        }
    }

    private var handwritingWatch = false

    /**
     * Android keeps apps at 60 Hz unless they ask. Lenovo Tab P11 Pro / P12 /
     * Extreme panels run at 90-144 Hz, so pick the fastest mode at the
     * current resolution for smoother scrolling and ink.
     */
    private fun useFastestRefreshRate() {
        try {
            @Suppress("DEPRECATION")
            val display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display else windowManager.defaultDisplay
            display ?: return
            val now = display.mode
            val best = display.supportedModes
                .filter { it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight }
                .maxByOrNull { it.refreshRate } ?: return
            if (best.modeId != window.attributes.preferredDisplayModeId) {
                window.attributes = window.attributes.also { it.preferredDisplayModeId = best.modeId }
            }
        } catch (_: Exception) {
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val action = actionFor(intent) ?: return
        val ch = channel
        if (ch == null) pending = action else ch.invokeMethod("launch", action)
    }

    private fun actionFor(intent: Intent?): String? {
        if (intent == null) return null
        return when (intent.action) {
            QUICK_NOTE -> "quickNote"
            Intent.ACTION_VIEW -> intent.data?.let { copyPdf(it) }?.let { "pdf:$it" }
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                uri?.let { copyPdf(it) }?.let { "pdf:$it" }
            }
            else -> null
        }
    }

    /** Copies a shared PDF into the app's cache, so Dart can read it as a file. */
    private fun copyPdf(uri: Uri): String? = try {
        var name = "Shared.pdf"
        contentResolver.query(uri, null, null, null, null)?.use { c ->
            val i = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (i >= 0 && c.moveToFirst()) name = c.getString(i) ?: name
        }
        val safe = name.replace(Regex("[^A-Za-z0-9 ._()-]"), "_").ifBlank { "Shared.pdf" }
        val dir = File(cacheDir, "inbox").apply { mkdirs() }
        val out = File(dir, if (safe.lowercase().endsWith(".pdf")) safe else "$safe.pdf")
        contentResolver.openInputStream(uri)?.use { input -> out.outputStream().use { input.copyTo(it) } }
        out.absolutePath
    } catch (e: Exception) {
        null
    }

    companion object {
        const val QUICK_NOTE = "com.zeyad.study.QUICK_NOTE"
    }
}
