import 'dart:convert';
import 'package:flutter/services.dart';
import '../core/native_bridge/native_sms_bridge.dart';

/// Herramientas de Hardware Bluetooth y Aprovisionamiento para el Agente de IA (Function Calling)
class BtTools {
  final NativeSmsBridge _nativeBridge;
  List<Map<String, dynamic>>? _cachedProfiles;

  BtTools({NativeSmsBridge? nativeBridge})
      : _nativeBridge = nativeBridge ?? NativeSmsBridge();

  /// Nombres de las 5 herramientas principales requeridas por el PLAN_MAESTRO
  static const String toolScanDevices = 'scan_bluetooth_devices';
  static const String toolInspectCapabilities = 'inspect_device_capabilities';
  static const String toolInjectObex = 'inject_contacts_via_obex_vcard';
  static const String toolInjectAt = 'inject_contacts_via_at_commands';
  static const String toolAssignRoles = 'assign_family_roles';

  static const List<String> availableTools = [
    toolScanDevices,
    toolInspectCapabilities,
    toolInjectObex,
    toolInjectAt,
    toolAssignRoles,
  ];

  /// Carga los perfiles de hardware conocidos desde assets/device_profiles.json
  Future<List<Map<String, dynamic>>> getDeviceProfiles() async {
    if (_cachedProfiles != null) return _cachedProfiles!;
    try {
      final jsonString = await rootBundle
          .loadString('assets/device_profiles.json')
          .timeout(const Duration(milliseconds: 300), onTimeout: () => '');
      if (jsonString.isNotEmpty) {
        final data = json.decode(jsonString);
        if (data is Map && data['profiles'] is List) {
          _cachedProfiles = List<Map<String, dynamic>>.from(
            (data['profiles'] as List).map((e) => Map<String, dynamic>.from(e as Map)),
          );
          return _cachedProfiles!;
        }
      }
    } catch (_) {}
    _cachedProfiles = [
      {
        'model': 'Nokia 3310 (3G/2017)',
        'type': 'feature_phone',
        'vcard_version': '2.1',
        'vcard_crlf': true,
        'charset': 'ISO-8859-1',
        'obex_supported': true,
        'at_commands_supported': true,
      },
      {
        'model': 'Generic Nokia S40',
        'type': 'j2me_s40',
        'vcard_version': '2.1',
        'vcard_crlf': true,
        'charset': 'ISO-8859-1',
        'obex_supported': true,
        'at_commands_supported': true,
      },
      {
        'model': 'Nokia 8110 4G',
        'type': 'kaios',
        'vcard_version': '3.0',
        'vcard_crlf': true,
        'charset': 'UTF-8',
        'obex_supported': true,
        'at_commands_supported': false,
      },
    ];
    return _cachedProfiles!;
  }

  /// Ejecuta la herramienta solicitada por el LLM o el motor local
  Future<Map<String, dynamic>> executeTool(
    String toolName,
    Map<String, dynamic> args,
  ) async {
    switch (toolName) {
      case toolScanDevices:
        return await _scanBluetoothDevices(args);
      case toolInspectCapabilities:
        return await _inspectDeviceCapabilities(args);
      case toolInjectObex:
        return await _injectContactsViaObex(args);
      case toolInjectAt:
        return await _injectContactsViaAt(args);
      case toolAssignRoles:
        return await _assignFamilyRoles(args);
      default:
        return {
          'success': false,
          'error': 'Herramienta desconocida: $toolName',
        };
    }
  }

