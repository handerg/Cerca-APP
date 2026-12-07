package com.example.cerca_app

import android.content.pm.PackageManager
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.IsoDep
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets

class MainActivity : FlutterFragmentActivity(), NfcAdapter.ReaderCallback {
    private val channelName = "cerca/nfc_hce"
    private var methodChannel: MethodChannel? = null
    private var nfcAdapter: NfcAdapter? = null
    private var readerModeRequested = false
    private val mainHandler = Handler(Looper.getMainLooper())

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
            isoDep.timeout = 4000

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

            // 2. Read payload in chunks
            val buffer = ByteArrayOutputStream()
            var offset = 0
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
        adapter.enableReaderMode(this, this, flags, null)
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
