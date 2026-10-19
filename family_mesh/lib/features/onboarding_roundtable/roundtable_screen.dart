import 'dart:async';
import 'package:flutter/material.dart';
import '../../ai_orchestrator/agent_service.dart';
import '../../ai_orchestrator/ai_config.dart';
import '../../ai_orchestrator/ai_settings_dialog.dart';
import '../../core/native_bridge/native_sms_bridge.dart';

/// Asistente de Onboarding "Mesa Redonda": Configuración guiada por Bluetooth Clásico y Agente de IA
class RoundtableScreen extends StatefulWidget {
  final NativeSmsBridge? nativeBridge;
  final AgentService? agentService;
  final int scanDurationSeconds;

  const RoundtableScreen({
    super.key,
    this.nativeBridge,
    this.agentService,
    this.scanDurationSeconds = 3,
  });

  @override
  State<RoundtableScreen> createState() => _RoundtableScreenState();
}

class _RoundtableScreenState extends State<RoundtableScreen> {
  late AiConfig _aiConfig;
  late AgentService _agentService;
  StreamSubscription<AgentStepEvent>? _eventsSub;

  bool _isRunning = false;
  String _currentStepText = 'Listo para configurar la red familiar';
  final List<AgentStepEvent> _logs = [];

  List<Map<String, dynamic>> _devices = [];
  List<Map<String, dynamic>> _roleAssignments = [];
  List<Map<String, dynamic>> _provisioned = [];
  List<String> _warnings = [];
  bool _showLogs = false;

  @override
  void initState() {
    super.initState();
    _aiConfig = widget.agentService?.config ?? AiConfig();
    _agentService = widget.agentService ??
        AgentService(
          config: _aiConfig,
          tools: null, // usa NativeSmsBridge por defecto
        );
    _listenEvents();
    _loadAsyncConfig();
  }

  Future<void> _loadAsyncConfig() async {
    if (widget.agentService == null) {
      final loaded = await AiConfig.load();
      if (mounted) {
        setState(() {
          _aiConfig = loaded;
          _agentService = AgentService(config: _aiConfig);
          _listenEvents();
        });
      }
    }
  }

  void _listenEvents() {
    _eventsSub?.cancel();
    _eventsSub = _agentService.eventsStream.listen((event) {
      if (mounted) {
        setState(() {
          _currentStepText = event.message;
          _logs.insert(0, event);
        });
      }
    });
  }

  @override
  void dispose() {
    _eventsSub?.cancel();
    super.dispose();
  }