  // ===========================================================================
  // HERRAMIENTA 1: scan_bluetooth_devices
  // ===========================================================================
  Future<Map<String, dynamic>> _scanBluetoothDevices(Map<String, dynamic> args) async {
    try {
      final isSupported = await _nativeBridge.isBluetoothSupported();
      if (!isSupported) {
        return {
          'success': false,
          'error': 'El dispositivo no tiene soporte de hardware Bluetooth.',
          'devices': <Map<String, dynamic>>[],
        };
      }

      final isEnabled = await _nativeBridge.isBluetoothEnabled();
      if (!isEnabled) {
        return {
          'success': false,
          'error': 'El Bluetooth está apagado. Por favor, actívalo.',
          'devices': <Map<String, dynamic>>[],
        };
      }

      await _nativeBridge.startBluetoothDiscovery();
      // Pequeño retardo de descubrimiento activo
      // Los LLM pueden enviar el número como 3.0 (double) en el JSON
      final scanDuration = args['duration_seconds'] is num
          ? (args['duration_seconds'] as num).toInt().clamp(0, 10)
          : 3;
      if (scanDuration > 0) {
        await Future.delayed(Duration(seconds: scanDuration));
      }

      final devices = await _nativeBridge.getDiscoveredBluetoothDevices();
      await _nativeBridge.stopBluetoothDiscovery();

      return {
        'success': true,
        'count': devices.length,
        'devices': devices,
      };
    } catch (e) {
      return {
        'success': false,
        'error': 'Error durante el escaneo Bluetooth: $e',
        'devices': <Map<String, dynamic>>[],
      };
    }
  }

  // ===========================================================================
  // HERRAMIENTA 2: inspect_device_capabilities
  // ===========================================================================
  Future<Map<String, dynamic>> _inspectDeviceCapabilities(Map<String, dynamic> args) async {
    final macAddress = args['mac_address']?.toString() ?? '';
    if (macAddress.isEmpty) {
      return {'success': false, 'error': 'Dirección MAC no especificada'};
    }

    try {
      final nativeCaps = await _nativeBridge.inspectBluetoothDeviceCapabilities(macAddress);
      final profiles = await getDeviceProfiles();

      final deviceName = (nativeCaps['name'] ?? args['name'] ?? '').toString();
      final uuids = (nativeCaps['uuids'] as List?)?.map((e) => e.toString()).toList() ?? [];

      // Detección de servicios clave: OBEX Object Push (OPP) y Serial Port Profile (SPP)
      final hasObexOpp = nativeCaps['hasObexOpp'] == true ||
          uuids.any((u) => u.toLowerCase().contains('1105'));
      final hasSpp = nativeCaps['hasSpp'] == true ||
          uuids.any((u) => u.toLowerCase().contains('1101'));

      // Intentar emparejar con perfiles conocidos
      Map<String, dynamic>? matchedProfile;
      final nameLower = deviceName.toLowerCase();

      for (final profile in profiles) {
        final model = (profile['model'] as String? ?? '').toLowerCase();
        if (nameLower.contains(model) ||
            (model.contains('3310') && nameLower.contains('3310')) ||
            (model.contains('8110') && nameLower.contains('8110')) ||
            (model.contains('105') && nameLower.contains('105')) ||
            (model.contains('s40') && (nameLower.contains('nokia') || hasObexOpp))) {
          matchedProfile = profile;
          break;
        }
      }

      // Si no hay perfil específico pero es un teléfono Nokia clásico con OBEX
      matchedProfile ??= {
        'model': deviceName.isNotEmpty ? deviceName : 'Teléfono Básico Compatible',
        'type': hasObexOpp ? 'feature_phone' : 'generic_bluetooth',
        'vcard_version': '2.1',
        'vcard_crlf': true,
        'charset': 'ISO-8859-1',
        'obex_supported': hasObexOpp,
        'at_commands_supported': hasSpp,
      };

      return {
        'success': true,
        'mac_address': macAddress,
        'name': deviceName,
        'has_obex_opp': hasObexOpp,
        'has_spp': hasSpp,
        'uuids': uuids,
        'matched_profile': matchedProfile,
        'recommended_vcard_version': matchedProfile['vcard_version'] ?? '2.1',
        'recommended_crlf': matchedProfile['vcard_crlf'] ?? true,
        'recommended_charset': matchedProfile['charset'] ?? 'ISO-8859-1',
      };
    } catch (e) {
      return {
        'success': false,
        'mac_address': macAddress,
        'error': 'Error inspeccionando capacidades: $e',
      };
    }
  }

