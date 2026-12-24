package com.docpocket.medocs.docpocket_medocs

import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.IsoDep
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets

class MainActivity : FlutterActivity() {
    companion object {
        private const val METHOD_CHANNEL = "com.docpocket.medocs/nfc"
        private const val EVENT_CHANNEL = "com.docpocket.medocs/nfc_events"

        // AID partagé avec LaboPocket Pro (F0 + "LABOPKT")
        private val LABO_AID = byteArrayOf(
            0xF0.toByte(), 0x4C, 0x41, 0x42, 0x4F, 0x50, 0x4B, 0x54
        )
    }

    private var multicastLock: WifiManager.MulticastLock? = null
    private var eventSink: EventChannel.EventSink? = null
    private var readerModeActive = false
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        acquireMulticastLock()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            }
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            val adapter = NfcAdapter.getDefaultAdapter(this)
            when (call.method) {
                "isNfcSupported" -> result.success(adapter != null)
                "isNfcEnabled" -> result.success(adapter != null && adapter.isEnabled)
                "openNfcSettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_NFC_SETTINGS))
                    } catch (_: Exception) {
                        try {
                            startActivity(Intent(Settings.ACTION_WIRELESS_SETTINGS))
                        } catch (_: Exception) {}
                    }
                    result.success(true)
                }
                "startReaderMode" -> {
                    if (adapter == null) {
                        result.error("UNSUPPORTED", "Puce NFC absente sur cet appareil.", null)
                        return@setMethodCallHandler
                    }
                    if (!adapter.isEnabled) {
                        result.error("DISABLED", "Le NFC est désactivé dans les réglages.", null)
                        return@setMethodCallHandler
                    }
                    enableNfcReader(adapter)
                    result.success(true)
                }
                "stopReaderMode" -> {
                    disableNfcReader(adapter)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun enableNfcReader(adapter: NfcAdapter) {
        readerModeActive = true
        val flags = NfcAdapter.FLAG_READER_NFC_A or
            NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
        adapter.enableReaderMode(this, { tag -> handleTagDiscovered(tag) }, flags, null)
    }

    private fun disableNfcReader(adapter: NfcAdapter?) {
        readerModeActive = false
        try {
            adapter?.disableReaderMode(this)
        } catch (_: Exception) {}
    }

    override fun onResume() {
        super.onResume()
        acquireMulticastLock()
        if (readerModeActive) {
            NfcAdapter.getDefaultAdapter(this)?.let { enableNfcReader(it) }
        }
    }

    override fun onPause() {
        super.onPause()
        try {
            NfcAdapter.getDefaultAdapter(this)?.disableReaderMode(this)
        } catch (_: Exception) {}
    }

    override fun onDestroy() {
        releaseMulticastLock()
        super.onDestroy()
    }

    private fun acquireMulticastLock() {
        try {
            if (multicastLock == null) {
                val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                multicastLock = wifiManager?.createMulticastLock("docpocket_wifi_sync")?.apply {
                    setReferenceCounted(false)
                }
            }
            if (multicastLock?.isHeld == false) {
                multicastLock?.acquire()
            }
        } catch (_: Throwable) {
            // Ignorer sur appareils sans Wi-Fi actif
        }
    }

    private fun releaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Throwable) {
        }
    }

    private fun isSuccessSw(res: ByteArray): Boolean {
        return res.size >= 2 &&
            res[res.size - 2] == 0x90.toByte() &&
            res[res.size - 1] == 0x00.toByte()
    }

    private fun handleTagDiscovered(tag: Tag) {
        val isoDep = IsoDep.get(tag) ?: return
        try {
            isoDep.timeout = 5000
            isoDep.connect()

            // 1. SELECT AID LaboPocket Pro
            val selectCmd = byteArrayOf(
                0x00, 0xA4.toByte(), 0x04, 0x00, LABO_AID.size.toByte()
            ) + LABO_AID + byteArrayOf(0x00)
            val selectRes = isoDep.transceive(selectCmd)
            if (!isSuccessSw(selectRes) || selectRes.size < 6) {
                emitEvent(mapOf("type" to "error", "message" to "Aucune remise active détectée sur l'appareil LaboPocket Pro."))
                return
            }

            val totalLen = ((selectRes[0].toInt() and 0xFF) shl 24) or
                ((selectRes[1].toInt() and 0xFF) shl 16) or
                ((selectRes[2].toInt() and 0xFF) shl 8) or
                (selectRes[3].toInt() and 0xFF)

            if (totalLen <= 0 || totalLen > 131072) {
                emitEvent(mapOf("type" to "error", "message" to "Taille de remise NFC invalide ($totalLen)."))
                return
            }

            // 2. GET CHUNKS (200 octets max par trame APDU)
            val buffer = ByteArrayOutputStream(totalLen)
            var chunkIdx = 0
            while (buffer.size() < totalLen && chunkIdx < 1024) {
                val p1 = ((chunkIdx shr 8) and 0xFF).toByte()
                val p2 = (chunkIdx and 0xFF).toByte()
                val readCmd = byteArrayOf(0x80.toByte(), 0xB0.toByte(), p1, p2, 0x00)
                val chunkRes = isoDep.transceive(readCmd)
                if (!isSuccessSw(chunkRes)) {
                    emitEvent(mapOf("type" to "error", "message" to "Transfert NFC interrompu — gardez les téléphones rapprochés."))
                    return
                }
                val dataLen = chunkRes.size - 2
                if (dataLen <= 0) break
                buffer.write(chunkRes, 0, dataLen)
                chunkIdx++
            }

            val rawBytes = buffer.toByteArray()
            if (rawBytes.size < totalLen) {
                emitEvent(mapOf("type" to "error", "message" to "Réception NFC incomplète."))
                return
            }

            // 3. ACK de confirmation vers LaboPocket Pro
            try {
                isoDep.transceive(byteArrayOf(0x80.toByte(), 0xAC.toByte(), 0x00, 0x00, 0x00))
            } catch (_: Exception) {}

            val payloadStr = String(rawBytes, 0, totalLen, StandardCharsets.UTF_8)
            emitEvent(mapOf("type" to "payload", "data" to payloadStr))
        } catch (e: Exception) {
            emitEvent(mapOf("type" to "error", "message" to "Erreur NFC : ${e.message ?: "Connexion perdue"}"))
        } finally {
            try {
                isoDep.close()
            } catch (_: Exception) {}
        }
    }

    private fun emitEvent(event: Map<String, Any>) {
        mainHandler.post {
            eventSink?.success(event)
        }
    }
}