  Future<void> _startConfiguration() async {
    setState(() {
      _isRunning = true;
      _logs.clear();
      _devices.clear();
      _roleAssignments.clear();
      _provisioned.clear();
      _warnings.clear();
      _currentStepText = 'Iniciando descubrimiento sobre la mesa...';
    });

    // Contactos base de la familia a inyectar en los dumbphones
    final familyContacts = [
      {'name': 'Familia', 'phone': '+34600111222'},
      {'name': 'Papa', 'phone': '+34600333444'},
      {'name': 'Mama', 'phone': '+34600555666'},
    ];

    try {
      final result = await _agentService.runRoundtableOnboarding(
        familyContacts: familyContacts,
        scanDurationSeconds: widget.scanDurationSeconds,
      );

      if (mounted) {
        setState(() {
          _isRunning = false;
          _devices = result.discoveredDevices;
          _roleAssignments = result.roleAssignments;
          _provisioned = result.provisionedDevices;
          _warnings = result.warnings;
          _currentStepText = result.summary;
        });

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('¡Mesa Redonda completada exitosamente!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isRunning = false;
          _currentStepText = 'Error en el proceso: $e';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  void _openAiSettings() {
    showDialog(
      context: context,
      builder: (ctx) => AiSettingsDialog(
        initialConfig: _aiConfig,
        onSaved: (newConfig) {
          setState(() {
            _aiConfig = newConfig;
            _agentService = AgentService(config: _aiConfig);
            _listenEvents();
          });
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Asistente Mesa Redonda'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Ajustes de IA',
            onPressed: _openAiSettings,
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Cabecera interactiva
            Card(
              elevation: 2,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.all(20.0),
                child: Column(
                  children: [
                    Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          width: 100,
                          height: 100,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _isRunning
                                ? Colors.blue.withAlpha(30)
                                : Colors.teal.withAlpha(20),
                          ),
                        ),
                        Icon(
                          _isRunning
                              ? Icons.bluetooth_searching
                              : Icons.table_restaurant_rounded,
                          size: 54,
                          color: _isRunning ? Colors.blueAccent : Colors.teal,
                        ),
                        if (_isRunning)
                          const SizedBox(
                            width: 90,
                            height: 90,
                            child: CircularProgressIndicator(strokeWidth: 3),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Mesa Redonda Familiar',
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Pon todos los teléfonos (smartphones y dumbphones) encima de la mesa. El Asistente los descubrirá por Bluetooth, asignará roles e inyectará la agenda sin cables.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: Colors.grey),
                    ),
                    const SizedBox(height: 14),
                    // Etiqueta del motor de IA activo
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.grey.withAlpha(30),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _aiConfig.provider == AiProvider.localRules
                                ? Icons.memory
                                : Icons.cloud_done_rounded,
                            size: 16,
                            color: Colors.blueAccent,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _aiConfig.provider.displayName,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    // BOTÓN CENTRAL PRINCIPAL (Paso 5.1 / PLAN_MAESTRO)
                    ElevatedButton.icon(
                      onPressed: _isRunning ? null : _startConfiguration,
                      icon: Icon(_isRunning ? Icons.hourglass_top : Icons.play_arrow_rounded),
                      label: Text(
                        _isRunning ? 'Configurando...' : 'Configurar Familia',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 16),

            // Estado actual
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(15),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.grey.withAlpha(40)),
              ),
              child: Row(
                children: [
                  Icon(
                    _isRunning ? Icons.sync : Icons.info_outline,
                    size: 20,
                    color: _isRunning ? Colors.blue : Colors.grey,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _currentStepText,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                  ),
                  IconButton(
                    icon: Icon(_showLogs ? Icons.terminal : Icons.terminal_outlined),
                    tooltip: 'Ver consola de IA',
                    onPressed: () => setState(() => _showLogs = !_showLogs),
                  ),
                ],
              ),
            ),

            // Consola de eventos en tiempo real
            if (_showLogs && _logs.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                height: 180,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E1E),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: ListView.builder(
                  itemCount: _logs.length,
                  itemBuilder: (context, index) {
                    final item = _logs[index];
                    Color logColor = Colors.white70;
                    if (item.status == AgentStepStatus.success) logColor = Colors.greenAccent;
                    if (item.status == AgentStepStatus.retryingSelfHealing) {
                      logColor = Colors.orangeAccent;
                    }
                    if (item.status == AgentStepStatus.error) logColor = Colors.redAccent;

                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2.0),
                      child: Text(
                        '▸ [${item.stepName}] ${item.message}',
                        style: TextStyle(
                          color: logColor,
                          fontSize: 11,
                          fontFamily: 'monospace',
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],

            // Alerta si es Familia 100% iPhone sin SIM en Home Hub (Paso 5.1 / PLAN_MAESTRO)
            if (_warnings.isNotEmpty) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.amber.withAlpha(30),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.amber),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 28),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Aviso de Topología Familiar:',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _warnings.first,
                            style: const TextStyle(fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // Lista de dispositivos configurados
            if (_roleAssignments.isNotEmpty) ...[
              const SizedBox(height: 20),
              Row(
                children: [
                  const Icon(Icons.devices_rounded, size: 20, color: Colors.blueAccent),
                  const SizedBox(width: 8),
                  Text(
                    'Dispositivos Asignados (${_roleAssignments.length})',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ...List.generate(_roleAssignments.length, (index) {
                final item = _roleAssignments[index];
                final role = item['role']?.toString() ?? '';
                final name = item['name']?.toString() ?? 'Dispositivo';
                final level = item['level']?.toString() ?? '';
                final desc = item['role_description']?.toString() ?? '';

                IconData devIcon = Icons.phone_android;
                Color badgeColor = Colors.blue;

                if (role.startsWith('child_nokia')) {
                  devIcon = Icons.dialpad_rounded; // estilo dumbphone
                  badgeColor = Colors.teal;
                } else if (role == 'child_kaios') {
                  devIcon = Icons.phone_iphone;
                  badgeColor = Colors.indigo;
                } else if (role == 'home_hub') {
                  devIcon = Icons.router_rounded;
                  badgeColor = Colors.deepPurple;
                } else if (role.contains('ios')) {
                  devIcon = Icons.phone_iphone;
                  badgeColor = Colors.blueGrey;
                }

                // Comprobar si fue aprovisionado
                final isProv = _provisioned.any((p) => p['name'] == name && p['result']?['success'] == true);

                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: badgeColor.withAlpha(30),
                      child: Icon(devIcon, color: badgeColor),
                    ),
                    title: Text(name, style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text(desc, style: const TextStyle(fontSize: 12)),
                    trailing: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Chip(
                          label: Text(level, style: const TextStyle(fontSize: 11, color: Colors.white)),
                          backgroundColor: badgeColor,
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                        ),
                        if (isProv)
                          const Text(
                            'Agenda OK ✓',
                            style: TextStyle(fontSize: 10, color: Colors.green, fontWeight: FontWeight.bold),
                          ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }
}
