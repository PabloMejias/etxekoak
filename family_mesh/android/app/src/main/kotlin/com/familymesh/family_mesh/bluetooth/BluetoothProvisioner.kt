package com.familymesh.family_mesh.bluetooth

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Parcelable
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.charset.Charset
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Controlador Bluetooth Clásico y BLE para aprovisionamiento de dispositivos
 * Dumbphone/Nokia mediante OBEX (vCard Push) y sockets RFCOMM (Comandos AT).
 *
 * Las funciones de inspección e inyección BLOQUEAN (SDP, sockets RFCOMM): deben
 * llamarse desde un hilo de fondo (ver NativeChannels).
 */
class BluetoothProvisioner(private val context: Context) {

    companion object {
        // UUID estándar para OBEX Object Push Profile (OPP)
        val OBEX_OPP_UUID: UUID = UUID.fromString("00001105-0000-1000-8000-00805f9b34fb")

        // UUID estándar para Serial Port Profile (SPP) / Comandos AT
        val SERIAL_PORT_UUID: UUID = UUID.fromString("00001101-0000-1000-8000-00805f9b34fb")

        // Códigos de operación OBEX
        private const val OBEX_CONNECT: Byte = 0x80.toByte()
        private const val OBEX_DISCONNECT: Byte = 0x81.toByte()
        private const val OBEX_PUT: Byte = 0x02.toByte()
        private const val OBEX_PUT_FINAL: Byte = 0x82.toByte()
        private const val OBEX_SUCCESS = 0xA0
        private const val OBEX_CONTINUE = 0x90

        // Cabeceras OBEX
        private const val OBEX_HEADER_NAME: Byte = 0x01.toByte()
        private const val OBEX_HEADER_TYPE: Byte = 0x42.toByte()
        private const val OBEX_HEADER_LENGTH: Byte = 0xC3.toByte()
        private const val OBEX_HEADER_BODY: Byte = 0x48.toByte()
        private const val OBEX_HEADER_END_OF_BODY: Byte = 0x49.toByte()

        private const val OUR_MAX_PACKET = 0x2000 // 8192
        private const val SDP_TIMEOUT_SECONDS = 8L
        private const val AT_TIMEOUT_MS = 3000L
    }

    private val bluetoothManager: BluetoothManager? by lazy {
        context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    }

    private val bluetoothAdapter: BluetoothAdapter? by lazy {
        bluetoothManager?.adapter
    }

    private val discoveredDevices = mutableMapOf<String, BluetoothDevice>()
    private var isReceiverRegistered = false

