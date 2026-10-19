package com.familymesh.family_mesh.sms

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Telephony
import android.telephony.SmsMessage
import android.util.Log

/**
 * BroadcastReceiver que intercepta SMS entrantes del sistema telefónico
 * y los despacha al EventChannel de Flutter en tiempo real.
 */
class SmsReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "FamilyMesh:SmsReceiver"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) {
            return
        }

        try {
            val messages: Array<SmsMessage>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.KITKAT) {
                Telephony.Sms.Intents.getMessagesFromIntent(intent)
            } else {
                extractMessagesLegacy(intent)
            }

            if (messages.isNullOrEmpty()) {
                Log.w(TAG, "No se pudieron extraer mensajes del intent SMS_RECEIVED")
                return
            }

            // Agrupar partes de mensajes multipart por número remitente
            val sender = messages[0].displayOriginatingAddress ?: messages[0].originatingAddress ?: "Desconocido"
            val timestamp = messages[0].timestampMillis

            val bodyBuilder = StringBuilder()
            for (sms in messages) {
                sms.displayMessageBody?.let { bodyBuilder.append(it) }
                    ?: sms.messageBody?.let { bodyBuilder.append(it) }
            }

            val fullBody = bodyBuilder.toString()
            // No se registra el contenido en el log del sistema (privacidad)
            Log.i(TAG, "SMS interceptado (${messages.size} partes)")

            // Transmitir al flujo reactivo de Flutter (o a la cola persistente)
            SmsStreamHandler.onSmsReceived(
                context = context,
                sender = sender,
                body = fullBody,
                timestamp = timestamp
            )
        } catch (e: Exception) {
            Log.e(TAG, "Error procesando SMS entrante: ${e.message}", e)
        }
    }

    @Suppress("DEPRECATION")
    private fun extractMessagesLegacy(intent: Intent): Array<SmsMessage>? {
        val bundle = intent.extras ?: return null
        val pdus = bundle.get("pdus") as? Array<*> ?: return null
        val format = bundle.getString("format")

        val result = mutableListOf<SmsMessage>()
        for (pdu in pdus) {
            val pduBytes = pdu as? ByteArray ?: continue
            val msg = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && format != null) {
                SmsMessage.createFromPdu(pduBytes, format)
            } else {
                SmsMessage.createFromPdu(pduBytes)
            }
            if (msg != null) {
                result.add(msg)
            }
        }
        return if (result.isNotEmpty()) result.toTypedArray() else null
    }
}
