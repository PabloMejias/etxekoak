package com.familymesh.family_mesh.sms

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.SmsManager
import android.util.Log
import androidx.core.content.ContextCompat
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Envío de SMS mediante SmsManager con confirmación real del módem.
 *
 * Antes se devolvía "éxito" en cuanto el SMS entraba en la cola del sistema, sin
 * saber si llegaba a salir (sin cobertura, sin saldo...). Ahora se espera al
 * `sentIntent` de cada parte y se informa de:
 * - success = true  -> todas las partes salieron
 * - success = false, uncertain = false -> no salió ninguna parte (es seguro reintentar)
 * - success = false, uncertain = true  -> no se sabe o salió solo una parte (NO reintentar)
 */
class SmsSender(private val context: Context) {

    companion object {
        private const val TAG = "FamilyMesh:SmsSender"
        private const val CONFIRMATION_TIMEOUT_MS = 60_000L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val requestCodes = AtomicInteger(1000)

    fun sendSms(phoneNumber: String, messageText: String, callback: (Map<String, Any>) -> Unit) {
        val cleanPhone = phoneNumber.trim()
        if (cleanPhone.isEmpty()) {
            callback(mapOf("success" to false, "error" to "El número de teléfono está vacío"))
            return
        }
        if (messageText.isEmpty()) {
            callback(mapOf("success" to false, "error" to "El texto del mensaje está vacío"))
            return
        }

        val smsManager = getSmsManager()
        val parts = smsManager.divideMessage(messageText)
        trackSend(parts.size, callback) { sentIntents ->
            Log.i(TAG, "Enviando SMS a $cleanPhone (${parts.size} partes)")
            if (parts.size > 1) {
                smsManager.sendMultipartTextMessage(cleanPhone, null, parts, ArrayList(sentIntents), null)
            } else {
                smsManager.sendTextMessage(cleanPhone, null, messageText, sentIntents.first(), null)
            }
        }
    }

    /** SMS binario a un puerto de aplicación (WMA), para el applet J2ME (Nivel 2). */
    fun sendDataSms(phoneNumber: String, data: ByteArray, port: Int, callback: (Map<String, Any>) -> Unit) {
        val cleanPhone = phoneNumber.trim()
        if (cleanPhone.isEmpty() || data.isEmpty() || data.size > 133) {
            callback(mapOf("success" to false, "error" to "Número vacío o datos fuera de rango (1-133 bytes)"))
            return
        }
        val smsManager = getSmsManager()
        trackSend(1, callback) { sentIntents ->
            smsManager.sendDataMessage(cleanPhone, null, port.toShort(), data, sentIntents.first(), null)
        }
    }

    private fun trackSend(
        partsCount: Int,
        callback: (Map<String, Any>) -> Unit,
        send: (List<PendingIntent>) -> Unit
    ) {
        val action = "${context.packageName}.SMS_SENT.${UUID.randomUUID()}"
        val remaining = AtomicInteger(partsCount)
        val okParts = AtomicInteger(0)
        val done = AtomicBoolean(false)
        var lastError: String? = null

        lateinit var receiver: BroadcastReceiver
        lateinit var timeout: Runnable

        fun finish(result: Map<String, Any>) {
            if (!done.compareAndSet(false, true)) return
            mainHandler.removeCallbacks(timeout)
            try {
                context.unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
            callback(result)
        }

        receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (resultCode == Activity.RESULT_OK) {
                    okParts.incrementAndGet()
                } else {
                    lastError = describeError(resultCode)
                }
                if (remaining.decrementAndGet() == 0) {
                    val sent = okParts.get()
                    finish(
                        when {
                            sent == partsCount -> mapOf("success" to true, "partsCount" to partsCount)
                            sent == 0 -> mapOf("success" to false, "partsCount" to partsCount, "error" to (lastError ?: "Error"))
                            else -> mapOf(
                                "success" to false,
                                "uncertain" to true,
                                "partsCount" to partsCount,
                                "error" to "Solo se enviaron $sent de $partsCount partes: ${lastError ?: ""}"
                            )
                        }
                    )
                }
            }
        }
        timeout = Runnable {
            finish(
                mapOf(
                    "success" to false,
                    "uncertain" to true,
                    "partsCount" to partsCount,
                    "error" to "El módem no confirmó el envío a tiempo"
                )
            )
        }

        ContextCompat.registerReceiver(context, receiver, IntentFilter(action), ContextCompat.RECEIVER_NOT_EXPORTED)
        val flags = PendingIntent.FLAG_ONE_SHOT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        val sentIntents = (0 until partsCount).map {
            PendingIntent.getBroadcast(
                context,
                requestCodes.incrementAndGet(),
                Intent(action).setPackage(context.packageName),
                flags
            )
        }
        mainHandler.postDelayed(timeout, CONFIRMATION_TIMEOUT_MS)

        try {
            send(sentIntents)
        } catch (e: Exception) {
            Log.e(TAG, "Error enviando SMS: ${e.message}", e)
            finish(mapOf("success" to false, "error" to (e.message ?: "Error desconocido al enviar SMS")))
        }
    }

    private fun describeError(code: Int): String = when (code) {
        SmsManager.RESULT_ERROR_NO_SERVICE -> "Sin cobertura"
        SmsManager.RESULT_ERROR_RADIO_OFF -> "Radio apagada (modo avión)"
        SmsManager.RESULT_ERROR_NULL_PDU -> "PDU nula"
        SmsManager.RESULT_ERROR_GENERIC_FAILURE -> "Fallo genérico (¿sin saldo o SIM bloqueada?)"
        else -> "Error del módem ($code)"
    }

    @Suppress("DEPRECATION")
    private fun getSmsManager(): SmsManager {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(SmsManager::class.java) ?: SmsManager.getDefault()
        } else {
            SmsManager.getDefault()
        }
    }
}
