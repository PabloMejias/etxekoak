import 'dart:async';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

/// Evento que representa un SMS entrante capturado por el BroadcastReceiver nativo
class SmsEvent {
  final String sender;
  final String body;
  final int timestamp;

  const SmsEvent({
    required this.sender,
    required this.body,
    required this.timestamp,
  });

  factory SmsEvent.fromMap(Map<dynamic, dynamic> map) {
    return SmsEvent(
      sender: map['sender'] as String? ?? 'Desconocido',
      body: map['body'] as String? ?? '',
      timestamp: map['timestamp'] as int? ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  @override
  String toString() => 'SmsEvent(de: $sender, texto: $body, hora: $timestamp)';
}

/// Resultado de una operación de envío de SMS
class SmsSendResult {
  final bool success;
  final int partsCount;
  final String? error;

  /// `true` cuando no se sabe si el SMS salió (p. ej. la red móvil no confirmó
  /// a tiempo). En ese caso no debe reintentarse por otro nodo: podría duplicarse.
  final bool uncertain;

  const SmsSendResult({
    required this.success,
    this.partsCount = 1,
    this.error,
    this.uncertain = false,
  });

  factory SmsSendResult.fromMap(Map<dynamic, dynamic> map) {
    return SmsSendResult(
      success: map['success'] as bool? ?? false,
      partsCount: map['partsCount'] as int? ?? 1,
      error: map['error'] as String?,
      uncertain: map['uncertain'] as bool? ?? false,
    );
  }
}

/// Puente de comunicación nativo entre Flutter y los módulos Android en Kotlin
class NativeSmsBridge {
  static const MethodChannel _methodChannel = MethodChannel('com.familymesh/native');
  static const EventChannel _eventChannel = EventChannel('com.familymesh/sms_events');

  static final NativeSmsBridge _instance = NativeSmsBridge._internal();
  factory NativeSmsBridge() => _instance;
  NativeSmsBridge._internal();

  /// Constructor visible para tests y mocks
  NativeSmsBridge.custom();

  Stream<SmsEvent>? _smsStream;
  Stream<SmsEvent>? _mockStream;

  /// Permite inyectar un flujo de prueba (útil para pruebas de widgets)
  void setMockStreamForTesting(Stream<SmsEvent>? stream) {
    _mockStream = stream;
  }

  /// Flujo continuo de SMS entrantes interceptados en tiempo real
  Stream<SmsEvent> get incomingSmsStream {
    if (_mockStream != null) return _mockStream!;
    _smsStream ??= _eventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => SmsEvent.fromMap(event as Map<dynamic, dynamic>))
        .asBroadcastStream();
    return _smsStream!;
  }

  /// Envía un SMS a través de la red de telefonía móvil.
  /// El nativo espera la confirmación real del módem (sentIntent), que puede
  /// tardar varios segundos; si no llega, el resultado se marca como incierto.
  Future<SmsSendResult> sendSms({
    required String phoneNumber,
    required String messageText,
  }) async {
    try {
      final res = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'sendSms',
        {
          'phoneNumber': phoneNumber,
          'messageText': messageText,
        },
      ).timeout(
        const Duration(seconds: 75),
        onTimeout: () => {
          'success': false,
          'uncertain': true,
          'error': 'Sin confirmación del módem en 75 s',
        },
      );
      if (res != null) {
        return SmsSendResult.fromMap(res);
      }
      return const SmsSendResult(
        success: false,
        error: 'Respuesta nula del servicio nativo de SMS',
      );
    } on PlatformException catch (e) {
      return SmsSendResult(
        success: false,
        error: '${e.code}: ${e.message}',
      );
    } catch (e) {
      return SmsSendResult(
        success: false,
        error: e.toString(),
      );
    }
  }

