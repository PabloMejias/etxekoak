package com.familymesh.family_mesh.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import com.familymesh.family_mesh.EngineHolder
import com.familymesh.family_mesh.MainActivity

/**
 * Servicio en primer plano (Foreground Service) diseñado para el "Home Hub" (Nodo Central de Casa).
 * - Mantiene vivo el motor Flutter compartido ([EngineHolder]) donde corre el servidor del Hub,
 *   aunque se cierre la pantalla de la app.
 * - Mantiene la CPU despierta (PartialWakeLock) y el Wi-Fi activo (WifiLock).
 * - Tipo `specialUse`: `dataSync` está limitado a 6 h cada 24 h desde Android 15.
 * - Se vuelve a arrancar solo tras reiniciar el teléfono ([BootReceiver]).
 */
class HubForegroundService : Service() {

    companion object {
        private const val TAG = "FamilyMesh:HubService"
        const val CHANNEL_ID = "family_mesh_hub_channel"
        const val NOTIFICATION_ID = 42001

        const val ACTION_START = "com.familymesh.action.START_HUB"
        const val ACTION_STOP = "com.familymesh.action.STOP_HUB"

        private const val PREFS = "familymesh_native"
        private const val KEY_HUB_MODE = "hub_mode_enabled"

        @Volatile
        var isRunning: Boolean = false
            private set

        /** Modo Hub activado por el usuario (persistente, se restaura al reiniciar). */
        fun isHubModeEnabled(context: Context): Boolean =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_HUB_MODE, false)

        fun setHubModeEnabled(context: Context, enabled: Boolean) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putBoolean(KEY_HUB_MODE, enabled).apply()
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            Log.i(TAG, "Deteniendo HubForegroundService...")
            stopForegroundService()
            return START_NOT_STICKY
        }

        Log.i(TAG, "Iniciando HubForegroundService en modo 24/7...")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, buildNotification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, buildNotification())
        }
        acquireLocks()
        isRunning = true

        // Arranca (o reutiliza) el motor Flutter: el código Dart del Hub detecta el
        // modo Hub al iniciar y levanta el servidor sin necesidad de abrir la app.
        EngineHolder.getOrCreate(applicationContext)

        return START_STICKY
    }

    private fun acquireLocks() {
        try {
            // 1. Partial WakeLock (evita que la CPU entre en deep sleep)
            val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
            if (wakeLock == null) {
                wakeLock = powerManager.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "FamilyMesh:HubWakeLock"
                ).apply {
                    setReferenceCounted(false)
                }
            }
            if (wakeLock?.isHeld == false) {
                wakeLock?.acquire()
                Log.d(TAG, "WakeLock adquirido con éxito")
            }

            // 2. WifiLock (mantiene la antena Wi-Fi en modo de alto rendimiento)
            val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            if (wifiLock == null) {
                @Suppress("DEPRECATION")
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wifiManager.createWifiLock(mode, "FamilyMesh:HubWifiLock").apply {
                    setReferenceCounted(false)
                }
            }
            if (wifiLock?.isHeld == false) {
                wifiLock?.acquire()
                Log.d(TAG, "WifiLock adquirido con éxito")
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error adquiriendo WakeLock/WifiLock: ${e.message}", e)
        }
    }

    private fun releaseLocks() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
                Log.d(TAG, "WakeLock liberado")
            }
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
                Log.d(TAG, "WifiLock liberado")
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error liberando locks: ${e.message}", e)
        }
    }

    private fun stopForegroundService() {
        releaseLocks()
        isRunning = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "FamilyMesh Home Hub",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Mantiene activo el servidor central y la pasarela SMS 24/7"
                setShowBadge(false)
            }
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        )

        val iconRes = applicationInfo.icon.takeIf { it != 0 } ?: android.R.drawable.ic_dialog_info

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("FamilyMesh Hub Activo")
            .setContentText("Coordinador de mensajes y pasarela SMS en segundo plano")
            .setSmallIcon(iconRes)
            .setOngoing(true)
            .setContentIntent(pendingIntent)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }

    override fun onDestroy() {
        Log.i(TAG, "HubForegroundService destruido")
        releaseLocks()
        isRunning = false
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
