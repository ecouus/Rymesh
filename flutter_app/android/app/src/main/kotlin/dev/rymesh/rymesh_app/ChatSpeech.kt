package dev.rymesh.rymesh_app

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

internal class ChatSpeech(context: Context, messenger: BinaryMessenger) {
    private data class Playback(
        val id: String,
        val text: String,
        val locale: Locale,
        val result: MethodChannel.Result,
        var lastChunk: String? = null,
    )

    private val appContext = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "dev.rymesh.app/speech")
    private var engine: TextToSpeech? = null
    private var ready = false
    private var active: Playback? = null

    init {
        channel.setMethodCallHandler { call, result ->
            val id = call.argument<String>("id")
            when (call.method) {
                "speak" -> {
                    val text = call.argument<String>("text")
                    if (id.isNullOrBlank() || text.isNullOrBlank()) {
                        result.error("invalid_speech", null, null)
                    } else {
                        val locale = Locale.forLanguageTag(call.argument<String>("locale") ?: "")
                        stop()
                        active = Playback(id, text, locale, result)
                        if (ready) play() else if (engine == null) initEngine()
                    }
                }
                "stop" -> {
                    if (id != null && active?.id == id) stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun initEngine() {
        engine = TextToSpeech(appContext) { status ->
            main.post {
                val tts = engine ?: return@post
                if (status != TextToSpeech.SUCCESS) {
                    complete("speech_unavailable")
                    tts.shutdown()
                    engine = null
                    return@post
                }
                tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(utteranceId: String) = Unit
                    override fun onDone(utteranceId: String) {
                        main.post { if (active?.lastChunk == utteranceId) complete() }
                    }
                    @Deprecated("Deprecated in Android")
                    override fun onError(utteranceId: String) = speechError(utteranceId)
                    override fun onError(utteranceId: String, errorCode: Int) = speechError(utteranceId)
                    override fun onStop(utteranceId: String, interrupted: Boolean) {
                        main.post { if (owns(utteranceId)) complete() }
                    }
                })
                ready = true
                play()
            }
        }
    }

    private fun play() {
        val request = active ?: return
        val tts = engine ?: return
        if (request.locale.language.isNotEmpty() && tts.setLanguage(request.locale) < TextToSpeech.LANG_AVAILABLE) {
            tts.setLanguage(Locale.getDefault())
        }
        val limit = TextToSpeech.getMaxSpeechInputLength()
        var start = 0
        var index = 0
        while (start < request.text.length) {
            var end = minOf(start + limit, request.text.length)
            if (end < request.text.length) {
                val space = maxOf(request.text.lastIndexOf(' ', end - 1), request.text.lastIndexOf('\n', end - 1))
                if (space > start + limit / 2) end = space + 1
                if (Character.isHighSurrogate(request.text[end - 1])) end--
            }
            val utteranceId = "${request.id}:$index"
            if (end == request.text.length) request.lastChunk = utteranceId
            val mode = if (index == 0) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD
            if (tts.speak(request.text.substring(start, end), mode, null, utteranceId) != TextToSpeech.SUCCESS) {
                complete("speech_failed")
                tts.stop()
                return
            }
            start = end
            index++
        }
    }

    private fun owns(utteranceId: String): Boolean =
        active?.id == utteranceId.substringBefore(':')

    private fun speechError(utteranceId: String) {
        main.post {
            if (owns(utteranceId)) {
                complete("speech_failed")
                engine?.stop()
            }
        }
    }

    private fun complete(error: String? = null) {
        val request = active ?: return
        active = null
        if (error == null) request.result.success(null) else request.result.error(error, null, null)
    }

    fun stop() {
        complete()
        if (ready) engine?.stop()
    }

    fun close() {
        channel.setMethodCallHandler(null)
        stop()
        engine?.shutdown()
        engine = null
        ready = false
    }
}