  /// Envía un SMS binario a un puerto de aplicación (WMA). Lo usa el applet
  /// J2ME del Nivel 2, que escucha en el puerto 50000.
  Future<SmsSendResult> sendDataSms({
    required String phoneNumber,
    required List<int> data,
    int port = 50000,
  }) async {
    try {
      final res = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'sendDataSms',
        {'phoneNumber': phoneNumber, 'data': Uint8List.fromList(data), 'port': port},
      ).timeout(
        const Duration(seconds: 75),
        onTimeout: () => {'success': false, 'uncertain': true, 'error': 'Sin confirmación del módem'},
      );
      return res != null
          ? SmsSendResult.fromMap(res)
          : const SmsSendResult(success: false, error: 'Respuesta nula');
    } catch (e) {
      return SmsSendResult(success: false, error: e.toString());
    }
  }

  /// Recupera (y vacía) los SMS que llegaron mientras no había nadie escuchando
  /// en Flutter (app cerrada, motor reiniciándose...). Así no se pierde ninguno.
  Future<List<SmsEvent>> drainPendingSms() async {
    try {
      final res = await _methodChannel
          .invokeListMethod<Map<dynamic, dynamic>>('drainPendingSms')
          .timeout(const Duration(seconds: 3), onTimeout: () => const []);
      return (res ?? const []).map(SmsEvent.fromMap).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Activa el Modo Kiosco real: la app pasa a ser el launcher (HOME) y fija la
  /// pantalla (lock task). Con la app como Device Owner el bloqueo es total.
  Future<bool> enableKioskMode() => _invokeBool('enableKioskMode', timeoutMs: 3000);

  /// Sale del Modo Kiosco (tras validar el PIN parental)
  Future<bool> disableKioskMode() => _invokeBool('disableKioskMode', timeoutMs: 3000);

  /// Indica si la app es Device Owner (bloqueo de kiosco sin salida posible)
  Future<bool> isDeviceOwner() => _invokeBool('isDeviceOwner');

  Future<bool> _invokeBool(String method, {int timeoutMs = 1500}) async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>(method)
          .timeout(Duration(milliseconds: timeoutMs), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Inicia el Foreground Service 24/7 con WakeLock y WifiLock para el Home Hub
  Future<bool> startHomeHubService() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('startHomeHubService')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Detiene el Foreground Service del Home Hub
  Future<bool> stopHomeHubService() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('stopHomeHubService')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Indica si el usuario dejó activado el modo Home Hub (persistente; el servicio
  /// lo restaura tras un reinicio y el código Dart debe levantar el servidor)
  Future<bool> isHubModeEnabled() => _invokeBool('isHubModeEnabled');

  /// Comprueba si el servicio del Home Hub está actualmente activo
  Future<bool> isHomeHubServiceRunning() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('isHomeHubServiceRunning')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Solicita al usuario deshabilitar la optimización de batería (Doze mode) para el Home Hub
  Future<bool> requestIgnoreBatteryOptimizations() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('requestIgnoreBatteryOptimizations')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Verifica si la app ya está exenta de la optimización agresiva de batería
  Future<bool> isIgnoringBatteryOptimizations() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('isIgnoringBatteryOptimizations')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Comprueba si el dispositivo cuenta con hardware de telefonía para SMS
  Future<bool> hasSmsCapability() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('hasSmsCapability')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Solicita los permisos necesarios de SMS, Notificaciones y Bluetooth
  Future<Map<Permission, PermissionStatus>> requestRequiredPermissions() async {
    final permissions = [
      Permission.sms,
      Permission.notification,
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.location,
    ];
    return await permissions.request();
  }

  // ===========================================================================
  // MÉTODOS DE BLUETOOTH CLÁSICO Y APROVISIONAMIENTO (FASE 4)
  // ===========================================================================

  /// Comprueba si el dispositivo cuenta con hardware Bluetooth
  Future<bool> isBluetoothSupported() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('isBluetoothSupported')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Comprueba si el Bluetooth está actualmente encendido
  Future<bool> isBluetoothEnabled() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('isBluetoothEnabled')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Inicia el escaneo de dispositivos Bluetooth Clásicos cercanos
  Future<bool> startBluetoothDiscovery() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('startBluetoothDiscovery')
          .timeout(const Duration(milliseconds: 2500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Detiene el escaneo de dispositivos Bluetooth
  Future<bool> stopBluetoothDiscovery() async {
    try {
      final res = await _methodChannel
          .invokeMethod<bool>('stopBluetoothDiscovery')
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Obtiene la lista de dispositivos Bluetooth encontrados
  Future<List<Map<String, dynamic>>> getDiscoveredBluetoothDevices() async {
    try {
      final res = await _methodChannel
          .invokeListMethod<Map<dynamic, dynamic>>('getDiscoveredBluetoothDevices')
          .timeout(const Duration(milliseconds: 2000), onTimeout: () => []);
      if (res == null) return [];
      return res.map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Inspecciona los servicios y perfiles SDP de un dispositivo Bluetooth
  Future<Map<String, dynamic>> inspectBluetoothDeviceCapabilities(String macAddress) async {
    try {
      final res = await _methodChannel
          .invokeMapMethod<String, dynamic>(
            'inspectBluetoothDeviceCapabilities',
            {'macAddress': macAddress},
          )
          .timeout(const Duration(seconds: 15), onTimeout: () => {});
      return res ?? {};
    } catch (_) {
      return {};
    }
  }

  /// Inyecta contactos en un teléfono Nokia/Dumbphone mediante cliente OBEX OPP (vCard .vcf)
  Future<Map<String, dynamic>> injectContactsViaObex({
    required String macAddress,
    String vcardVersion = '2.1',
    bool useCrlf = true,
    String encoding = 'ISO-8859-1',
    required List<Map<String, String>> contacts,
  }) async {
    try {
      final res = await _methodChannel
          .invokeMapMethod<String, dynamic>(
            'injectContactsViaObex',
            {
              'macAddress': macAddress,
              'vcardVersion': vcardVersion,
              'useCrlf': useCrlf,
              'encoding': encoding,
              'contacts': contacts,
            },
          )
          .timeout(const Duration(seconds: 60), onTimeout: () => {
                'success': false,
                'error': 'Timeout de conexión OBEX con el teléfono',
              });
      return res ?? {'success': false, 'error': 'Respuesta nula'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  /// Inyecta contactos en un teléfono mediante comandos AT por puerto serie SPP
  Future<Map<String, dynamic>> injectContactsViaAt({
    required String macAddress,
    required List<Map<String, String>> contacts,
  }) async {
    try {
      final res = await _methodChannel
          .invokeMapMethod<String, dynamic>(
            'injectContactsViaAt',
            {
              'macAddress': macAddress,
              'contacts': contacts,
            },
          )
          .timeout(const Duration(seconds: 60), onTimeout: () => {
                'success': false,
                'error': 'Timeout en comandos AT serie',
              });
      return res ?? {'success': false, 'error': 'Respuesta nula'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }
}
