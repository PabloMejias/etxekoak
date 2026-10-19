package com.familymesh.family_mesh.kiosk

import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.util.Log

/**
 * Modo Kiosco real para el Android reciclado del niño:
 * 1. Activa un alias de la Activity con categoría HOME para que la app sea el launcher.
 * 2. Fija la pantalla con Lock Task. Como Device Owner el bloqueo es total; sin serlo,
 *    Android lo trata como "fijar pantalla" y muestra un aviso al usuario.
 */
class KioskController(private val context: Context) {

    companion object {
        private const val TAG = "FamilyMesh:Kiosk"
        private const val HOME_ALIAS = "com.familymesh.family_mesh.KioskHomeAlias"
    }

    private val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
    private val admin = ComponentName(context, KioskAdminReceiver::class.java)

    fun isDeviceOwner(): Boolean = dpm.isDeviceOwnerApp(context.packageName)

    fun enable(activity: Activity?): Boolean {
        return try {
            setHomeAliasEnabled(true)
            if (isDeviceOwner()) {
                dpm.setLockTaskPackages(admin, arrayOf(context.packageName))
            }
            activity?.startLockTask()
            activity != null
        } catch (e: Exception) {
            Log.e(TAG, "No se pudo activar el Modo Kiosco: ${e.message}", e)
            false
        }
    }

    fun disable(activity: Activity?): Boolean {
        return try {
            activity?.stopLockTask()
            setHomeAliasEnabled(false)
            true
        } catch (e: Exception) {
            Log.e(TAG, "No se pudo desactivar el Modo Kiosco: ${e.message}", e)
            false
        }
    }

    private fun setHomeAliasEnabled(enabled: Boolean) {
        context.packageManager.setComponentEnabledSetting(
            ComponentName(context.packageName, HOME_ALIAS),
            if (enabled) PackageManager.COMPONENT_ENABLED_STATE_ENABLED
            else PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
            PackageManager.DONT_KILL_APP
        )
    }
}
