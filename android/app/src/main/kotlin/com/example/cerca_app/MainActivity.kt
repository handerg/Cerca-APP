package com.example.cerca_app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.IsoDep
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.util.Base64
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.StandardCharsets

class MainActivity : FlutterFragmentActivity(), NfcAdapter.ReaderCallback {
    private val channelName = "cerca/nfc_hce"
    private var methodChannel: MethodChannel? = null
    private var nfcAdapter: NfcAdapter? = null
    private var readerModeRequested = false
    private val mainHandler = Handler(Looper.getMainLooper())

    private val reqCameraPerm = 4101
    private val reqPickAvatarGallery = 4102
    private val reqPickAvatarCamera = 4103
    private val reqScanIdCamera = 4104
    private val reqScanIdGallery = 4105

    private var pendingMediaResult: MethodChannel.Result? = null
    private var pendingCameraAction: Int = 0
    private var tempPhotoUri: Uri? = null
    private var tempPhotoFile: File? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        nfcAdapter = NfcAdapter.getDefaultAdapter(this)

        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "isHceSupported" -> {
                    val hasNfc = nfcAdapter != null && nfcAdapter?.isEnabled == true
                    val hasHce = packageManager.hasSystemFeature(
                        PackageManager.FEATURE_NFC_HOST_CARD_EMULATION
                    )
                    result.success(hasNfc && hasHce)
                }

                "startEmulation" -> {
                    val payload = call.argument<String>("payload")
                    if (payload == null) {
                        result.error("INVALID_ARGS", "Missing payload", null)
                    } else {
                        CercaHceState.pendingPayload = payload.toByteArray(StandardCharsets.UTF_8)
                        CercaHceState.onPaymentDelivered = {
                            mainHandler.post {
                                methodChannel?.invokeMethod("onPaymentDelivered", null)
                            }
                        }
                        result.success(true)
                    }
                }

                "stopEmulation" -> {
                    CercaHceState.pendingPayload = null
                    CercaHceState.onPaymentDelivered = null
                    result.success(true)
                }

                "startReader" -> {
                    val adapter = nfcAdapter
                    if (adapter == null || !adapter.isEnabled) {
                        readerModeRequested = false
                        result.success(false)
                    } else {
                        readerModeRequested = true
                        result.success(enableReaderMode())
                    }
                }

