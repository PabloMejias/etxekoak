import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'ai_config.dart';
import 'bt_tools.dart';

/// Estado de ejecución de cada paso del Agente
enum AgentStepStatus {
  idle,
  running,
  toolExecuting,
  retryingSelfHealing,
  success,
  error,
}

/// Evento de progreso del Asistente en tiempo real
class AgentStepEvent {
  final String stepName;
  final String message;
  final Map<String, dynamic>? data;
  final AgentStepStatus status;
  final DateTime timestamp;

  AgentStepEvent({
    required this.stepName,
    required this.message,
    this.data,
    this.status = AgentStepStatus.running,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  @override
  String toString() => '[$stepName] ($status): $message';
}

/// Resultado consolidado de la sesión de onboarding
class AgentOnboardingResult {
  final bool success;
  final List<Map<String, dynamic>> discoveredDevices;
  final List<Map<String, dynamic>> roleAssignments;
  final List<Map<String, dynamic>> provisionedDevices;
  final List<String> warnings;
  final String summary;

  const AgentOnboardingResult({
    required this.success,
    required this.discoveredDevices,
    required this.roleAssignments,
    required this.provisionedDevices,
    this.warnings = const [],
    required this.summary,
  });
}

/// Agente de IA Orquestador para Onboarding Familiar y Mesa Redonda Bluetooth
class AgentService {
  final AiConfig config;
  final BtTools tools;
  final http.Client _httpClient;

  final StreamController<AgentStepEvent> _eventController =
      StreamController<AgentStepEvent>.broadcast();
  final List<AgentStepEvent> _eventLogs = [];

  AgentService({
    AiConfig? config,
    BtTools? tools,
    http.Client? httpClient,
  })  : config = config ?? AiConfig(),
        tools = tools ?? BtTools(),
        _httpClient = httpClient ?? http.Client();

  /// Stream para actualizar la interfaz gráfica con el progreso en tiempo real
  Stream<AgentStepEvent> get eventsStream => _eventController.stream;

  /// Historial de eventos registrados por el asistente
  List<AgentStepEvent> get eventLogs => List.unmodifiable(_eventLogs);

  void _emit(
    String stepName,
    String message, {
    Map<String, dynamic>? data,
    AgentStepStatus status = AgentStepStatus.running,
  }) {
    final event = AgentStepEvent(
      stepName: stepName,
      message: message,
      data: data,
      status: status,
    );
    _eventLogs.add(event);
    _eventController.add(event);
  }

  /// Ejecuta el proceso completo de descubrimiento, inspección, auto-reparación
  /// y aprovisionamiento de contactos en la "Mesa Redonda".
  Future<AgentOnboardingResult> runRoundtableOnboarding({
    required List<Map<String, String>> familyContacts,
    int scanDurationSeconds = 3,
  }) async {
    _emit('INICIO', 'Iniciando Asistente de Mesa Redonda Familiar...',
        status: AgentStepStatus.running);

    // Si el usuario configuró una clave en la nube válida y un proveedor LLM, intentamos LLM
    if (config.hasValidCloudCredentials && config.provider != AiProvider.localRules) {
      try {
        _emit('LLM_CONNECT', 'Conectando con ${config.provider.displayName} (${config.model})...');
        return await _runWithLlm(familyContacts, scanDurationSeconds: scanDurationSeconds);
      } catch (e) {
        _emit(
          'LLM_FALLBACK',
          'Aviso: Falló la conexión con el LLM en la nube ($e). Activando motor autónomo de reglas local...',
          status: AgentStepStatus.retryingSelfHealing,
        );
      }
    }

    // Ejecución autónoma con el motor local heurístico
    return await _runWithLocalEngine(familyContacts, scanDurationSeconds: scanDurationSeconds);
  }

  // ===========================================================================
  // MOTOR AUTÓNOMO DE REGLAS LOCAL (OFFLINE / ZERO DEPENDENCY)
  // ===========================================================================
  Future<AgentOnboardingResult> _runWithLocalEngine(
    List<Map<String, String>> familyContacts, {
    int scanDurationSeconds = 3,
  }) async {
    _emit('ESCANEO_BT', 'Buscando dispositivos Bluetooth sobre la mesa...',
        status: AgentStepStatus.toolExecuting);

    // 1. Escanear dispositivos Bluetooth
    final scanResult = await tools.executeTool(
      BtTools.toolScanDevices,
      {'duration_seconds': scanDurationSeconds},
    );

    final rawDevices = (scanResult['devices'] as List?) ?? [];
    final discoveredDevices = rawDevices.map((e) => Map<String, dynamic>.from(e as Map)).toList();

    _emit(
      'DISPOSITIVOS_DETECTADOS',
      'Se encontraron ${discoveredDevices.length} dispositivos en el área.',
      data: {'devices': discoveredDevices},
      status: AgentStepStatus.running,
    );

    // 2. Inspeccionar capacidades de cada dispositivo
    final inspectedDevices = <Map<String, dynamic>>[];
    for (final dev in discoveredDevices) {
      final mac = dev['address']?.toString() ?? dev['mac_address']?.toString() ?? '';
      final name = dev['name']?.toString() ?? 'Dispositivo Desconocido';

      _emit('INSPECCION_SDP', 'Inspeccionando perfiles SDP de "$name" ($mac)...',
          status: AgentStepStatus.toolExecuting);

      final caps = await tools.executeTool(
        BtTools.toolInspectCapabilities,
        {'mac_address': mac, 'name': name},
      );

      final combined = Map<String, dynamic>.from(dev)..addAll(caps);
      inspectedDevices.add(combined);
    }

    // 3. Asignar roles familiares automáticamente
    _emit('ASIGNAR_ROLES', 'Analizando hardware y asignando roles familiares...',
        status: AgentStepStatus.toolExecuting);

    final rolesResult = await tools.executeTool(
      BtTools.toolAssignRoles,
      {'devices': inspectedDevices},
    );

    final assignments = (rolesResult['assignments'] as List?)
            ?.map((e) => Map<String, dynamic>.from(e as Map))
            .toList() ??
        [];
    final is100PercentIphone = rolesResult['warning_100_percent_iphone'] == true;
    final warnings = <String>[];
    if (is100PercentIphone) {
      warnings.add(
        'Caso 100% iPhone detectado: Se aconseja colocar una tarjeta SIM en el Home Hub de casa para emitir los SMS.',
      );
      _emit('ALERTA_TOPOLOGIA', warnings.first, status: AgentStepStatus.retryingSelfHealing);
    }

    // 4. Aprovisionar contactos en dumbphones con loop de auto-reparación (Self-Healing)
    final provisionedList = <Map<String, dynamic>>[];
    for (final assigned in assignments) {
      final role = assigned['role']?.toString() ?? '';
      final mac = assigned['address']?.toString() ?? '';
      final name = assigned['name']?.toString() ?? 'Teléfono';

      // Si es un dumbphone que requiere inyección de agenda
      if (role.startsWith('child_nokia') || role == 'child_kaios') {
        _emit('APROVISIONANDO', 'Configurando agenda y grupos en "$name"...',
            status: AgentStepStatus.running);

        final provResult = await _provisionWithSelfHealing(
          macAddress: mac,
          deviceName: name,
          isKaiOs: role == 'child_kaios',
          contacts: familyContacts,
        );

        provisionedList.add({
          'name': name,
          'mac_address': mac,
          'role': role,
          'result': provResult,
        });
      }
    }

    _emit('FINALIZADO', 'Configuración de la Mesa Redonda completada con éxito.',
        status: AgentStepStatus.success);

    return AgentOnboardingResult(
      success: true,
      discoveredDevices: inspectedDevices,
      roleAssignments: assignments,
      provisionedDevices: provisionedList,
      warnings: warnings,
      summary: 'Se identificaron ${assignments.length} dispositivos y se configuró la red familiar.',
    );
  }

  // ===========================================================================
  // BUCLE DE AUTO-REPARACIÓN (SELF-HEALING RETRY LOOP)
  // ===========================================================================
  Future<Map<String, dynamic>> _provisionWithSelfHealing({
    required String macAddress,
    required String deviceName,
    required bool isKaiOs,
    required List<Map<String, String>> contacts,
  }) async {
    // Intento 1: Formato estándar recomendado según el dispositivo
    final initialVersion = isKaiOs ? '3.0' : '2.1';
    final initialEncoding = isKaiOs ? 'UTF-8' : 'ISO-8859-1';

    _emit(
      'OBEX_INTENTO_1',
      '[$deviceName] Enviando tarjeta de contactos vía OBEX vCard $initialVersion ($initialEncoding)...',
      status: AgentStepStatus.toolExecuting,
    );

    var obexRes = await tools.executeTool(
      BtTools.toolInjectObex,
      {
        'mac_address': macAddress,
        'vcard_version': initialVersion,
        'encoding': initialEncoding,
        'use_crlf': true,
        'contacts_list': contacts,
      },
    );

    if (obexRes['success'] == true) {
      _emit('OBEX_EXITO', '[$deviceName] Tarjeta vCard aceptada correctamente por el teléfono.',
          status: AgentStepStatus.success);
      return {
        'method': 'obex',
        'vcard_version': initialVersion,
        'success': true,
        'details': obexRes,
      };
    }

    // AUTO-REPARACIÓN: Reintentar con vCard 2.1 estricto CRLF y saneamiento de diacríticos
    _emit(
      'AUTO_REPARACION_VCARD',
      '[$deviceName] El teléfono rechazó la vCard ($initialVersion). Aplicando auto-reparación: '
      'Reintentando con vCard 2.1 estricto CRLF y eliminando acentos/caracteres especiales...',
      status: AgentStepStatus.retryingSelfHealing,
    );

    // Sanitizar nombres de contactos para máxima compatibilidad Nokia S40 / S30+
    final sanitizedContacts = contacts.map((c) {
      final cleanName = _cleanSpecialChars(c['name'] ?? '');
      return {'name': cleanName, 'phone': c['phone'] ?? ''};
    }).toList();

    obexRes = await tools.executeTool(
      BtTools.toolInjectObex,
      {
        'mac_address': macAddress,
        'vcard_version': '2.1',
        'encoding': 'ISO-8859-1',
        'use_crlf': true,
        'contacts_list': sanitizedContacts,
      },
    );

    if (obexRes['success'] == true) {
      _emit('AUTO_REPARACION_EXITO',
          '[$deviceName] Auto-reparación exitosa: vCard 2.1 CRLF aceptada por el Nokia.',
          status: AgentStepStatus.success);
      return {
        'method': 'obex_fallback_vcard21',
        'success': true,
        'details': obexRes,
      };
    }

    // AUTO-REPARACIÓN NIVEL 2: Intentar inyección por Comandos AT (Puerto Serie SPP)
    _emit(
      'FALLBACK_AT_COMMANDS',
      '[$deviceName] OBEX denegado. Conectando por puerto serie SPP para inyectar con comandos AT (AT+CPBW)...',
      status: AgentStepStatus.retryingSelfHealing,
    );

    final atRes = await tools.executeTool(
      BtTools.toolInjectAt,
      {
        'mac_address': macAddress,
        'contacts_list': sanitizedContacts,
      },
    );

    if (atRes['success'] == true) {
      _emit('AT_EXITO', '[$deviceName] Contactos grabados en la agenda del Nokia vía comandos AT.',
          status: AgentStepStatus.success);
      return {
        'method': 'at_commands',
        'success': true,
        'details': atRes,
      };
    }

    // Si todo falló, reportamos de forma transparente para permitir configuración manual guiada
    _emit(
      'FALLO_PROVISIONAMIENTO',
      '[$deviceName] No se pudo inyectar automáticamente. El usuario puede guardar manualmente el número puente.',
      status: AgentStepStatus.error,
    );

    return {
      'method': 'failed',
      'success': false,
      'error': 'OBEX y comandos AT no respondieron afirmativamente.',
    };
  }

  String _cleanSpecialChars(String text) {
    return text
        .replaceAll('á', 'a')
        .replaceAll('é', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('Á', 'A')
        .replaceAll('É', 'E')
        .replaceAll('Í', 'I')
        .replaceAll('Ó', 'O')
        .replaceAll('Ú', 'U')
        .replaceAll('ñ', 'n')
        .replaceAll('Ñ', 'N')
        .replaceAll(RegExp(r'[^\w\s\(\)\-]'), '');
  }

  // ===========================================================================
  // ORQUESTACIÓN POR LLM EN LA NUBE (GEMINI / OPENAI / CLAUDE / GROQ)
  // ===========================================================================

  static const int _maxLlmTurns = 12;

  static const String _systemInstruction = '''
Eres el Asistente de IA de FamilyMesh. Estás guiando la "Mesa Redonda" para configurar la red familiar.
Tienes herramientas para escanear Bluetooth, inspeccionar capacidades SDP, inyectar contactos vía OBEX vCard o comandos AT, y asignar roles familiares.
Orden: 1) escanea los dispositivos, 2) inspecciona cada uno, 3) asigna los roles familiares, 4) aprovisiona la agenda de los teléfonos básicos (Nokia/KaiOS) con la lista de contactos que te da el usuario.
Si OBEX falla con vCard 3.0 en un Nokia viejo, reintenta con vCard 2.1 CRLF sin acentos; si OBEX sigue fallando y el teléfono tiene puerto serie, usa comandos AT.
No repitas una inyección que ya tuvo éxito. Al terminar, responde con un resumen breve en español.
''';

  /// Ejecuta la Mesa Redonda dejando que el LLM decida el orden de las herramientas.
  /// El resultado se construye a partir de lo que devolvieron las herramientas
  /// (antes se volvía a ejecutar después todo el motor local, duplicando la
  /// inyección de contactos en cada teléfono).
  Future<AgentOnboardingResult> _runWithLlm(
    List<Map<String, String>> familyContacts, {
    int scanDurationSeconds = 3,
  }) async {
    final session = _LlmSession(familyContacts);
    final adapter = _adapterFor(config.provider);
    final userPrompt =
        'Por favor inicia la configuración de la Mesa Redonda (escaneo de ${scanDurationSeconds}s). '
        'Los contactos de la familia son: ${json.encode(familyContacts)}';

    var conversation = adapter.start(userPrompt);
    String finalText = '';

    for (var turn = 0; turn < _maxLlmTurns; turn++) {
      final reply = await adapter.send(this, conversation);
      conversation = reply.conversation;

      if (reply.toolCalls.isEmpty) {
        finalText = reply.text;
        break;
      }

      final results = <_ToolResult>[];
      for (final call in reply.toolCalls) {
        final args = Map<String, dynamic>.from(call.args);
        // Si el modelo olvida la lista de contactos, se completa con la de la familia
        if ((call.name == BtTools.toolInjectObex || call.name == BtTools.toolInjectAt) &&
            args['contacts_list'] is! List) {
          args['contacts_list'] = familyContacts;
        }
        _emit('LLM_TOOL_CALL', 'El Asistente LLM está ejecutando: ${call.name}...',
            data: args, status: AgentStepStatus.toolExecuting);
        final result = await tools.executeTool(call.name, args);
        session.record(call.name, args, result);
        results.add(_ToolResult(call, result));
      }
      conversation = adapter.withToolResults(conversation, results);
    }

    if (finalText.isNotEmpty) {
      _emit('LLM_COMPLETADO', finalText, status: AgentStepStatus.success);
    }
    return session.toResult(finalText);
  }

  _LlmAdapter _adapterFor(AiProvider provider) {
    switch (provider) {
      case AiProvider.gemini:
        return _GeminiAdapter();
      case AiProvider.claude:
        return _ClaudeAdapter();
      case AiProvider.openai:
        return _OpenAiCompatibleAdapter('https://api.openai.com/v1/chat/completions');
      case AiProvider.groq:
        return _OpenAiCompatibleAdapter('https://api.groq.com/openai/v1/chat/completions');
      case AiProvider.localRules:
        throw StateError('El motor local no usa LLM');
    }
  }

  Future<Map<String, dynamic>> _postJson(Uri url, Map<String, String> headers, Map<String, dynamic> body) async {
    final response = await _httpClient
        .post(url, headers: {'Content-Type': 'application/json', ...headers}, body: json.encode(body))
        .timeout(const Duration(seconds: 120));
    if (response.statusCode != 200) {
      throw Exception('Error ${config.provider.name} (${response.statusCode}): ${response.body}');
    }
    return Map<String, dynamic>.from(json.decode(utf8.decode(response.bodyBytes)) as Map);
  }

  void dispose() {
    _eventController.close();
  }
}

// =============================================================================
// ADAPTADORES DE PROVEEDOR PARA EL BUCLE DE HERRAMIENTAS
// =============================================================================

class _ToolCall {
  final String id;
  final String name;
  final Map<String, dynamic> args;
  _ToolCall(this.id, this.name, this.args);
}

class _ToolResult {
  final _ToolCall call;
  final Map<String, dynamic> result;
  _ToolResult(this.call, this.result);
}

class _LlmReply {
  final List<Map<String, dynamic>> conversation;
  final List<_ToolCall> toolCalls;
  final String text;
  _LlmReply(this.conversation, this.toolCalls, this.text);
}

abstract class _LlmAdapter {
  List<Map<String, dynamic>> start(String userPrompt);
  Future<_LlmReply> send(AgentService agent, List<Map<String, dynamic>> conversation);
  List<Map<String, dynamic>> withToolResults(List<Map<String, dynamic>> conversation, List<_ToolResult> results);
}

Map<String, dynamic> _decodeArgs(dynamic raw) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is String && raw.isNotEmpty) {
    try {
      return Map<String, dynamic>.from(json.decode(raw) as Map);
    } catch (_) {}
  }
  return <String, dynamic>{};
}

/// Google Gemini (generateContent). La clave va en cabecera, no en la URL.
class _GeminiAdapter implements _LlmAdapter {
  @override
  List<Map<String, dynamic>> start(String userPrompt) => [
        {
          'role': 'user',
          'parts': [
            {'text': userPrompt}
          ],
        }
      ];