  // ===========================================================================
  // HERRAMIENTA 3: inject_contacts_via_obex_vcard
  // ===========================================================================
  Future<Map<String, dynamic>> _injectContactsViaObex(Map<String, dynamic> args) async {
    final macAddress = args['mac_address']?.toString() ?? '';
    final vcardVersion = args['vcard_version']?.toString() ?? '2.1';
    final useCrlf = args['use_crlf'] != false; // por defecto true para Nokias
    final encoding = args['encoding']?.toString() ?? 'ISO-8859-1';

    final rawContacts = args['contacts_list'] ?? args['contacts'];
    final contactsList = <Map<String, String>>[];

    if (rawContacts is List) {
      for (final item in rawContacts) {
        if (item is Map) {
          contactsList.add({
            'name': item['name']?.toString() ?? 'Contacto',
            'phone': item['phone']?.toString() ?? '',
          });
        }
      }
    }

    if (macAddress.isEmpty) {
      return {'success': false, 'error': 'mac_address es requerida'};
    }
    if (contactsList.isEmpty) {
      return {'success': false, 'error': 'contacts_list está vacía'};
    }

    try {
      final res = await _nativeBridge.injectContactsViaObex(
        macAddress: macAddress,
        vcardVersion: vcardVersion,
        useCrlf: useCrlf,
        encoding: encoding,
        contacts: contactsList,
      );
      return res;
    } catch (e) {
      return {
        'success': false,
        'error': 'Fallo al inyectar vCard por OBEX: $e',
      };
    }
  }

  // ===========================================================================
  // HERRAMIENTA 4: inject_contacts_via_at_commands
  // ===========================================================================
  Future<Map<String, dynamic>> _injectContactsViaAt(Map<String, dynamic> args) async {
    final macAddress = args['mac_address']?.toString() ?? '';
    final rawContacts = args['contacts_list'] ?? args['contacts'];
    final contactsList = <Map<String, String>>[];

    if (rawContacts is List) {
      for (final item in rawContacts) {
        if (item is Map) {
          contactsList.add({
            'name': item['name']?.toString() ?? 'Contacto',
            'phone': item['phone']?.toString() ?? '',
          });
        }
      }
    }

    if (macAddress.isEmpty) {
      return {'success': false, 'error': 'mac_address es requerida'};
    }
    if (contactsList.isEmpty) {
      return {'success': false, 'error': 'contacts_list no contiene contactos'};
    }

    try {
      final res = await _nativeBridge.injectContactsViaAt(
        macAddress: macAddress,
        contacts: contactsList,
      );
      return res;
    } catch (e) {
      return {
        'success': false,
        'error': 'Fallo al inyectar contactos mediante comandos AT: $e',
      };
    }
  }

