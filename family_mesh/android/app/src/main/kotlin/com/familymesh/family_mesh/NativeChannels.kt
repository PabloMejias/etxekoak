package com.familymesh.family_mesh

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.content.ContextCompat
import com.familymesh.family_mesh.bluetooth.BluetoothProvisioner
import com.familymesh.family_mesh.kiosk.KioskController
import com.familymesh.family_mesh.service.HubForegroundService
import com.familymesh.family_mesh.sms.SmsSender
import com.familymesh.family_mesh.sms.SmsStreamHandler
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

/**
 * Registro de los canales nativos (MethodChannel "com.familymesh/native" y
 * EventChannel de SMS) sobre el motor compartido. No depende de la Activity,
 * así que funciona también cuando el Hub corre solo desde el servicio 24/7.
 */
object NativeChannels {
    const val METHOD_CHANNEL = "com.familymesh/native"
    const val SMS_EVENT_CHANNEL = "com.familymesh/sms_events"

    /** Activity visible, necesaria solo para el Modo Kiosco y algunos ajustes. */
    @Volatile
    var currentActivity: WeakReference<Activity>? = null

    // Las operaciones Bluetooth bloquean (sockets RFCOMM, SDP): nunca en el hilo principal
    private val bluetoothExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun register(engine: FlutterEngine, context: Context) {
        val appContext = context.applicationContext
        val smsSender = SmsSender(appContext)
        val bluetoothProvisioner = BluetoothProvisioner(appContext)
        val kiosk = KioskController(appContext)

        SmsStreamHandler.init(appContext)
        EventChannel(engine.dartExecutor.binaryMessenger, SMS_EVENT_CHANNEL)
            .setStreamHandler(SmsStreamHandler)

        MethodChannel(engine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                fun runInBackground(block: () -> Any?) {
                    bluetoothExecutor.execute {
                        val value = try {
                            block()
                        } catch (e: Exception) {
                            mapOf("success" to false, "error" to (e.message ?: e.toString()))
                        }
                        mainHandler.post { result.success(value) }
                    }
                }

                when (call.method) {
                    "sendSms" -> {
                        val phoneNumber = call.argument<String>("phoneNumber")
                        val messageText = call.argument<String>("messageText")
                        if (phoneNumber == null || messageText == null) {
                            result.error("INVALID_ARGUMENTS", "phoneNumber y messageText son requeridos", null)
                            return@setMethodCallHandler
                        }
                        // Responde cuando el módem confirma el envío (sentIntent)
                        smsSender.sendSms(phoneNumber, messageText) { res -> result.success(res) }
                    }

                    "sendDataSms" -> {
                        val phoneNumber = call.argument<String>("phoneNumber")
                        val data = call.argument<ByteArray>("data")
                        val port = call.argument<Int>("port") ?: 50000
                        if (phoneNumber == null || data == null) {
                            result.error("INVALID_ARGUMENTS", "phoneNumber y data son requeridos", null)
                            return@setMethodCallHandler
                        }
                        smsSender.sendDataSms(phoneNumber, data, port) { res -> result.success(res) }
                    }

                    "drainPendingSms" -> result.success(SmsStreamHandler.drainPending())

                    "startHomeHubService" -> {
                        HubForegroundService.setHubModeEnabled(appContext, true)
                        val intent = Intent(appContext, HubForegroundService::class.java).apply {
                            action = HubForegroundService.ACTION_START
                        }
                        ContextCompat.startForegroundService(appContext, intent)
                        result.success(true)
                    }

                    "stopHomeHubService" -> {
                        HubForegroundService.setHubModeEnabled(appContext, false)
                        val intent = Intent(appContext, HubForegroundService::class.java).apply {
                            action = HubForegroundService.ACTION_STOP
                        }
                        appContext.startService(intent)
                        result.success(true)
                    }

                    "isHomeHubServiceRunning" -> result.success(HubForegroundService.isRunning)

                    "isHubModeEnabled" -> result.success(HubForegroundService.isHubModeEnabled(appContext))

                    "requestIgnoreBatteryOptimizations" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                data = Uri.parse("package:${appContext.packageName}")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            try {
                                (currentActivity?.get() ?: appContext).startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("BATTERY_OPT_ERROR", e.message, null)
                            }
                        } else {
                            result.success(true)
                        }
                    }

                    "isIgnoringBatteryOptimizations" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            val pm = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
                            result.success(pm.isIgnoringBatteryOptimizations(appContext.packageName))
                        } else {
                            result.success(true)
                        }
                    }

                    "hasSmsCapability" -> {
                        result.success(appContext.packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY))
                    }

                    // Modo Kiosco (launcher bloqueado para el Android reciclado del niño)
                    "enableKioskMode" -> result.success(kiosk.enable(currentActivity?.get()))
                    "disableKioskMode" -> result.success(kiosk.disable(currentActivity?.get()))
                    "isDeviceOwner" -> result.success(kiosk.isDeviceOwner())

                    // Bluetooth Clásico y aprovisionamiento (Fase 4)
                    "isBluetoothSupported" -> result.success(bluetoothProvisioner.isBluetoothSupported())
                    "isBluetoothEnabled" -> result.success(bluetoothProvisioner.isBluetoothEnabled())
                    "startBluetoothDiscovery" -> result.success(bluetoothProvisioner.startDiscovery())
                    "stopBluetoothDiscovery" -> result.success(bluetoothProvisioner.stopDiscovery())
                    "getDiscoveredBluetoothDevices" -> result.success(bluetoothProvisioner.getDiscoveredDevices())

                    "inspectBluetoothDeviceCapabilities" -> {
                        val macAddress = call.argument<String>("macAddress")
                        if (macAddress == null) {
                            result.error("INVALID_ARGS", "macAddress es requerido", null)
                            return@setMethodCallHandler
                        }
                        runInBackground { bluetoothProvisioner.inspectDeviceCapabilities(macAddress) }
                    }

                    "injectContactsViaObex" -> {
                        val macAddress = call.argument<String>("macAddress")
                        if (macAddress == null) {
                            result.error("INVALID_ARGS", "macAddress es requerido", null)
                            return@setMethodCallHandler
                        }
                        val vcardVersion = call.argument<String>("vcardVersion") ?: "2.1"
                        val useCrlf = call.argument<Boolean>("useCrlf") ?: true
                        val encoding = call.argument<String>("encoding") ?: "ISO-8859-1"
                        val contacts = call.argument<List<Map<String, String>>>("contacts") ?: emptyList()
                        runInBackground {
                            bluetoothProvisioner.injectContactsViaObex(
                                macAddress = macAddress,
                                vcardVersion = vcardVersion,
                                useCrlf = useCrlf,
                                encoding = encoding,
                                contacts = contacts
                            )
                        }
                    }

                    "injectContactsViaAt" -> {
                        val macAddress = call.argument<String>("macAddress")
                        if (macAddress == null) {
                            result.error("INVALID_ARGS", "macAddress es requerido", null)
                            return@setMethodCallHandler
                        }
                        val contacts = call.argument<List<Map<String, String>>>("contacts") ?: emptyList()
                        runInBackground { bluetoothProvisioner.injectContactsViaAt(macAddress, contacts) }
                    }

                    else -> result.notImplemented()
                }
            }
    }
}