  @override
  Future<_LlmReply> send(AgentService agent, List<Map<String, dynamic>> conversation) async {
    final url = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/${agent.config.model}:generateContent');
    final res = await agent._postJson(url, {'x-goog-api-key': agent.config.apiKey ?? ''}, {
      'system_instruction': {
        'parts': [
          {'text': AgentService._systemInstruction}
        ],
      },
      'contents': conversation,
      'tools': [
        {'function_declarations': agent.tools.geminiToolDeclarations}
      ],
    });
    final content = (res['candidates'] as List?)?.firstOrNull?['content'];
    if (content is! Map) return _LlmReply(conversation, const [], '');
    final parts = (content['parts'] as List?) ?? const [];
    final calls = <_ToolCall>[];
    final text = StringBuffer();
    for (final p in parts) {
      if (p is Map && p['functionCall'] is Map) {
        final fc = p['functionCall'] as Map;
        calls.add(_ToolCall(fc['name'].toString(), fc['name'].toString(), _decodeArgs(fc['args'])));
      } else if (p is Map && p['text'] is String) {
        text.write(p['text']);
      }
    }
    // Se conserva el contenido del modelo tal cual (incluidas las firmas de pensamiento)
    return _LlmReply([...conversation, Map<String, dynamic>.from(content)], calls, text.toString());
  }