    private val discoveryReceiver = object : BroadcastReceiver() {
        @SuppressLint("MissingPermission")
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                BluetoothDevice.ACTION_FOUND -> {
                    val device = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
                    }
                    device?.let {
                        discoveredDevices[it.address] = it
                    }
                }
            }
        }
    }

    fun isBluetoothSupported(): Boolean {
        return bluetoothAdapter != null
    }

    @SuppressLint("MissingPermission")
    fun isBluetoothEnabled(): Boolean {
        return bluetoothAdapter?.isEnabled == true
    }

    // -------------------------------------------------------------------------
    // ESCANEO DE DISPOSITIVOS
    // -------------------------------------------------------------------------

    @SuppressLint("MissingPermission")
    fun startDiscovery(): Boolean {
        val adapter = bluetoothAdapter ?: return false
        if (!adapter.isEnabled) return false

        discoveredDevices.clear()

        // Agregar primero los ya emparejados
        adapter.bondedDevices?.forEach {
            discoveredDevices[it.address] = it
        }

        if (!isReceiverRegistered) {
            val filter = IntentFilter().apply {
                addAction(BluetoothDevice.ACTION_FOUND)
                addAction(BluetoothAdapter.ACTION_DISCOVERY_FINISHED)
            }
            ContextCompat.registerReceiver(context, discoveryReceiver, filter, ContextCompat.RECEIVER_EXPORTED)
            isReceiverRegistered = true
        }

        if (adapter.isDiscovering) {
            adapter.cancelDiscovery()
        }

        return adapter.startDiscovery()
    }

    @SuppressLint("MissingPermission")
    fun stopDiscovery(): Boolean {
        val adapter = bluetoothAdapter ?: return false
        if (isReceiverRegistered) {
            try {
                context.unregisterReceiver(discoveryReceiver)
            } catch (ignored: Exception) {}
            isReceiverRegistered = false
        }
        return if (adapter.isDiscovering) adapter.cancelDiscovery() else true
    }

    @SuppressLint("MissingPermission")
    fun getDiscoveredDevices(): List<Map<String, Any?>> {
        return discoveredDevices.values.map { dev ->
            mapOf(
                "name" to (dev.name ?: "Dispositivo Desconocido"),
                "address" to dev.address,
                "bondState" to dev.bondState,
                "type" to dev.type
            )
        }
    }

    // -------------------------------------------------------------------------
    // INSPECCIÓN DE CAPACIDADES Y SERVICIOS SDP
    // -------------------------------------------------------------------------

    @SuppressLint("MissingPermission")
    fun inspectDeviceCapabilities(macAddress: String): Map<String, Any?> {
        val adapter = bluetoothAdapter ?: return mapOf("error" to "Bluetooth no disponible")
        val device = try {
            adapter.getRemoteDevice(macAddress)
        } catch (e: Exception) {
            return mapOf("error" to "Dirección MAC inválida: ${e.message}")
        }

        val uuids = mutableListOf<String>()
        var hasObex = false
        var hasSerial = false
        var hasDun = false

        if (adapter.isDiscovering) adapter.cancelDiscovery()

        // fetchUuidsWithSdp() es asíncrono: el resultado llega en ACTION_UUID.
        // Leer device.uuids justo después devolvía la caché (o null).
        val latch = CountDownLatch(1)
        var sdpUuids: Array<Parcelable>? = null
        val uuidReceiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                val found = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent?.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent?.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
                }
                if (found?.address == device.address) {
                    sdpUuids = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent?.getParcelableArrayExtra(BluetoothDevice.EXTRA_UUID, ParcelUuid::class.java)
                            ?.map { it as Parcelable }?.toTypedArray()
                    } else {
                        @Suppress("DEPRECATION")
                        intent?.getParcelableArrayExtra(BluetoothDevice.EXTRA_UUID)
                    }
                    latch.countDown()
                }
            }
        }
        ContextCompat.registerReceiver(
            context, uuidReceiver, IntentFilter(BluetoothDevice.ACTION_UUID), ContextCompat.RECEIVER_EXPORTED
        )
        val sdpCompleted = try {
            device.fetchUuidsWithSdp()
            latch.await(SDP_TIMEOUT_SECONDS, TimeUnit.SECONDS)
        } finally {
            try {
                context.unregisterReceiver(uuidReceiver)
            } catch (_: Exception) {
            }
        }

        val parcelUuids: List<ParcelUuid> = sdpUuids?.mapNotNull { it as? ParcelUuid }
            ?: device.uuids?.toList()
            ?: emptyList()

        parcelUuids.forEach { pUuid ->
            val uStr = pUuid.uuid.toString().lowercase()
            uuids.add(uStr)
            if (uStr.startsWith("00001105-")) hasObex = true
            if (uStr.startsWith("00001101-")) hasSerial = true
            if (uStr.startsWith("00001103-")) hasDun = true
        }

        return mapOf(
            "name" to (device.name ?: "Dispositivo"),
            "address" to device.address,
            "uuids" to uuids,
            "hasObex" to hasObex,
            "hasSerial" to hasSerial,
            "hasDun" to hasDun,
            "sdpCompleted" to sdpCompleted,
            "bluetoothClass" to (device.bluetoothClass?.deviceClass ?: 0)
        )
    }

    // -------------------------------------------------------------------------
    // INYECCIÓN DE CONTACTOS VÍA CLIENTE OBEX OPP (vCard .vcf)
    // -------------------------------------------------------------------------

    @SuppressLint("MissingPermission")
    fun injectContactsViaObex(
        macAddress: String,
        vcardVersion: String = "2.1",
        useCrlf: Boolean = true,
        encoding: String = "ISO-8859-1",
        contacts: List<Map<String, String>>
    ): Map<String, Any?> {
        val adapter = bluetoothAdapter ?: return mapOf(
            "success" to false,
            "error" to "Bluetooth no disponible en el sistema"
        )

        val device = try {
            adapter.getRemoteDevice(macAddress)
        } catch (e: Exception) {
            return mapOf("success" to false, "error" to "Dirección MAC inválida: ${e.message}")
        }

        // Generar archivo vCard 2.1 o 3.0 con formato Nokia
        val vcardData = generateVCardContent(contacts, vcardVersion, useCrlf)
        val vcardBytes = vcardData.toByteArray(try {
            Charset.forName(encoding)
        } catch (ignored: Exception) {
            Charsets.UTF_8
        })

        var socket: BluetoothSocket? = null
        return try {
            if (adapter.isDiscovering) {
                adapter.cancelDiscovery()
            }

            // Intentar conexión RFCOMM hacia el servicio OBEX OPP
            socket = try {
                device.createRfcommSocketToServiceRecord(OBEX_OPP_UUID)
            } catch (e: Exception) {
                device.createInsecureRfcommSocketToServiceRecord(OBEX_OPP_UUID)
            }

            socket.connect()

            val inStream = socket.inputStream
            val outStream = socket.outputStream

            // 1. OBEX CONNECT (versión 1.0, tamaño máximo de paquete propuesto 8 KB)
            outStream.write(
                byteArrayOf(
                    OBEX_CONNECT, 0x00, 0x07, 0x10, 0x00,
                    ((OUR_MAX_PACKET shr 8) and 0xFF).toByte(), (OUR_MAX_PACKET and 0xFF).toByte()
                )
            )
            outStream.flush()

            val connectResponse = readObexPacket(inStream)
            val connectCode = connectResponse[0].toInt() and 0xFF
            if (connectCode != OBEX_SUCCESS) {
                return mapOf(
                    "success" to false,
                    "error" to "El teléfono rechazó la conexión OBEX OPP (Código: 0x%02X)".format(connectCode),
                    "vcardVersion" to vcardVersion
                )
            }
            // El teléfono indica su propio tamaño máximo de paquete (bytes 5-6): hay que respetarlo
            val peerMax = if (connectResponse.size >= 7) {
                ((connectResponse[5].toInt() and 0xFF) shl 8) or (connectResponse[6].toInt() and 0xFF)
            } else 255
            val maxPacket = minOf(OUR_MAX_PACKET, maxOf(255, peerMax))

            // 2. OBEX PUT troceado según el tamaño máximo negociado
            val putCode = sendObexPutVCard(outStream, inStream, "contacts.vcf", vcardBytes, maxPacket)

            // 3. OBEX DISCONNECT
            try {
                outStream.write(byteArrayOf(OBEX_DISCONNECT, 0x00, 0x03))
                outStream.flush()
                readObexPacket(inStream)
            } catch (_: Exception) {
            }

            if (putCode != OBEX_SUCCESS) {
                return mapOf(
                    "success" to false,
                    "error" to "El teléfono rechazó el archivo vCard (Código OBEX: 0x%02X)".format(putCode),
                    "obexCode" to putCode,
                    "vcardVersion" to vcardVersion
                )
            }

            mapOf(
                "success" to true,
                "method" to "OBEX_OPP",
                "vcardVersion" to vcardVersion,
                "contactsCount" to contacts.size
            )
        } catch (e: Exception) {
            mapOf(
                "success" to false,
                "error" to "Fallo en socket OBEX: ${e.message}",
                "vcardVersion" to vcardVersion
            )
        } finally {
            try {
                socket?.close()
            } catch (ignored: Exception) {}
        }
    }

    /** Lee un paquete OBEX completo (código + longitud de 2 bytes + resto). */
    private fun readObexPacket(inStream: InputStream): ByteArray {
        val header = readFully(inStream, 3)
        val length = ((header[1].toInt() and 0xFF) shl 8) or (header[2].toInt() and 0xFF)
        if (length < 3) return header
        val rest = readFully(inStream, length - 3)
        return header + rest
    }

    private fun readFully(inStream: InputStream, count: Int): ByteArray {
        val buffer = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val read = inStream.read(buffer, offset, count - offset)
            if (read < 0) throw IOException("Conexión OBEX cerrada por el teléfono")
            offset += read
        }
        return buffer
    }

    /**
     * Envía el vCard con una secuencia PUT (0x02) ... PUT-FINAL (0x82).
     * Cada paquete intermedio debe recibir CONTINUE (0x90) y el final SUCCESS (0xA0).
     * Devuelve el código OBEX final.
     */
    private fun sendObexPutVCard(
        outStream: OutputStream,
        inStream: InputStream,
        filename: String,
        bodyBytes: ByteArray,
        maxPacket: Int
    ): Int {
        val nameBytes = filename.toByteArray(Charsets.UTF_16BE) + byteArrayOf(0, 0)
        val typeBytes = "text/x-vcard".toByteArray(Charsets.US_ASCII) + byteArrayOf(0)

        // Cabeceras del primer paquete: Name + Type + Length
        val firstHeaders = java.io.ByteArrayOutputStream().apply {
            write(OBEX_HEADER_NAME.toInt())
            write(((nameBytes.size + 3) shr 8) and 0xFF)
            write((nameBytes.size + 3) and 0xFF)
            write(nameBytes)
            write(OBEX_HEADER_TYPE.toInt())
            write(((typeBytes.size + 3) shr 8) and 0xFF)
            write((typeBytes.size + 3) and 0xFF)
            write(typeBytes)
            write(OBEX_HEADER_LENGTH.toInt())
            write((bodyBytes.size shr 24) and 0xFF)
            write((bodyBytes.size shr 16) and 0xFF)
            write((bodyBytes.size shr 8) and 0xFF)
            write(bodyBytes.size and 0xFF)
        }.toByteArray()

        var offset = 0
        var first = true
        while (true) {
            val headers = if (first) firstHeaders else ByteArray(0)
            val room = maxPacket - 3 - headers.size - 3
            val chunk = minOf(room, bodyBytes.size - offset)
            val isFinal = offset + chunk >= bodyBytes.size
            val packetLength = 3 + headers.size + 3 + chunk

            val packet = java.io.ByteArrayOutputStream(packetLength).apply {
                write((if (isFinal) OBEX_PUT_FINAL else OBEX_PUT).toInt())
                write((packetLength shr 8) and 0xFF)
                write(packetLength and 0xFF)
                write(headers)
                write((if (isFinal) OBEX_HEADER_END_OF_BODY else OBEX_HEADER_BODY).toInt())
                write(((chunk + 3) shr 8) and 0xFF)
                write((chunk + 3) and 0xFF)
                write(bodyBytes, offset, chunk)
            }.toByteArray()

            outStream.write(packet)
            outStream.flush()
            offset += chunk
            first = false

            val code = readObexPacket(inStream)[0].toInt() and 0xFF
            if (isFinal) return code
            if (code != OBEX_CONTINUE) return code
        }
    }

    private fun generateVCardContent(
        contacts: List<Map<String, String>>,
        vcardVersion: String,
        useCrlf: Boolean
    ): String {
        val eol = if (useCrlf) "\r\n" else "\n"
        val sb = StringBuilder()
        val isV3 = vcardVersion.startsWith("3")

        // En vCard hay que escapar ; , y \ dentro de los valores
        fun esc(value: String) = value
            .replace("\\", "\\\\")
            .replace(";", "\\;")
            .replace(",", "\\,")
            .replace("\r", " ")
            .replace("\n", " ")

        for (contact in contacts) {
            val name = esc(contact["name"] ?: "Contacto")
            val phone = (contact["phone"] ?: "").filter { it.isDigit() || it == '+' }

            sb.append("BEGIN:VCARD").append(eol)
            sb.append("VERSION:").append(vcardVersion).append(eol)
            sb.append("N:").append(name).append(";;;;").append(eol)
            sb.append("FN:").append(name).append(eol)
            sb.append(if (isV3) "TEL;TYPE=CELL:" else "TEL;CELL:").append(phone).append(eol)
            sb.append("END:VCARD").append(eol)
        }

        return sb.toString()
    }

    // -------------------------------------------------------------------------
    // INYECCIÓN DE CONTACTOS VÍA COMANDOS AT (Serial Port Profile)
    // -------------------------------------------------------------------------

    @SuppressLint("MissingPermission")
    fun injectContactsViaAt(
        macAddress: String,
        contacts: List<Map<String, String>>
    ): Map<String, Any?> {
        val adapter = bluetoothAdapter ?: return mapOf(
            "success" to false,
            "error" to "Bluetooth no disponible"
        )

        val device = try {
            adapter.getRemoteDevice(macAddress)
        } catch (e: Exception) {
            return mapOf("success" to false, "error" to "Dirección MAC inválida: ${e.message}")
        }

        var socket: BluetoothSocket? = null
        return try {
            if (adapter.isDiscovering) {
                adapter.cancelDiscovery()
            }

            socket = try {
                device.createRfcommSocketToServiceRecord(SERIAL_PORT_UUID)
            } catch (e: Exception) {
                device.createInsecureRfcommSocketToServiceRecord(SERIAL_PORT_UUID)
            }

            socket.connect()

            val inStream = socket.inputStream
            val outStream = socket.outputStream

            // Enviar prueba AT de sincronización y desactivar eco
            sendAtCommand(outStream, inStream, "AT")
            sendAtCommand(outStream, inStream, "ATE0")

            // Leer fabricante y modelo exacto
            val manufacturer = sendAtCommand(outStream, inStream, "AT+CGMI")
            val model = sendAtCommand(outStream, inStream, "AT+CGMM")

            // Seleccionar la agenda del teléfono ("ME"); si no existe, la de la SIM ("SM")
            val storage = if (sendAtCommand(outStream, inStream, "AT+CPBS=\"ME\"").contains("OK")) "ME"
            else if (sendAtCommand(outStream, inStream, "AT+CPBS=\"SM\"").contains("OK")) "SM"
            else null

            var writtenCount = 0
            val errors = mutableListOf<String>()

            for (contact in contacts) {
                // Las comillas romperían el comando: se eliminan del nombre y del número
                val name = (contact["name"] ?: continue).replace("\"", "").take(20)
                val phone = (contact["phone"] ?: continue).filter { it.isDigit() || it == '+' }
                if (phone.isEmpty()) continue
                val type = if (phone.startsWith("+")) 145 else 129

                val response = sendAtCommand(outStream, inStream, "AT+CPBW=,\"$phone\",$type,\"$name\"")
                if (response.contains("OK")) {
                    writtenCount++
                } else {
                    errors.add("$name: ${response.trim().ifEmpty { "sin respuesta" }}")
                }
            }

            mapOf(
                "success" to (writtenCount > 0),
                "method" to "AT_COMMANDS",
                "manufacturer" to manufacturer.replace("OK", "").trim(),
                "model" to model.replace("OK", "").trim(),
                "phonebook" to (storage ?: "desconocida"),
                "contactsWritten" to writtenCount,
                "errors" to errors
            )
        } catch (e: Exception) {
            mapOf(
                "success" to false,
                "error" to "Fallo en canal serie AT: ${e.message}"
            )
        } finally {
            try {
                socket?.close()
            } catch (ignored: Exception) {}
        }
    }

    /** Envía un comando AT y lee hasta OK / ERROR o hasta agotar el tiempo. */
    private fun sendAtCommand(outStream: OutputStream, inStream: InputStream, command: String): String {
        outStream.write("$command\r".toByteArray(Charsets.US_ASCII))
        outStream.flush()

        val response = StringBuilder()
        val buffer = ByteArray(512)
        val deadline = System.currentTimeMillis() + AT_TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            if (inStream.available() > 0) {
                val read = inStream.read(buffer)
                if (read < 0) break
                response.append(String(buffer, 0, read, Charsets.ISO_8859_1))
                val text = response.toString()
                if (text.contains("\r\nOK") || text.trim().endsWith("OK") || text.contains("ERROR")) break
            } else {
                Thread.sleep(30)
            }
        }
        return response.toString()
    }
}
