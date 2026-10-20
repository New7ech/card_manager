package com.cardmanager.card_manager.processor

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.media.ExifInterface
import android.os.ParcelFileDescriptor
import androidx.core.graphics.createBitmap
import com.googlecode.tesseract.android.TessBaseAPI
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException

/**
 * Texte d'une seule carte (photo, ou première page d'un PDF) pour l'import
 * « Classer carte d'étudiant » : l'INE y est cherché côté Dart.
 */
class CardTextRecognizer(private val context: Context) {

    // Côté le plus long de l'image analysée : assez pour l'OCR, sans saturer
    // la mémoire avec une photo de 12 Mpx.
    private val maxSide = 2400

    suspend fun recognize(path: String): String = withContext(Dispatchers.IO) {
        val file = File(path)
        if (!file.exists()) throw IOException("Fichier introuvable : $path")
        val tessDataPath = PdfProcessor(context).prepareTesseractData()
        val bitmap = if (path.lowercase().endsWith(".pdf")) renderPdf(file) else decodeImage(file)
        val tess = TessBaseAPI().apply {
            init(tessDataPath, "fra")
            setPageSegMode(TessBaseAPI.PageSegMode.PSM_AUTO)
        }
        try {
            tess.setImage(bitmap)
            tess.getUTF8Text() ?: ""
        } finally {
            tess.recycle()
            bitmap.recycle()
        }
    }

    /** Première page rendue sur fond blanc (texte noir sur transparent sinon). */
    private fun renderPdf(file: File): Bitmap {
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
            val renderer = PdfRenderer(pfd)
            try {
                val page = renderer.openPage(0)
                try {
                    // 300 DPI, borné à maxSide.
                    val scale = minOf(300f / 72f, maxSide.toFloat() / maxOf(page.width, page.height))
                    val bitmap = createBitmap((page.width * scale).toInt(), (page.height * scale).toInt())
                    bitmap.eraseColor(Color.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                    return bitmap
                } finally {
                    page.close()
                }
            } finally {
                renderer.close()
            }
        }
    }

    /** Photo réduite à maxSide et redressée selon son orientation EXIF. */
    private fun decodeImage(file: File): Bitmap {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
        val bitmap = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })
            ?: throw IOException("Image illisible : ${file.name}")

        val degrees = try {
            when (ExifInterface(file.path).getAttributeInt(
                ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL
            )) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } catch (e: Exception) {
            0f
        }
        if (degrees == 0f) return bitmap
        val rotated = Bitmap.createBitmap(
            bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(degrees) }, true
        )
        if (rotated != bitmap) bitmap.recycle()
        return rotated
    }
}