  @override
  List<Map<String, dynamic>> withToolResults(List<Map<String, dynamic>> conversation, List<_ToolResult> results) => [
        ...conversation,
        {
          'role': 'user',
          'parts': [
            for (final r in results)
              {
                'functionResponse': {'name': r.call.name, 'response': r.result}
              }
          ],
        }
      ];
}

/// OpenAI y Groq (API compatible de chat completions con herramientas)
class _OpenAiCompatibleAdapter implements _LlmAdapter {
  final String defaultUrl;
  _OpenAiCompatibleAdapter(this.defaultUrl);

  @override
  List<Map<String, dynamic>> start(String userPrompt) => [
        {'role': 'system', 'content': AgentService._systemInstruction},
        {'role': 'user', 'content': userPrompt},
      ];

  @override
  Future<_LlmReply> send(AgentService agent, List<Map<String, dynamic>> conversation) async {
    final base = agent.config.customBaseUrl;
    final url = Uri.parse(base != null && base.isNotEmpty ? base : defaultUrl);
    final res = await agent._postJson(url, {'Authorization': 'Bearer ${agent.config.apiKey ?? ''}'}, {
      'model': agent.config.model,
      'messages': conversation,
      'tools': agent.tools.openAiTools,
    });
    final message = (res['choices'] as List?)?.firstOrNull?['message'];
    if (message is! Map) return _LlmReply(conversation, const [], '');
    final calls = <_ToolCall>[];
    for (final tc in (message['tool_calls'] as List?) ?? const []) {
      final fn = tc['function'];
      if (fn is Map) {
        calls.add(_ToolCall(tc['id'].toString(), fn['name'].toString(), _decodeArgs(fn['arguments'])));
      }
    }
    return _LlmReply(
      [...conversation, Map<String, dynamic>.from(message)],
      calls,
      (message['content'] as String?) ?? '',
    );
  }

