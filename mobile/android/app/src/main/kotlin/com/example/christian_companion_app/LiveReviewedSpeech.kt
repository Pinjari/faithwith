package com.example.christian_companion_app

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale

internal object LiveReviewedSpeech {
    // Up to 40 seconds of mono PCM16 at 48 kHz plus the WAV header.
    private const val MAX_WAV_BYTES = 48_000L * 2 * 40 + 4_096

    fun attachTo(engine: FlutterEngine, context: Context) {
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "christian_companion/live_reviewed_speech")
        channel.setMethodCallHandler { call, result ->
            if (call.method == "synthesize") {
                val args = call.arguments as? Map<*, *>
                val text = (args?.get("text") as? String) ?: (call.arguments as? String)
                val language = args?.get("language") as? String
                if (text.isNullOrBlank() || text.length > 600) result.success(null)
                else synthesize(context, text, language, result)
                return@setMethodCallHandler
            }
            if (call.method != "transcribe") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val args = call.arguments as? Map<*, *>
            val pcm = (args?.get("pcm") as? ByteArray) ?: (call.arguments as? ByteArray)
            val language = args?.get("language") as? String
            if (Build.VERSION.SDK_INT < 33 || pcm == null || pcm.size !in 1..192000 ||
                !SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) {
                result.success(null)
            } else {
                transcribe(context, pcm, language, result)
            }
        }
    }

    private fun resolveLocale(tag: String?): Locale {
        if (tag.isNullOrBlank()) return Locale.US
        return Locale.forLanguageTag(tag).takeIf { it.language.isNotBlank() } ?: Locale.US
    }

    private fun synthesize(
        context: Context,
        text: String,
        language: String?,
        result: MethodChannel.Result,
    ) {
        val targetLocale = resolveLocale(language)
        val main = Handler(Looper.getMainLooper())
        val file = runCatching { File.createTempFile("live-reviewed-", ".wav", context.cacheDir) }.getOrNull()
        if (file == null) {
            result.success(null)
            return
        }
        var engine: TextToSpeech? = null
        var finished = false
        fun finish(audio: ByteArray?) {
            if (finished) return
            finished = true
            engine?.shutdown()
            file.delete()
            result.success(audio)
        }
        engine = TextToSpeech(context) { status ->
            main.post {
                val tts = engine
                if (finished) return@post
                if (status != TextToSpeech.SUCCESS || tts == null) {
                    finish(null)
                    return@post
                }
                val offlineVoices = tts.voices?.filter { candidate ->
                    !candidate.isNetworkConnectionRequired &&
                        TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in candidate.features
                }.orEmpty()
                val voice = offlineVoices.firstOrNull { it.locale == targetLocale }
                    ?: offlineVoices.firstOrNull { it.locale.language == targetLocale.language }
                if (voice != null) {
                    if (tts.setVoice(voice) != TextToSpeech.SUCCESS) {
                        finish(null)
                        return@post
                    }
                } else {
                    val langSupport = tts.setLanguage(targetLocale)
                    if (langSupport == TextToSpeech.LANG_MISSING_DATA ||
                        langSupport == TextToSpeech.LANG_NOT_SUPPORTED
                    ) {
                        finish(null)
                        return@post
                    }
                }
                tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(utteranceId: String?) = Unit
                    override fun onError(utteranceId: String?) { main.post { finish(null) } }
                    override fun onDone(utteranceId: String?) {
                        val audio = runCatching {
                            file.takeIf { it.length() in 44..MAX_WAV_BYTES }?.readBytes()
                        }.getOrNull()
                        main.post { finish(audio) }
                    }
                })
                if (tts.synthesizeToFile(text, Bundle(), file, "reviewed-reply") != TextToSpeech.SUCCESS) finish(null)
            }
        }
        main.postDelayed({ finish(null) }, 3500)
    }

    @android.annotation.TargetApi(33)
    private fun transcribe(
        context: Context,
        pcm: ByteArray,
        language: String?,
        result: MethodChannel.Result,
    ) {
        val targetLanguage = resolveLocale(language).toLanguageTag()
        val main = Handler(Looper.getMainLooper())
        val recognizer = try {
            SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
        } catch (_: Exception) {
            result.success(null)
            return
        }
        val pipe = try {
            ParcelFileDescriptor.createPipe()
        } catch (_: Exception) {
            recognizer.destroy()
            result.success(null)
            return
        }
        val segments = mutableListOf<String>()
        var finished = false
        fun finish(text: String?) {
            if (finished) return
            finished = true
            recognizer.destroy()
            runCatching { pipe[0].close() }
            runCatching { pipe[1].close() }
            result.success(text?.trim()?.takeIf { it.isNotEmpty() })
        }
        fun first(bundle: Bundle) = bundle.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
        recognizer.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) = Unit
            override fun onBeginningOfSpeech() = Unit
            override fun onRmsChanged(rmsdB: Float) = Unit
            override fun onBufferReceived(buffer: ByteArray?) = Unit
            override fun onEndOfSpeech() = Unit
            override fun onError(error: Int) = finish(null)
            override fun onResults(results: Bundle) = finish(first(results))
            override fun onPartialResults(partialResults: Bundle?) = Unit
            override fun onEvent(eventType: Int, params: Bundle?) = Unit
            override fun onSegmentResults(segmentResults: Bundle) { first(segmentResults)?.let(segments::add) }
            override fun onEndOfSegmentedSession() = finish(segments.joinToString(" "))
        })
        try {
            recognizer.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, targetLanguage)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pipe[0])
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, 16000)
                putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE)
            })
            Thread {
                runCatching { ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { it.write(pcm) } }
            }.start()
            main.postDelayed({ finish(null) }, 2800)
        } catch (_: Exception) {
            finish(null)
        }
    }
}
