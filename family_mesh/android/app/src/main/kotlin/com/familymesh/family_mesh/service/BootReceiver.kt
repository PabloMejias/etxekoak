package com.familymesh.family_mesh.service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.core.content.ContextCompat

/**
 * Rearranca el Home Hub tras un reinicio, un apagón o una actualización de la app,
 * si el usuario lo tenía activado.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) return

        if (!HubForegroundService.isHubModeEnabled(context)) return

        Log.i("FamilyMesh:Boot", "Rearrancando Home Hub tras $action")
        val start = Intent(context, HubForegroundService::class.java).apply {
            this.action = HubForegroundService.ACTION_START
        }
        try {
            ContextCompat.startForegroundService(context, start)
        } catch (e: Exception) {
            Log.e("FamilyMesh:Boot", "No se pudo rearrancar el Hub: ${e.message}", e)
        }
    }
}
