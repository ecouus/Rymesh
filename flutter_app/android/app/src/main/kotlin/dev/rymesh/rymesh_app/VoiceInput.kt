package dev.rymesh.rymesh_app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

internal class VoiceInput(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    companion object {
        const val REQ_RECORD_AUDIO = 2001
        const val REQ_SPEECH_INTENT = 2002
    }

    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "dev.rymesh.app/voice")
    private var recognizer: SpeechRecognizer? = null
    private var listening = false
    private var pendingLocale: String? = null
    private var pendingStartResult: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val locale = call.argument<String>("locale") ?: Locale.getDefault().toLanguageTag()
                    start(locale, result)
                }
                "stop" -> {
                    stop()
                    result.success(null)
                }
                "cancel" -> {
                    cancel()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun start(locale: String, result: MethodChannel.Result) {
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            pendingLocale = locale
            pendingStartResult = result
            activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_RECORD_AUDIO)
            return
        }
        startAuthorized(locale, result)
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQ_RECORD_AUDIO) return false
        val res = pendingStartResult
        val loc = pendingLocale ?: Locale.getDefault().toLanguageTag()
        pendingStartResult = null
        pendingLocale = null
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            if (res != null) startAuthorized(loc, res)
        } else {
            res?.error("permission_denied", "Microphone permission denied", null)
        }
        return true
    }

    private fun startAuthorized(locale: String, result: MethodChannel.Result) {
        main.post {
            if (SpeechRecognizer.isRecognitionAvailable(activity)) {
                startInlineRecognizer(locale, result)
            } else {
                startFallbackIntent(locale, result)
            }
        }
    }

    private fun startInlineRecognizer(locale: String, result: MethodChannel.Result) {
        stopInternal(destroy = true)
        val sr = SpeechRecognizer.createSpeechRecognizer(activity)
        recognizer = sr
        listening = true
        sr.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {
                channel.invokeMethod("onReady", null)
            }
            override fun onBeginningOfSpeech() = Unit
            override fun onRmsChanged(rmsdB: Float) {
                channel.invokeMethod("onRms", rmsdB.toDouble())
            }
            override fun onBufferReceived(buffer: ByteArray?) = Unit
            override fun onEndOfSpeech() = Unit
            override fun onError(error: Int) {
                listening = false
                // If inline recognizer is unavailable/unsupported on some OEMs, fall back cleanly
                if (error == SpeechRecognizer.ERROR_CLIENT ||
                    error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ||
                    error == SpeechRecognizer.ERROR_RECOGNIZER_BUSY
                ) {
                    channel.invokeMethod("onError", errorMessage(error))
                } else if (error == SpeechRecognizer.ERROR_NO_MATCH ||
                    error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT
                ) {
                    channel.invokeMethod("onDone", null)
                } else {
                    channel.invokeMethod("onError", errorMessage(error))
                }
                stopInternal(destroy = true)
            }
            override fun onResults(results: Bundle?) {
                listening = false
                val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.firstOrNull()?.trim().orEmpty()
                if (text.isNotEmpty()) {
                    channel.invokeMethod("onFinal", text)
                }
                channel.invokeMethod("onDone", null)
                stopInternal(destroy = true)
            }
            override fun onPartialResults(partialResults: Bundle?) {
                val text = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.firstOrNull()?.trim().orEmpty()
                if (text.isNotEmpty()) {
                    channel.invokeMethod("onPartial", text)
                }
            }
            override fun onEvent(eventType: Int, params: Bundle?) = Unit
        })

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, locale)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        try {
            sr.startListening(intent)
            result.success("inline")
        } catch (e: Exception) {
            stopInternal(destroy = true)
            startFallbackIntent(locale, result)
        }
    }

    @Suppress("DEPRECATION")
    private fun startFallbackIntent(locale: String, result: MethodChannel.Result) {
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, locale)
        }
        try {
            activity.startActivityForResult(intent, REQ_SPEECH_INTENT)
            listening = true
            result.success("intent")
        } catch (e: Exception) {
            result.error("speech_unavailable", "No speech recognition service available", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_SPEECH_INTENT) return false
        listening = false
        if (resultCode == Activity.RESULT_OK) {
            val text = data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                ?.firstOrNull()?.trim().orEmpty()
            if (text.isNotEmpty()) {
                channel.invokeMethod("onFinal", text)
            }
        }
        channel.invokeMethod("onDone", null)
        return true
    }

    fun stop() {
        main.post {
            if (listening) {
                listening = false
                try {
                    recognizer?.stopListening()
                } catch (_: Exception) {
                }
            }
        }
    }

    fun cancel() {
        main.post {
            stopInternal(destroy = true)
            channel.invokeMethod("onDone", null)
        }
    }

    private fun stopInternal(destroy: Boolean) {
        listening = false
        try {
            recognizer?.cancel()
            if (destroy) {
                recognizer?.destroy()
                recognizer = null
            }
        } catch (_: Exception) {
            recognizer = null
        }
    }

    fun close() {
        main.post { stopInternal(destroy = true) }
        channel.setMethodCallHandler(null)
    }

    private fun errorMessage(code: Int): String = when (code) {
        SpeechRecognizer.ERROR_AUDIO -> "audio_error"
        SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "network_error"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "permission_denied"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "busy"
        else -> "speech_failed"
    }
}