  // ===========================================================================
  // HERRAMIENTA 5: assign_family_roles
  // ===========================================================================
  Future<Map<String, dynamic>> _assignFamilyRoles(Map<String, dynamic> args) async {
    final rawDevices = args['devices'] ?? args['devices_json'];
    final devicesList = <Map<String, dynamic>>[];

    if (rawDevices is List) {
      for (final d in rawDevices) {
        if (d is Map) {
          devicesList.add(Map<String, dynamic>.from(d));
        }
      }
    } else if (rawDevices is String) {
      try {
        final parsed = json.decode(rawDevices);
        if (parsed is List) {
          devicesList.addAll(parsed.map((e) => Map<String, dynamic>.from(e as Map)));
        }
      } catch (_) {}
    }

    final assignments = <Map<String, dynamic>>[];
    bool homeHubFound = false;
    bool hasIosDevice = false;
    bool hasAndroidSim = false;

    for (final dev in devicesList) {
      final name = (dev['name'] ?? '').toString().toLowerCase();
      final isBonded = dev['bondState'] == 12 || dev['isBonded'] == true;
      final matchedProfile = dev['matched_profile'] as Map<String, dynamic>?;
      final profileType = matchedProfile?['type']?.toString().toLowerCase() ?? '';

      String role;
      String roleDescription;
      String level;

      if (profileType == 'kaios' || name.contains('8110') || name.contains('kaios')) {
        role = 'child_kaios';
        roleDescription = 'Hijo con Nokia KaiOS (Soporta Micro-Web y SMS)';
        level = 'Nivel 2';
      } else if (name.contains('3310') ||
          name.contains('105') ||
          name.contains('106') ||
          profileType == 'feature_phone' ||
          profileType == 'j2me_s40' ||
          dev['has_obex_opp'] == true) {
        role = 'child_nokia_level1';
        roleDescription = 'Hijo con Nokia Clásico (Nivel 1 - Solo SMS)';
        level = 'Nivel 1';
      } else if (name.contains('iphone') || name.contains('ios') || name.contains('apple')) {
        role = 'parent_ios';
        roleDescription = 'Padre / Madre con iPhone (App Flutter / P2P WebRTC)';
        level = 'Padre';
        hasIosDevice = true;
      } else if (!homeHubFound && (name.contains('hub') || name.contains('server') || name.contains('casa'))) {
        role = 'home_hub';
        roleDescription = 'Servidor de Casa (Home Hub Gateway 24/7)';
        level = 'Servidor';
        homeHubFound = true;
      } else if (name.contains('kiosk') || name.contains('nino') || name.contains('kid')) {
        role = 'child_kiosk';
        roleDescription = 'Hijo con Móvil Kiosco (Android Seguro)';
        level = 'Kiosco';
      } else {
        // Dispositivo inteligente estándar (Padre Android o Smartphone)
        role = 'parent_android';
        roleDescription = 'Padre / Madre con Android (Conexión P2P + Pasarela SMS)';
        level = 'Padre';
        hasAndroidSim = true;
      }

      assignments.add({
        'address': dev['address'] ?? dev['mac_address'],
        'name': dev['name'] ?? 'Dispositivo',
        'role': role,
        'role_description': roleDescription,
        'level': level,
        'is_bonded': isBonded,
      });
    }

    // Detector del caso "Familia 100% iPhone sin SIM en Home Hub" (Paso 5.1 / 4.2)
    final is100PercentIphoneFamily = hasIosDevice && !hasAndroidSim;

    return {
      'success': true,
      'total_assigned': assignments.length,
      'assignments': assignments,
      'warning_100_percent_iphone': is100PercentIphoneFamily,
      'recommendation': is100PercentIphoneFamily
          ? 'Familia con iPhones detectada: se recomienda insertar una tarjeta SIM prepago en el Home Hub Android de casa para enviar SMS a los dumbphones de los niños.'
          : 'Topología balanceada: los dispositivos cuentan con pasarela nativa disponible.',
    };
  }

