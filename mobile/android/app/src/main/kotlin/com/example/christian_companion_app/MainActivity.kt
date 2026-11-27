package com.example.christian_companion_app

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Live Call prototype playback channel; inert unless LIVE_CALL is on.
        LiveAudioPlugin.attachTo(flutterEngine, applicationContext)
        LiveReviewedSpeech.attachTo(flutterEngine, applicationContext)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TIMEZONE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "getTimeZoneName") {
                    result.success(TimeZone.getDefault().id)
                } else {
                    result.notImplemented()
                }
            }
        // Native share sheet for one reply's text. Plain text only: no files,
        // no links built here, and nothing is logged.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "shareText") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val text = call.argument<String>("text")
                if (text.isNullOrBlank()) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                try {
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, text)
                        call.argument<String>("subject")?.let {
                            putExtra(Intent.EXTRA_SUBJECT, it)
                        }
                    }
                    startActivity(Intent.createChooser(send, null))
                    result.success(true)
                } catch (_: Throwable) {
                    result.success(false)
                }
            }
    }

    private companion object {
        const val SHARE_CHANNEL = "christian_companion/share"
        const val TIMEZONE_CHANNEL = "christian_companion/timezone"
    }
}
