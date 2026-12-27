package com.example.cerca_app

import android.nfc.cardemulation.HostApduService
import android.os.Bundle
import kotlin.math.min

object CercaHceState {
    // AID: F0 + "CERCA" (43 45 52 43 41) + 01
    val CERCA_AID = byteArrayOf(
        0xF0.toByte(), 0x43, 0x45, 0x52, 0x43, 0x41, 0x01
    )

    @Volatile
    var pendingPayload: ByteArray? = null

    @Volatile
    var onPaymentDelivered: (() -> Unit)? = null
}

class CercaHceService : HostApduService() {
    companion object {
        private val SW_OK = byteArrayOf(0x90.toByte(), 0x00)
        private val SW_NOT_FOUND = byteArrayOf(0x6A.toByte(), 0x82.toByte())
        private val SW_UNKNOWN = byteArrayOf(0x6D.toByte(), 0x00)
        private const val CHUNK_SIZE = 245
        private const val INLINE_SELECT_MAX = 240
    }

    override fun processCommandApdu(commandApdu: ByteArray?, extras: Bundle?): ByteArray {
        if (commandApdu == null || commandApdu.size < 4) {
            return SW_UNKNOWN
        }

        val cla = commandApdu[0].toInt() and 0xFF
        val ins = commandApdu[1].toInt() and 0xFF

        // 1. SELECT AID: 00 A4 04 00 <len> <AID>
        // Returns [lenHi, lenLo, ...inline payload up to 240B..., 0x90, 0x00]
        // so small payloads (payment requests ~110B) complete in a single APDU!
        if (cla == 0x00 && ins == 0xA4) {
            val payload = CercaHceState.pendingPayload ?: return SW_NOT_FOUND
            val len = payload.size
            val inlineEnd = min(INLINE_SELECT_MAX, len)
            val inlineChunk = payload.copyOfRange(0, inlineEnd)
            return byteArrayOf(
                ((len shr 8) and 0xFF).toByte(),
                (len and 0xFF).toByte()
            ) + inlineChunk + SW_OK
        }

        // 2. GET CHUNK: 80 B0 <offsetHi> <offsetLo>
        if (cla == 0x80 && ins == 0xB0) {
            val payload = CercaHceState.pendingPayload ?: return SW_NOT_FOUND
            val offset = ((commandApdu[2].toInt() and 0xFF) shl 8) or
                (commandApdu[3].toInt() and 0xFF)
            if (offset >= payload.size) {
                return SW_OK
            }
            val end = min(offset + CHUNK_SIZE, payload.size)
            val chunk = payload.copyOfRange(offset, end)
            return chunk + SW_OK
        }

        // 3. ACK DELIVERY: 80 C0 00 00
        if (cla == 0x80 && ins == 0xC0) {
            CercaHceState.pendingPayload = null
            CercaHceState.onPaymentDelivered?.invoke()
            return SW_OK
        }

        return SW_UNKNOWN
    }

    override fun onDeactivated(reason: Int) {
        // Nothing to clean up; Flutter controls emulation lifecycle
    }
}
