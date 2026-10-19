package com.familymesh.family_mesh.kiosk

import android.app.admin.DeviceAdminReceiver

/**
 * Receptor de administración de dispositivo. Si la app se configura como Device Owner
 * (una vez, con el móvil recién restablecido):
 *   adb shell dpm set-device-owner com.familymesh.family_mesh/.kiosk.KioskAdminReceiver
 * el Modo Kiosco bloquea por completo el teléfono (sin botón de inicio ni recientes).
 */
class KioskAdminReceiver : DeviceAdminReceiver()