                "stopReader" -> {
                    readerModeRequested = false
                    nfcAdapter?.disableReaderMode(this)
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cerca/updater")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAppInfo" -> {
                        try {
                            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
                            } else {
                                @Suppress("DEPRECATION")
                                packageManager.getPackageInfo(packageName, 0)
                            }
                            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                pkgInfo.longVersionCode
                            } else {
                                @Suppress("DEPRECATION")
                                pkgInfo.versionCode.toLong()
                            }
                            result.success(
                                mapOf(
                                    "versionName" to (pkgInfo.versionName ?: "1.0.0"),
                                    "versionCode" to versionCode.toInt(),
                                    "cacheDir" to cacheDir.absolutePath
                                )
                            )
                        } catch (e: Exception) {
                            result.error("APP_INFO_ERROR", e.message, null)
                        }
                    }

                    "installApk" -> {
                        val filePath = call.argument<String>("path")
                        if (filePath.isNullOrBlank()) {
                            result.error("INVALID_PATH", "Missing APK path", null)
                            return@setMethodCallHandler
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                val settingsIntent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(settingsIntent)
                                result.success("permission_required")
                                return@setMethodCallHandler
                            }

                            val apkFile = File(filePath)
                            val apkUri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apkFile
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(apkUri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(installIntent)
                            result.success("started")
                        } catch (e: Exception) {
                            result.error("INSTALL_ERROR", e.message, null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cerca/media")
            .setMethodCallHandler { call, result ->
                if (pendingMediaResult != null) {
                    result.error("BUSY", "Ya hay una captura en curso", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "pickProfilePhoto" -> {
                        val source = call.argument<String>("source") ?: "gallery"
                        pendingMediaResult = result
                        if (source == "camera") {
                            launchCameraWithPermission(reqPickAvatarCamera)
                        } else {
                            launchGallery(reqPickAvatarGallery)
                        }
                    }

                    "scanIdCard" -> {
                        val source = call.argument<String>("source") ?: "camera"
                        pendingMediaResult = result
                        if (source == "gallery") {
                            launchGallery(reqScanIdGallery)
                        } else {
                            launchCameraWithPermission(reqScanIdCamera)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onTagDiscovered(tag: Tag?) {
        if (tag == null) return
        val isoDep = IsoDep.get(tag)
        if (isoDep == null) {
            reportReaderError("NFC detectado, pero no es compatible con pagos Cerca.")
            return
        }

        try {
            isoDep.connect()
            isoDep.timeout = 5000

            // 1. SELECT Cerca AID
            val aid = CercaHceState.CERCA_AID
            val selectCmd = byteArrayOf(
                0x00, 0xA4.toByte(), 0x04, 0x00, aid.size.toByte()
            ) + aid + byteArrayOf(0x00)

            val selectResp = isoDep.transceive(selectCmd)
            if (!isSuccess(selectResp) || selectResp.size < 4) {
                reportReaderError("El otro teléfono no está listo para recibir pagos Cerca.")
                return
            }

            val totalLength = ((selectResp[0].toInt() and 0xFF) shl 8) or
                (selectResp[1].toInt() and 0xFF)
            if (totalLength <= 0 || totalLength > 8192) {
                reportReaderError("No se pudo leer un pago Cerca válido.")
                return
            }

            // 2. Read payload: consume any inline bytes piggybacked in SELECT first
            val buffer = ByteArrayOutputStream()
            var offset = 0
            val inlineLen = selectResp.size - 4
            if (inlineLen > 0) {
                val take = minOf(inlineLen, totalLength)
                buffer.write(selectResp, 2, take)
                offset = take
            }
            while (offset < totalLength) {
                val readCmd = byteArrayOf(
                    0x80.toByte(),
                    0xB0.toByte(),
                    ((offset shr 8) and 0xFF).toByte(),
                    (offset and 0xFF).toByte(),
                    0x00
                )
                val chunkResp = isoDep.transceive(readCmd)
                if (!isSuccess(chunkResp) || chunkResp.size <= 2) {
                    reportReaderError("Se interrumpió la lectura NFC. Acerca los teléfonos e inténtalo otra vez.")
                    return
                }
                val dataLen = chunkResp.size - 2
                buffer.write(chunkResp, 0, dataLen)
                offset += dataLen
            }

            // 3. Send ACK so payer phone knows payment was delivered
            val ackCmd = byteArrayOf(0x80.toByte(), 0xC0.toByte(), 0x00, 0x00)
            isoDep.transceive(ackCmd)

            val jsonPayload = String(buffer.toByteArray(), StandardCharsets.UTF_8)
            mainHandler.post {
                methodChannel?.invokeMethod("onTokenReceived", jsonPayload)
            }
        } catch (_: Exception) {
            reportReaderError("No se completó la lectura NFC. Acerca los teléfonos e inténtalo otra vez.")
        } finally {
            try {
                isoDep.close()
            } catch (_: Exception) {
            }
        }
    }

    private fun enableReaderMode(): Boolean {
        val adapter = nfcAdapter
        if (adapter == null || !adapter.isEnabled) return false
        val flags = NfcAdapter.FLAG_READER_NFC_A or
            NfcAdapter.FLAG_READER_NFC_B or
            NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
        val extras = Bundle().apply {
            // Keep RF link stable for 300ms during hand movement
            putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 300)
        }
        adapter.enableReaderMode(this, this, flags, extras)
        return true
    }

    private fun reportReaderError(message: String) {
        mainHandler.post {
            methodChannel?.invokeMethod("onNfcReadError", message)
        }
    }

    private fun isSuccess(response: ByteArray): Boolean {
        return response.size >= 2 &&
            response[response.size - 2] == 0x90.toByte() &&
            response[response.size - 1] == 0x00.toByte()
    }

    private fun launchGallery(requestCode: Int) {
        try {
            val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
                type = "image/*"
                addCategory(Intent.CATEGORY_OPENABLE)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(Intent.createChooser(intent, "Seleccionar imagen"), requestCode)
        } catch (e: Exception) {
            finishMediaError("GALLERY_ERROR", e.message ?: "No se pudo abrir la galería")
        }
    }

    private fun launchCameraWithPermission(requestCode: Int) {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
            != PackageManager.PERMISSION_GRANTED
        ) {
            pendingCameraAction = requestCode
            ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.CAMERA), reqCameraPerm)
            return
        }
        launchCamera(requestCode)
    }

    private fun launchCamera(requestCode: Int) {
        try {
            val file = File(cacheDir, "cerca_capture_${System.currentTimeMillis()}.jpg")
            tempPhotoFile = file
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            tempPhotoUri = uri
            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, requestCode)
        } catch (e: Exception) {
            finishMediaError("CAMERA_ERROR", e.message ?: "No se pudo abrir la cámara")
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == reqCameraPerm) {
            val action = pendingCameraAction
            pendingCameraAction = 0
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                launchCamera(action)
            } else {
                finishMediaError("CAMERA_DENIED", "Permiso de cámara denegado")
            }
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val isMediaReq = requestCode in listOf(
            reqPickAvatarGallery, reqPickAvatarCamera, reqScanIdCamera, reqScanIdGallery
        )
        if (!isMediaReq) return

        if (resultCode != Activity.RESULT_OK) {
            finishMediaSuccess(null)
            return
        }

        val uri: Uri? = when (requestCode) {
            reqPickAvatarCamera, reqScanIdCamera -> tempPhotoUri
            else -> data?.data
        }
        if (uri == null) {
            finishMediaError("NO_IMAGE", "No se recibió ninguna imagen")
            return
        }

        when (requestCode) {
            reqPickAvatarGallery, reqPickAvatarCamera -> processProfilePhoto(uri)
            reqScanIdCamera, reqScanIdGallery -> processIdCardOcr(uri)
        }
    }

    private fun processProfilePhoto(uri: Uri) {
        try {
            val stream = contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("No se pudo leer la imagen")
            val original = BitmapFactory.decodeStream(stream)
            stream.close()
            if (original == null) {
                finishMediaError("DECODE_ERROR", "Formato de imagen no válido")
                return
            }

            // Center-crop square and scale to 320x320
            val side = minOf(original.width, original.height)
            val x = (original.width - side) / 2
            val y = (original.height - side) / 2
            val square = Bitmap.createBitmap(original, x, y, side, side)
            val scaled = Bitmap.createScaledBitmap(square, 320, 320, true)

            val out = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.JPEG, 78, out)
            val b64 = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)

            if (square != original) square.recycle()
            if (scaled != square) scaled.recycle()
            original.recycle()
            tempPhotoFile?.delete()

            finishMediaSuccess(b64)
        } catch (e: Exception) {
            finishMediaError("PHOTO_ERROR", e.message ?: "Error procesando foto")
        }
    }

    private fun processIdCardOcr(uri: Uri) {
        try {
            val image = InputImage.fromFilePath(this, uri)
            val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
            recognizer.process(image)
                .addOnSuccessListener { visionText ->
                    val raw = visionText.text
                    val parsed = parseVenezuelanId(raw)
                    tempPhotoFile?.delete()
                    finishMediaSuccess(
                        mapOf(
                            "rawText" to raw,
                            "cedulaPrefix" to parsed["prefix"],
                            "cedulaNumber" to parsed["number"],
                            "fullName" to parsed["fullName"]
                        )
                    )
                }
                .addOnFailureListener { e ->
                    tempPhotoFile?.delete()
                    finishMediaError("OCR_ERROR", e.message ?: "No se pudo leer la cédula")
                }
        } catch (e: Exception) {
            finishMediaError("OCR_ERROR", e.message ?: "Error preparando imagen para OCR")
        }
    }

    private fun parseVenezuelanId(rawText: String): Map<String, String> {
        val upper = rawText.uppercase()
        var prefix = "V"
        var number = ""

        // Match V 25.123.456 / V-25123456 / E 81.234.567
        val veRegex = Regex("""\b([VE])\s*[-:.]?\s*(\d{1,2}[.,\s]?\d{3}[.,\s]?\d{3}|\d{6,9})\b""")
        val veMatch = veRegex.find(upper)
        if (veMatch != null) {
            prefix = veMatch.groupValues[1]
            number = veMatch.groupValues[2].replace(Regex("""[^\d]"""), "")
        } else {
            val digitsRegex = Regex("""\b(\d{1,2}\.\d{3}\.\d{3}|\d{7,9})\b""")
            val dMatch = digitsRegex.find(upper)
            if (dMatch != null) {
                number = dMatch.groupValues[1].replace(Regex("""[^\d]"""), "")
            }
        }

        val lines = rawText.lines().map { it.trim() }.filter { it.isNotEmpty() }
        var nombres = ""
        var apellidos = ""

        for (i in lines.indices) {
            val lineUp = lines[i].uppercase()
            if (lineUp.contains("APELLIDO")) {
                val inlineVal = lines[i].replace(Regex("""(?i)APELLIDOS?\s*:?"""), "").trim()
                apellidos = if (inlineVal.length >= 2) inlineVal else lines.getOrNull(i + 1) ?: ""
            } else if (lineUp.contains("NOMBRE")) {
                val inlineVal = lines[i].replace(Regex("""(?i)NOMBRES?\s*:?"""), "").trim()
                nombres = if (inlineVal.length >= 2) inlineVal else lines.getOrNull(i + 1) ?: ""
            }
        }

        val rawFull = listOf(nombres, apellidos)
            .map { it.replace(Regex("""[^A-Za-zÁÉÍÓÚÑáéíóúñ\s]"""), "").trim() }
            .filter { it.length >= 2 }
            .joinToString(" ")

        val formattedName = rawFull
            .split(Regex("""\s+"""))
            .filter { it.isNotEmpty() }
            .joinToString(" ") { w ->
                w.lowercase().replaceFirstChar { it.uppercase() }
            }

        return mapOf(
            "prefix" to prefix,
            "number" to number,
            "fullName" to formattedName
        )
    }

    private fun finishMediaSuccess(value: Any?) {
        val res = pendingMediaResult
        pendingMediaResult = null
        mainHandler.post { res?.success(value) }
    }

    private fun finishMediaError(code: String, message: String) {
        val res = pendingMediaResult
        pendingMediaResult = null
        mainHandler.post { res?.error(code, message, null) }
    }

    override fun onPause() {
        nfcAdapter?.disableReaderMode(this)
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (readerModeRequested) {
            enableReaderMode()
        }
    }
}