  // ===========================================================================
  // ESQUEMAS FUNCTION CALLING PARA GEMINI Y OTROS LLMs
  // ===========================================================================
  List<Map<String, dynamic>> get geminiToolDeclarations => [
        {
          'name': toolScanDevices,
          'description': 'Escanea y detecta los dispositivos Bluetooth Clásicos y BLE presentes sobre la mesa.',
          'parameters': {
            'type': 'OBJECT',
            'properties': {
              'duration_seconds': {
                'type': 'INTEGER',
                'description': 'Duración del escaneo en segundos (1-10s).',
              },
            },
          },
        },
        {
          'name': toolInspectCapabilities,
          'description': 'Lee los perfiles SDP y servicios Bluetooth (OBEX OPP, SPP AT) de un dispositivo específico mediante su dirección MAC.',
          'parameters': {
            'type': 'OBJECT',
            'properties': {
              'mac_address': {
                'type': 'STRING',
                'description': 'Dirección MAC del dispositivo Bluetooth (ej. 00:11:22:33:44:55).',
              },
              'name': {
                'type': 'STRING',
                'description': 'Nombre amigable del dispositivo si ya se conoce.',
              },
            },
            'required': ['mac_address'],
          },
        },
        {
          'name': toolInjectObex,
          'description': 'Inyecta la agenda de contactos y números de grupos familiares en un teléfono Nokia clásico mediante OBEX Object Push (vCard .vcf).',
          'parameters': {
            'type': 'OBJECT',
            'properties': {
              'mac_address': {
                'type': 'STRING',
                'description': 'Dirección MAC del teléfono de destino.',
              },
              'vcard_version': {
                'type': 'STRING',
                'description': 'Versión de vCard (2.1 para Nokias clásicos, 3.0 para KaiOS o modernos).',
              },
              'use_crlf': {
                'type': 'BOOLEAN',
                'description': 'Usar saltos de línea estrictos CRLF (\\r\\n) obligatorios en Nokia Series 40/30+.',
              },
              'encoding': {
                'type': 'STRING',
                'description': 'Codificación de caracteres (ISO-8859-1 o UTF-8).',
              },
              'contacts_list': {
                'type': 'ARRAY',
                'description': 'Lista de contactos a inyectar con nombres de grupo y números puente.',
                'items': {
                  'type': 'OBJECT',
                  'properties': {
                    'name': {'type': 'STRING'},
                    'phone': {'type': 'STRING'},
                  },
                  'required': ['name', 'phone'],
                },
              },
            },
            'required': ['mac_address', 'contacts_list'],
          },
        },
        {
          'name': toolInjectAt,
          'description': 'Inyecta contactos en la memoria del teléfono mediante comandos AT serie (AT+CPBW) a través del perfil SPP.',
          'parameters': {
            'type': 'OBJECT',
            'properties': {
              'mac_address': {
                'type': 'STRING',
                'description': 'Dirección MAC del teléfono.',
              },
              'contacts_list': {
                'type': 'ARRAY',
                'description': 'Lista de contactos con nombre y teléfono.',
                'items': {
                  'type': 'OBJECT',
                  'properties': {
                    'name': {'type': 'STRING'},
                    'phone': {'type': 'STRING'},
                  },
                  'required': ['name', 'phone'],
                },
              },
            },
            'required': ['mac_address', 'contacts_list'],
          },
        },
        {
          'name': toolAssignRoles,
          'description': 'Asigna los roles familiares (Padre, Home Hub, Hijo Nokia Nivel 1, Hijo KaiOS, Hijo Kiosco) a partir de la lista de dispositivos detectados y sus capacidades.',
          'parameters': {
            'type': 'OBJECT',
            'properties': {
              'devices': {
                'type': 'ARRAY',
                'description': 'Lista de dispositivos con sus capacidades y nombres.',
                'items': {'type': 'OBJECT'},
              },
            },
            'required': ['devices'],
          },
        },
      ];

  /// Esquema para proveedores compatibles con OpenAI y Groq (Tools schema)
  /// Gemini usa tipos en mayúsculas (OBJECT, STRING); JSON Schema estándar
  /// (OpenAI, Groq, Claude) exige minúsculas.
  static dynamic _toJsonSchema(dynamic node) {
    if (node is Map) {
      return node.map((key, value) {
        if (key == 'type' && value is String) return MapEntry(key, value.toLowerCase());
        return MapEntry(key, _toJsonSchema(value));
      });
    }
    if (node is List) return node.map(_toJsonSchema).toList();
    return node;
  }

  List<Map<String, dynamic>> get openAiTools => geminiToolDeclarations.map((tool) {
        return {
          'type': 'function',
          'function': {
            'name': tool['name'],
            'description': tool['description'],
            'parameters': _toJsonSchema(tool['parameters']),
          },
        };
      }).toList();

  /// Definición de herramientas para la Messages API de Anthropic
  List<Map<String, dynamic>> get claudeTools => geminiToolDeclarations.map((tool) {
        return {
          'name': tool['name'],
          'description': tool['description'],
          'input_schema': _toJsonSchema(tool['parameters']),
        };
      }).toList();
}