  @override
  List<Map<String, dynamic>> withToolResults(List<Map<String, dynamic>> conversation, List<_ToolResult> results) => [
        ...conversation,
        for (final r in results)
          {'role': 'tool', 'tool_call_id': r.call.id, 'content': json.encode(r.result)},
      ];
}

/// Anthropic Claude (Messages API, petición HTTP directa: no hay SDK oficial para Dart)
class _ClaudeAdapter implements _LlmAdapter {
  /// Modelos que admiten el parámetro `fallbacks` (reintento automático en otro
  /// modelo si los filtros de seguridad rechazan la petición)
  static const Set<String> _fallbackModels = {
    'claude-opus-5-5',
    'claude-opus-5',
    'claude-fable-5-1',
    'claude-sonnet-5-5',
  };

  @override
  List<Map<String, dynamic>> start(String userPrompt) => [
        {'role': 'user', 'content': userPrompt},
      ];

  @override
  Future<_LlmReply> send(AgentService agent, List<Map<String, dynamic>> conversation) async {
    final model = agent.config.model;
    final useFallbacks = _fallbackModels.contains(model);
    final res = await agent._postJson(
      Uri.parse('https://api.anthropic.com/v1/messages'),
      {
        'x-api-key': agent.config.apiKey ?? '',
        'anthropic-version': '2023-06-01',
        if (useFallbacks) 'anthropic-beta': 'server-side-fallback-2026-07-01',
      },
      {
        'model': model,
        'max_tokens': 16000,
        'system': AgentService._systemInstruction,
        'tools': agent.tools.claudeTools,
        'messages': conversation,
        if (useFallbacks) 'fallbacks': 'default',
      },
    );

    if (res['stop_reason'] == 'refusal') {
      throw Exception('Claude rechazó la petición (${res['stop_details'] ?? 'sin detalles'})');
    }

    final content = (res['content'] as List?) ?? const [];
    final calls = <_ToolCall>[];
    final text = StringBuffer();
    for (final block in content) {
      if (block is! Map) continue;
      if (block['type'] == 'tool_use') {
        calls.add(_ToolCall(block['id'].toString(), block['name'].toString(), _decodeArgs(block['input'])));
      } else if (block['type'] == 'text') {
        text.write(block['text']);
      }
    }
    // Se devuelve el contenido completo (incluidos los bloques de pensamiento) sin modificar
    return _LlmReply(
      [
        ...conversation,
        {'role': 'assistant', 'content': content},
      ],
      calls,
      text.toString(),
    );
  }

