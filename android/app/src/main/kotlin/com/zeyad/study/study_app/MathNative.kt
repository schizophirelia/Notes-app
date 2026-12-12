package com.zeyad.study.study_app

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import androidx.javascriptengine.JavaScriptIsolate
import androidx.javascriptengine.JavaScriptSandbox
import java.nio.FloatBuffer
import java.nio.LongBuffer
import java.util.concurrent.TimeUnit

/**
 * The on-device calculator's two native pieces, both free and offline:
 *  - [read]: the Texo formula reader (ONNX, downloaded once by the app) turns
 *    a picture of handwritten maths into LaTeX tokens.
 *  - [js]: runs the nerdamer maths engine (integrals, derivatives, equations)
 *    in Android's sandboxed JavaScript engine.
 * Both block, so call them off the main thread.
 */
object MathNative {
    private var env: OrtEnvironment? = null
    private var encoder: OrtSession? = null
    private var decoder: OrtSession? = null
    private var loadedFrom: String? = null

    @Synchronized
    private fun sessions(encPath: String, decPath: String): Pair<OrtSession, OrtSession> {
        val key = "$encPath|$decPath"
        val e = encoder
        val d = decoder
        if (e != null && d != null && loadedFrom == key) return e to d
        e?.close()
        d?.close()
        val ortEnv = env ?: OrtEnvironment.getEnvironment().also { env = it }
        val opts = OrtSession.SessionOptions().apply {
            setIntraOpNumThreads(Runtime.getRuntime().availableProcessors().coerceIn(2, 4))
        }
        val enc = ortEnv.createSession(encPath, opts)
        val dec = ortEnv.createSession(decPath, opts)
        encoder = enc
        decoder = dec
        loadedFrom = key
        return enc to dec
    }

    /**
     * Greedy decoding. [pixels] is a 1x3x[size]x[size] normalised image.
     * Returns the token ids, without the start token, up to the end token.
     */
    @Synchronized
    fun read(encPath: String, decPath: String, pixels: FloatArray, size: Int, maxTokens: Int): IntArray {
        val (enc, dec) = sessions(encPath, decPath)
        val ortEnv = env!!
        val out = ArrayList<Int>()
        OnnxTensor.createTensor(ortEnv, FloatBuffer.wrap(pixels), longArrayOf(1, 3, size.toLong(), size.toLong())).use { img ->
            val encIn = enc.inputNames.first()
            enc.run(mapOf(encIn to img)).use { encOut ->
                val hidden = encOut.get(0) as OnnxTensor
                val seqLen = (hidden.info.shape.getOrNull(1) ?: 1L)
                val ids = arrayListOf(0L) // decoder start token
                for (step in 0 until maxTokens) {
                    val feeds = HashMap<String, OnnxTensor>()
                    val made = ArrayList<OnnxTensor>()
                    for (name in dec.inputNames) {
                        when {
                            name == "input_ids" || name.endsWith("input_ids") -> {
                                val t = OnnxTensor.createTensor(ortEnv, LongBuffer.wrap(ids.toLongArray()), longArrayOf(1, ids.size.toLong()))
                                made.add(t)
                                feeds[name] = t
                            }
                            name.contains("encoder_hidden_states") -> feeds[name] = hidden
                            name.contains("attention_mask") -> {
                                val n = if (name.contains("encoder")) seqLen else ids.size.toLong()
                                val t = OnnxTensor.createTensor(ortEnv, LongBuffer.wrap(LongArray(n.toInt()) { 1L }), longArrayOf(1, n))
                                made.add(t)
                                feeds[name] = t
                            }
                            name == "use_cache_branch" -> {
                                val t = OnnxTensor.createTensor(ortEnv, booleanArrayOf(false))
                                made.add(t)
                                feeds[name] = t
                            }
                        }
                    }
                    var next: Int
                    try {
                        dec.run(feeds, setOf(dec.outputNames.first())).use { res ->
                            val logits = res.get(0) as OnnxTensor
                            val shape = logits.info.shape // [1, n, vocab]
                            val vocab = shape[2].toInt()
                            val buf = logits.floatBuffer
                            val base = (ids.size - 1) * vocab
                            var best = 0
                            var bestV = Float.NEGATIVE_INFINITY
                            for (v in 0 until vocab) {
                                val x = buf.get(base + v)
                                if (x > bestV) {
                                    bestV = x
                                    best = v
                                }
                            }
                            next = best
                        }
                    } finally {
                        made.forEach { it.close() }
                    }
                    if (next == 2) break // end token
                    out.add(next)
                    ids.add(next.toLong())
                }
            }
        }
        return out.toIntArray()
    }

    private var sandbox: JavaScriptSandbox? = null
    private var isolate: JavaScriptIsolate? = null

    /** False on devices whose WebView is too old for the sandbox. */
    fun jsSupported(): Boolean = try {
        JavaScriptSandbox.isSupported()
    } catch (_: Throwable) {
        false
    }

    /**
     * Evaluates [code] and returns its result as a string. Globals persist
     * between calls. Android can stop the sandbox's process (low memory):
     * then this throws "JS_DEAD" and the app loads the library again.
     */
    @Synchronized
    fun js(context: Context, code: String, fresh: Boolean): String = try {
        jsOnce(context, code, fresh)
    } catch (e: Throwable) {
        val cause = (e as? java.util.concurrent.ExecutionException)?.cause ?: e
        val name = cause.javaClass.simpleName
        if (name.contains("Dead") || name.contains("Terminated") || cause is IllegalStateException) {
            try { isolate?.close() } catch (_: Throwable) {}
            try { sandbox?.close() } catch (_: Throwable) {}
            isolate = null
            sandbox = null
            throw IllegalStateException("JS_DEAD $name")
        }
        throw cause
    }

    private fun jsOnce(context: Context, code: String, fresh: Boolean): String {
        if (fresh) {
            isolate?.close()
            isolate = null
        }
        val iso = isolate ?: run {
            val sb = sandbox ?: JavaScriptSandbox.createConnectedInstanceAsync(context.applicationContext)
                .get(20, TimeUnit.SECONDS).also { sandbox = it }
            sb.createIsolate().also { isolate = it }
        }
        return iso.evaluateJavaScriptAsync(code).get(30, TimeUnit.SECONDS) ?: ""
    }
}
