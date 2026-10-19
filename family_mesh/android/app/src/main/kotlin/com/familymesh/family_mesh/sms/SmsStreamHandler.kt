package com.familymesh.family_mesh.sms

import android.content.Context
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import org.json.JSONArray
import org.json.JSONObject

/**
 * Gestor de flujo de eventos para transmitir SMS entrantes hacia Flutter.
 *
 * Si no hay nadie escuchando en Dart (app cerrada, motor arrancando tras un
 * reinicio...), el SMS se guarda en una cola persistente y Flutter la recoge con
 * `drainPendingSms` al arrancar. Antes estos SMS se perdían sin dejar rastro.
 */
object SmsStreamHandler : EventChannel.StreamHandler {
    private const val PREFS = "familymesh_native"
    private const val KEY_PENDING = "pending_sms"
    private const val MAX_PENDING = 500

    private var eventSink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var prefs: SharedPreferences? = null

    fun init(context: Context) {
        if (prefs == null) {
            prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    /**
     * Notifica a la capa de Flutter sobre un nuevo SMS recibido
     */
    fun onSmsReceived(context: Context, sender: String, body: String, timestamp: Long) {
        init(context)
        mainHandler.post {
            val sink = eventSink
            if (sink != null) {
                sink.success(mapOf("sender" to sender, "body" to body, "timestamp" to timestamp))
            } else {
                enqueue(sender, body, timestamp)
            }
        }
    }

    @Synchronized
    private fun enqueue(sender: String, body: String, timestamp: Long) {
        val p = prefs ?: return
        val list = JSONArray(p.getString(KEY_PENDING, "[]"))
        list.put(JSONObject().put("sender", sender).put("body", body).put("timestamp", timestamp))
        // Evitar crecimiento ilimitado: se descartan los más antiguos
        val trimmed = JSONArray()
        val start = maxOf(0, list.length() - MAX_PENDING)
        for (i in start until list.length()) trimmed.put(list.get(i))
        p.edit().putString(KEY_PENDING, trimmed.toString()).apply()
    }

    @Synchronized
    fun drainPending(): List<Map<String, Any>> {
        val p = prefs ?: return emptyList()
        val list = JSONArray(p.getString(KEY_PENDING, "[]"))
        p.edit().remove(KEY_PENDING).apply()
        return (0 until list.length()).map { i ->
            val o = list.getJSONObject(i)
            mapOf(
                "sender" to o.optString("sender"),
                "body" to o.optString("body"),
                "timestamp" to o.optLong("timestamp")
            )
        }
    }
}
