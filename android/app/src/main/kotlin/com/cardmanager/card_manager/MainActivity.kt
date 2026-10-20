package com.cardmanager.card_manager

import android.app.Activity
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.cardmanager.card_manager.processor.CardTextRecognizer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.cardmanager.card_manager/ocr"
    private val REQUEST_CODE_OCR = 1001
    private var pendingResult: MethodChannel.Result? = null

    // Lectures OCR d'une carte (import « Classer carte d'étudiant »).
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startOcrScan" -> {
                    pendingResult = result
                    val intent = Intent(this, ScanActivity::class.java)
                    startActivityForResult(intent, REQUEST_CODE_OCR)
                }
                "recognizeText" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("ARG", "Chemin du fichier manquant", null)
                    } else {
                        scope.launch {
                            try {
                                result.success(CardTextRecognizer(applicationContext).recognize(path))
                            } catch (e: Exception) {
                                result.error("OCR", e.localizedMessage ?: "Lecture impossible", null)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_CODE_OCR) {
            if (resultCode == Activity.RESULT_OK && data != null) {
                val jsonResult = data.getStringExtra("ocr_result")
                pendingResult?.success(jsonResult)
            } else {
                pendingResult?.success(null)
            }
            pendingResult = null
        }
    }
}