  @override
  List<Map<String, dynamic>> withToolResults(List<Map<String, dynamic>> conversation, List<_ToolResult> results) => [
        ...conversation,
        {
          'role': 'user',
          'content': [
            for (final r in results)
              {
                'type': 'tool_result',
                'tool_use_id': r.call.id,
                'content': json.encode(r.result),
                if (r.result['success'] == false) 'is_error': true,
              }
          ],
        },
      ];
}

/// Acumula lo que devolvieron las herramientas durante la sesión LLM
class _LlmSession {
  final List<Map<String, String>> familyContacts;
  final List<Map<String, dynamic>> discovered = [];
  final Map<String, Map<String, dynamic>> inspected = {};
  final List<Map<String, dynamic>> assignments = [];
  final Map<String, Map<String, dynamic>> provisioned = {};
  final List<String> warnings = [];

  _LlmSession(this.familyContacts);

  void record(String tool, Map<String, dynamic> args, Map<String, dynamic> result) {
    final mac = args['mac_address']?.toString() ?? '';
    switch (tool) {
      case BtTools.toolScanDevices:
        final devices = (result['devices'] as List?) ?? const [];
        discovered
          ..clear()
          ..addAll(devices.map((d) => Map<String, dynamic>.from(d as Map)));
        break;
      case BtTools.toolInspectCapabilities:
        inspected[mac] = result;
        break;
      case BtTools.toolAssignRoles:
        assignments
          ..clear()
          ..addAll(((result['assignments'] as List?) ?? const []).map((a) => Map<String, dynamic>.from(a as Map)));
        if (result['warning_100_percent_iphone'] == true) {
          warnings.add(
              'Caso 100% iPhone detectado: Se aconseja colocar una tarjeta SIM en el Home Hub de casa para emitir los SMS.');
        }
        break;
      case BtTools.toolInjectObex:
      case BtTools.toolInjectAt:
        final previous = provisioned[mac];
        // Un éxito anterior no se sobrescribe con un fallo posterior
        if (previous == null || previous['result']?['success'] != true) {
          provisioned[mac] = {
            'mac_address': mac,
            'method': tool == BtTools.toolInjectObex ? 'obex' : 'at_commands',
            'result': result,
          };
        }
        break;
    }
  }

  AgentOnboardingResult toResult(String summary) {
    final devices = discovered.map((d) {
      final mac = d['address']?.toString() ?? d['mac_address']?.toString() ?? '';
      return {...d, ...?inspected[mac]};
    }).toList();
    final provisionedList = provisioned.values.toList();
    final allOk = provisionedList.every((p) => p['result']?['success'] == true);
    return AgentOnboardingResult(
      success: assignments.isNotEmpty && allOk,
      discoveredDevices: devices,
      roleAssignments: assignments,
      provisionedDevices: provisionedList,
      warnings: warnings,
      summary: summary.isNotEmpty
          ? summary
          : 'Se identificaron ${assignments.length} dispositivos y se aprovisionaron ${provisionedList.length}.',
    );
  }
}
