import 'dart:async';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'core/database/database_service.dart';
import 'core/database/hlc.dart';
import 'core/database/models/group_model.dart';
import 'core/database/models/message_model.dart';
import 'core/database/models/node_model.dart';
import 'core/database/models/sms_context_window_model.dart';
import 'core/native_bridge/native_sms_bridge.dart';
import 'core/p2p_network/hub_server.dart';
import 'core/p2p_network/mdns_discovery.dart';
import 'core/p2p_network/network_models.dart';
import 'core/p2p_network/p2p_client.dart';
import 'core/p2p_network/sms_gateway_arbiter.dart';
import 'core/protocol/usms_codec.dart';
import 'core/protocol/usms_router.dart';
import 'core/runtime/family_runtime.dart';
import 'features/pairing/pairing_screen.dart';
import 'features/child_kiosk/child_kiosk_screen.dart';
import 'features/home_hub/home_hub_screen.dart';
import 'features/onboarding_roundtable/roundtable_screen.dart';
import 'features/parent_chat/parent_chat_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // El núcleo (Hub, cliente P2P, SMS) arranca antes que la interfaz: si el servicio
  // 24/7 lanza el motor sin pantalla tras un reinicio, el Hub funciona igualmente.
  await FamilyRuntime.instance.init();
  runApp(const FamilyMeshApp());
}

class FamilyMeshApp extends StatelessWidget {
  const FamilyMeshApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FamilyMesh',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1E88E5),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1E88E5),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      themeMode: ThemeMode.system,
      home: const DashboardScreen(),
    );
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final FamilyRuntime _runtime = FamilyRuntime.instance;
  DatabaseService get _dbService => _runtime.db;
  NativeSmsBridge get _bridge => _runtime.bridge;
  HlcClock get _clock => _runtime.clock;
  UsmsRouter get _router => _runtime.router;
  final Uuid _uuid = const Uuid();

  int _currentTabIndex = 0;

  // Estados nativos
  bool _isHubRunning = false;
  bool _isIgnoringBattery = false;
  bool _hasSmsCapability = false;
  final List<SmsEvent> _incomingEvents = [];
  StreamSubscription<SmsEvent>? _smsSub;

  // Estados de datos
  List<FamilyNode> _nodes = [];
  List<FamilyGroup> _groups = [];
  List<FamilyMessage> _messages = [];
  List<SmsContextWindow> _contextWindows = [];

  // Estados de protocolo uSMS (Fase 2)
  UsmsRoutingResult? _lastRoutingResult;
  String? _activeSosAlert;

  // Estados de Red P2P y Árbitro de Pasarela SMS (Fase 3)
  LocalDiscoveryService get _discoveryService => _runtime.discovery;
  HubServer get _hubServer => _runtime.hubServer;
  P2PClient get _p2pClient => _runtime.p2pClient;
  HubServer? _boundHub;
  HubServerStatus? _hubStatus;
  P2PConnectionState _clientState = P2PConnectionState.disconnected;
  List<SmsDispatchTicket> _arbiterTickets = [];
  DiscoveredHub? _lastDiscoveredHub;
  String _p2pTestLog = 'Red P2P lista. Hub central en espera.';
  StreamSubscription<HubServerStatus>? _hubStatusSub;
  StreamSubscription<SmsDispatchTicket>? _arbiterTicketSub;
  StreamSubscription<P2PConnectionState>? _clientStateSub;
  StreamSubscription<DiscoveredHub>? _discoverySub;
  StreamSubscription<FamilyMessage>? _p2pMessageSub;
  StreamSubscription<String>? _hubSosSub;
  StreamSubscription<String>? _clientSosSub;
  StreamSubscription<UsmsRoutingResult>? _routingSub;

  // Controladores de formulario de prueba de SMS
  final _phoneController = TextEditingController(text: '+34600123456');
  final _smsTextController = TextEditingController(
    text: '¿A que hora llegas del colegio? ❤️',
  );
  bool _isSending = false;
  String? _lastSendStatus;

  @override
  void initState() {
    super.initState();
    _runtime.addListener(_onRuntimeChanged);
    _bindHubStreams();
    _clientStateSub = _p2pClient.connectionStateStream.listen((state) {
      if (mounted) setState(() => _clientState = state);
    });
    _discoverySub = _discoveryService.discoveredHubs.listen((hub) {
      if (mounted) {
        setState(() {
          _lastDiscoveredHub = hub;
          _p2pTestLog = 'Hub descubierto en Wi-Fi: ${hub.hubName} (${hub.ipAddress}:${hub.port})';
        });
      }
    });
    _p2pMessageSub = _p2pClient.incomingMessages.listen((msg) async {
      await _loadDatabaseData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Mensaje P2P recibido en tiempo real: "${msg.text}"'),
          backgroundColor: Colors.blueAccent,
        ),
      );
    });

    scheduleMicrotask(() {
      if (mounted) {
        _initApp();
      }
    });
  }

  /// Si el runtime sustituye la instancia del Hub (p. ej. al activarlo), se vuelven
  /// a enlazar los flujos de estado y de tickets del árbitro.
  void _bindHubStreams() {
    final hub = _hubServer;
    if (identical(hub, _boundHub)) return;
    _boundHub = hub;
    _hubStatusSub?.cancel();
    _arbiterTicketSub?.cancel();
    _hubSosSub?.cancel();
    _hubStatusSub = hub.onStatusChanged.listen((status) {
      if (mounted) setState(() => _hubStatus = status);
    });
    _arbiterTicketSub = hub.arbiter.ticketUpdates.listen((ticket) {
      if (mounted) {
        setState(() {
          _arbiterTickets = hub.arbiter.allTickets;
        });
      }
    });
    _hubSosSub = hub.onSosAlert.listen((alert) {
      if (mounted) setState(() => _activeSosAlert = alert);
    });
  }

  void _onRuntimeChanged() {
    if (!mounted) return;
    _bindHubStreams();
    setState(() {});
  }

  Future<void> _initApp() async {
    await _loadDatabaseData();
    await _checkNativeStatus();
    _listenToSms();

    if (mounted) {
      setState(() {
        _arbiterTickets = _hubServer.arbiter.allTickets;
      });
    }
  }

  /// Los SMS los procesa el runtime (también con la app cerrada); aquí solo se muestran
  void _listenToSms() {
    _smsSub = _runtime.smsEvents.listen((event) {
      if (mounted) {
        setState(() {
          _incomingEvents.insert(0, event);
        });
      }
    });
    _clientSosSub = _p2pClient.sosAlerts.listen((alert) {
      if (mounted) setState(() => _activeSosAlert = alert);
    });
    _routingSub = _runtime.routingResults.listen((result) async {
      if (!mounted) return;
      setState(() {
        _lastRoutingResult = result;
        if (result.isSos) {
          _activeSosAlert = result.cleanText;
        }
      });
      await _loadDatabaseData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.isSos
                ? '🚨 SOS RECIBIDO: ${result.cleanText}'
                : 'SMS -> ${result.targetGroup?.name ?? "Rechazado"} (${result.type})',
          ),
          backgroundColor: result.isSos
              ? Colors.red[900]
              : result.isAccepted
                  ? Colors.teal[800]
                  : Colors.orange[900],
        ),
      );
    });
  }

  Future<void> _checkNativeStatus() async {
    final running = await _bridge.isHomeHubServiceRunning();
    final battery = await _bridge.isIgnoringBatteryOptimizations();
    final smsCap = await _bridge.hasSmsCapability();

    if (mounted) {
      setState(() {
        _isHubRunning = running;
        _isIgnoringBattery = battery;
        _hasSmsCapability = smsCap;
      });
    }
  }

  Future<void> _loadDatabaseData() async {
    final nodes = await _dbService.getAllNodes();
    final groups = await _dbService.getAllGroups();
    final allMessages = <FamilyMessage>[];
    for (final g in groups) {
      final msgs = await _dbService.getMessagesForGroup(g.id);
      allMessages.addAll(msgs);
    }

    final contexts = <SmsContextWindow>[];
    for (final node in nodes) {
      if (node.role == NodeRole.childDumbphone || node.role == NodeRole.childKiosk) {
        final ctx = await _dbService.getSmsContextForPhone(node.phone);
        if (ctx != null) contexts.add(ctx);
      }
    }

    if (mounted) {
      setState(() {
        _nodes = nodes;
        _groups = groups;
        _messages = allMessages;
        _contextWindows = contexts;
      });
    }
  }

  Future<void> _seedDemoData() async {
    final hlcNow = _clock.now().pack();

    // 1. Nodo Hijo con Nokia 3310 (Solo SMS)
    final childNode = FamilyNode(
      id: 'node_child_lucas',
      name: 'Lucas (Nokia 3310)',
      role: NodeRole.childDumbphone,
      model: 'Nokia 3310',
      capabilities: ['sms'],
      phone: '+34600123456',
      isApproved: true,
      updatedAtHlc: hlcNow,
    );

    // 2. Nodo Padre con Smartphone Android (Gateway SMS)
    final parentNode = FamilyNode(
      id: 'node_parent_carlos',
      name: 'Carlos (Padre)',
      role: NodeRole.parent,
      model: 'Google Pixel 7',
      capabilities: ['sms', 'ble', 'p2p'],
      phone: '+34611223344',
      isApproved: true,
      updatedAtHlc: hlcNow,
    );

    // 3. Nodo Servidor de Casa (Home Hub 24/7)
    final hubNode = FamilyNode(
      id: 'node_home_hub',
      name: 'Servidor Casa (Android Reciclado)',
      role: NodeRole.homeHub,
      model: 'Xiaomi Redmi 9',
      capabilities: ['sms', 'ble', 'p2p', 'crdt_master'],
      phone: '+34622334455',
      isApproved: true,
      updatedAtHlc: hlcNow,
    );

    await _dbService.upsertNode(childNode);
    await _dbService.upsertNode(parentNode);
    await _dbService.upsertNode(hubNode);

    // 4. Grupo "Casa" (shortCode: "1")
    final groupCasa = FamilyGroup(
      id: 'group_casa_family',
      name: 'Casa',
      memberNodeIds: [childNode.id, parentNode.id, hubNode.id],
      shortCode: '1',
      updatedAtHlc: hlcNow,
    );
    await _dbService.upsertGroup(groupCasa);

    // 5. Grupo "Futbol" (shortCode: "f")
    final groupFutbol = FamilyGroup(
      id: 'group_futbol_family',
      name: 'Futbol',
      memberNodeIds: [childNode.id, parentNode.id],
      shortCode: 'f',
      updatedAtHlc: hlcNow,
    );
    await _dbService.upsertGroup(groupFutbol);

    // 6. Ventana de contexto inicial para Lucas (último grupo: Casa)
    await _dbService.updateSmsContext(
      childPhone: childNode.phone,
      childNodeId: childNode.id,
      groupId: groupCasa.id,
      senderId: parentNode.id,
      updatedAtHlc: hlcNow,
    );

    await _loadDatabaseData();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Familia de prueba inicializada (Nokia, Padre, Hub, Grupos Casa/Fútbol)'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  /// Simula la recepción de un SMS desde el dumbphone del niño para probar el enrutador uSMS
  Future<void> _simulateChildSms(String phone, String text) async {
    final event = SmsEvent(
      sender: phone,
      body: text,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );

    setState(() {
      _incomingEvents.insert(0, event);
    });

    final result = await _router.routeIncomingSms(
      senderPhone: phone,
      rawBody: text,
      timestampMillis: event.timestamp,
    );
    // Si este móvil es el Hub, el resultado se difunde a toda la familia (SOS incluido)
    if (_runtime.isHubRunning) {
      await _hubServer.publishRoutingResult(result);
    }

    if (mounted) {
      setState(() {
        _lastRoutingResult = result;
        if (result.isSos) {
          _activeSosAlert = result.cleanText;
        }
      });
      await _loadDatabaseData();
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.isSos
                ? '🚨 ALERTA SOS DETECTADA: ${result.cleanText}'
                : 'Simulación: ${result.reason}',
          ),
          backgroundColor: result.isSos
              ? Colors.red[900]
              : result.isAccepted
                  ? Colors.indigo[800]
                  : Colors.orange[900],
        ),
      );
    }
  }

  Future<void> _handleSendSms() async {
    final phone = _phoneController.text.trim();
    final rawText = _smsTextController.text.trim();

    if (phone.isEmpty || rawText.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Por favor completa el teléfono y el texto')),
      );
      return;
    }

    setState(() {
      _isSending = true;
      _lastSendStatus = null;
    });

    // Formatear texto mediante el códec uSMS para dumbphones
    final selectedGroup = _groups.isNotEmpty ? _groups.first : null;
    final groupName = selectedGroup?.name ?? 'Familia';
    final formattedMessage = UsmsCodec.formatOutgoingMessage(
      groupName: groupName,
      senderName: 'Papa',
      messageText: rawText,
    );

    final result = await _bridge.sendSms(
      phoneNumber: phone,
      messageText: formattedMessage,
    );

    if (mounted) {
      setState(() {
        _isSending = false;
        _lastSendStatus = result.success
            ? 'Enviado correctamente (${result.partsCount} partes)\nTexto: "$formattedMessage"'
            : 'Error: ${result.error}';
      });

      if (result.success) {
        final hlc = _clock.now().pack();
        final msg = FamilyMessage(
          id: _uuid.v4(),
          groupId: selectedGroup?.id ?? 'default_group',
          senderId: 'local_user',
          text: formattedMessage,
          timestampHlc: hlc,
          deliveryStatus: MessageDeliveryStatus.sentSms,
        );
        await _dbService.insertMessage(msg);

        // Actualizar la ventana de contexto para el destinatario si es un hijo
        final targetNode = await _dbService.findNodeByPhone(phone);
        if (targetNode != null && selectedGroup != null) {
          await _dbService.updateSmsContext(
            childPhone: targetNode.phone,
            childNodeId: targetNode.id,
            groupId: selectedGroup.id,
            senderId: 'local_user',
            updatedAtHlc: hlc,
          );
        }

        await _loadDatabaseData();
      }
    }
  }

  Future<void> _toggleHubService() async {
    if (_isHubRunning) {
      await _runtime.disableHubMode();
    } else {
      await _runtime.enableHubMode();
    }
    await _checkNativeStatus();
  }

  Future<void> _openPairing() async {
    final paired = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const PairingScreen()),
    );
    if (!mounted) return;
    setState(() {
      _p2pTestLog = paired == true
          ? 'Emparejado con ${_runtime.identity.hubName ?? "el Hub"}: ${_p2pClient.isConnected ? "conectado" : "conectando..."}'
          : _p2pTestLog;
    });
  }

  @override
  void dispose() {
    _smsSub?.cancel();
    _hubStatusSub?.cancel();
    _arbiterTicketSub?.cancel();
    _clientStateSub?.cancel();
    _discoverySub?.cancel();
    _p2pMessageSub?.cancel();
    _hubSosSub?.cancel();
    _clientSosSub?.cancel();
    _routingSub?.cancel();
    // El Hub y el cliente P2P pertenecen al runtime y siguen vivos sin la pantalla
    _runtime.removeListener(_onRuntimeChanged);
    _phoneController.dispose();
    _smsTextController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Icon(Icons.hub_rounded, color: Colors.blueAccent),
            SizedBox(width: 10),
            Text('FamilyMesh — Red P2P y uSMS'),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () async {
              await _loadDatabaseData();
              await _checkNativeStatus();
            },
            tooltip: 'Refrescar datos',
          ),
        ],
      ),
      body: IndexedStack(
        index: _currentTabIndex,
        children: [
          _buildHardwareTab(),
          _buildP2pTab(),
          _buildDatabaseTab(),
          _buildRolesTab(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentTabIndex,
        onDestinationSelected: (index) => setState(() => _currentTabIndex = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.settings_cell_rounded),
            label: 'Nativo & uSMS',
          ),
          NavigationDestination(
            icon: Icon(Icons.wifi_tethering_rounded),
            label: 'Red P2P & Árbitro',
          ),
          NavigationDestination(
            icon: Icon(Icons.storage_rounded),
            label: 'Base de Datos',
          ),
          NavigationDestination(
            icon: Icon(Icons.group_work_rounded),
            label: 'Roles & Vistas',
          ),
        ],
      ),
    );
  }

  Widget _buildHardwareTab() {
    final smsSegments = UsmsCodec.calculateSegments(_smsTextController.text);

    return ListView(
      padding: const EdgeInsets.all(16.0),
      children: [
        // Banner de Alerta SOS de Emergencia Activa (si existe)
        if (_activeSosAlert != null) ...[
          Container(
            padding: const EdgeInsets.all(16.0),
            decoration: BoxDecoration(
              color: Colors.red[900],
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.red.withValues(alpha: 0.4),
                  blurRadius: 10,
                  spreadRadius: 2,
                )
              ],
            ),
            child: Row(
              children: [
                const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'ALERTA DE EMERGENCIA (SOS)',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _activeSosAlert!,
                        style: const TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _activeSosAlert = null),
                  style: TextButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.red[900],
                  ),
                  child: const Text('Resolver', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],

        // 1. Tarjeta de Simulación uSMS (Fase 2)
        Card(
          elevation: 3,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.indigoAccent, width: 1.5),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.psychology_rounded, color: Colors.indigoAccent, size: 24),
                    SizedBox(width: 8),
                    Text(
                      'Simulador uSMS (Enrutador Dumbphone)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Prueba cómo reacciona el sistema ante SMS reales de un Nokia (Reglas 1, 2, 3 y 4):',
                  style: TextStyle(fontSize: 12, color: Colors.grey[700]),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ElevatedButton.icon(
                      onPressed: () => _simulateChildSms('+34600123456', 'SOS'),
                      icon: const Icon(Icons.emergency, size: 16),
                      label: const Text('1. Probar SOS ("SOS")'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red[800],
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _simulateChildSms('+34600123456', 'Vale, ya salgo'),
                      icon: const Icon(Icons.chat_bubble, size: 16),
                      label: const Text('2. Respuesta Implícita ("Vale, ya salgo")'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.teal[700],
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _simulateChildSms('+34600123456', '1 Ya llegue a casa'),
                      icon: const Icon(Icons.tag, size: 16),
                      label: const Text('3. Prefijo Casa ("1 Ya llegue")'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blue[700],
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _simulateChildSms('+34600123456', 'f: ¡Gol de Mateo!'),
                      icon: const Icon(Icons.sports_soccer, size: 16),
                      label: const Text('4. Prefijo Fútbol ("f: Gol")'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.purple[700],
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _simulateChildSms('+34699000111', 'Hola soy un desconocido'),
                      icon: const Icon(Icons.block, size: 16),
                      label: const Text('5. Probar Cortafuegos (Número Desconocido)'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.grey[800],
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ),
                if (_lastRoutingResult != null) ...[
                  const Divider(height: 24),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _lastRoutingResult!.isSos
                          ? Colors.red.withValues(alpha: 0.1)
                          : _lastRoutingResult!.isAccepted
                              ? Colors.green.withValues(alpha: 0.1)
                              : Colors.orange.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _lastRoutingResult!.isSos
                            ? Colors.red
                            : _lastRoutingResult!.isAccepted
                                ? Colors.green
                                : Colors.orange,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              _lastRoutingResult!.isSos
                                  ? Icons.report_problem
                                  : _lastRoutingResult!.isAccepted
                                      ? Icons.check_circle
                                      : Icons.cancel,
                              color: _lastRoutingResult!.isSos
                                  ? Colors.red
                                  : _lastRoutingResult!.isAccepted
                                      ? Colors.green
                                      : Colors.orange,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Resolución: ${_lastRoutingResult!.type.toUpperCase()}',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Grupo Asignado: ${_lastRoutingResult!.targetGroup?.name ?? "Ninguno (Bloqueado)"}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        Text(
                          'Detalle: ${_lastRoutingResult!.reason ?? ""}',
                          style: TextStyle(fontSize: 12, color: Colors.grey[700]),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // 2. Tarjeta de estado de servicio 24/7 y permisos
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          _isHubRunning ? Icons.cloud_done : Icons.cloud_off,
                          color: _isHubRunning ? Colors.green : Colors.grey,
                          size: 28,
                        ),
                        const SizedBox(width: 12),
                        const Text(
                          'Home Hub 24/7 (Servicio)',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    Switch(
                      value: _isHubRunning,
                      onChanged: (_) => _toggleHubService(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  _isHubRunning
                      ? 'Servicio nativo en primer plano ACTIVO con WakeLock y WifiLock habilitados para evitar que el teléfono duerma.'
                      : 'El servicio 24/7 está detenido. Enciéndelo si este dispositivo actuará como Nodo Central de Casa.',
                  style: TextStyle(fontSize: 13, color: Colors.grey[700]),
                ),
                const Divider(height: 24),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ActionChip(
                      avatar: const Icon(Icons.security, size: 16),
                      label: const Text('Pedir Permisos'),
                      onPressed: () async {
                        await _bridge.requestRequiredPermissions();
                        await _checkNativeStatus();
                      },
                    ),
                    ActionChip(
                      avatar: Icon(
                        _isIgnoringBattery ? Icons.battery_charging_full : Icons.battery_alert,
                        size: 16,
                        color: _isIgnoringBattery ? Colors.green : Colors.orange,
                      ),
                      label: Text(_isIgnoringBattery ? 'Batería Exenta' : 'Eximir de Ahorro Batería'),
                      onPressed: () async {
                        await _bridge.requestIgnoreBatteryOptimizations();
                        await _checkNativeStatus();
                      },
                    ),
                    Chip(
                      avatar: Icon(
                        _hasSmsCapability ? Icons.sim_card : Icons.sim_card_outlined,
                        size: 16,
                        color: _hasSmsCapability ? Colors.green : Colors.grey,
                      ),
                      label: Text(_hasSmsCapability ? 'Telefonía SMS Activa' : 'Sin SIM / Solo Wi-Fi'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // 3. Tarjeta de prueba de envío de SMS con Códec uSMS GSM-7
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.sms_rounded, color: Colors.indigo),
                        SizedBox(width: 8),
                        Text(
                          'Envío SMS hacia Dumbphone',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    Text(
                      '${smsSegments.segments} SMS (${smsSegments.totalChars} chars)',
                      style: TextStyle(color: Colors.grey[600], fontSize: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _phoneController,
                  decoration: const InputDecoration(
                    labelText: 'Teléfono Destino (Hijo / Nokia)',
                    prefixIcon: Icon(Icons.phone),
                    border: OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.phone,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _smsTextController,
                  maxLines: 2,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Mensaje (Soporta emojis y acentos)',
                    prefixIcon: Icon(Icons.message),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Salida GSM-7 procesada: "${UsmsCodec.formatOutgoingMessage(groupName: _groups.isNotEmpty ? _groups.first.name : "Casa", senderName: "Papa", messageText: _smsTextController.text)}"',
                  style: TextStyle(fontSize: 11, color: Colors.grey[600], fontStyle: FontStyle.italic),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _isSending ? null : _handleSendSms,
                    icon: _isSending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send),
                    label: Text(_isSending ? 'Enviando...' : 'Enviar SMS Formateado uSMS'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.indigo,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                if (_lastSendStatus != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _lastSendStatus!,
                    style: TextStyle(
                      color: _lastSendStatus!.contains('Error') ? Colors.red : Colors.green[800],
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // 4. Lista reactiva de SMS entrantes (BroadcastReceiver en vivo)
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.mark_email_unread_rounded, color: Colors.teal),
                        SizedBox(width: 8),
                        Text(
                          'SMS Entrantes (En vivo)',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    Text(
                      '${_incomingEvents.length} recibidos',
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_incomingEvents.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16.0),
                    child: Center(
                      child: Text(
                        'Esperando SMS entrantes...\nEl BroadcastReceiver nativo capturará cualquier SMS aquí.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey[600], fontSize: 13),
                      ),
                    ),
                  )
                else
                  ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _incomingEvents.length,
                    separatorBuilder: (context, index) => const Divider(),
                    itemBuilder: (context, index) {
                      final item = _incomingEvents[index];
                      final date = DateTime.fromMillisecondsSinceEpoch(item.timestamp);
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const CircleAvatar(
                          backgroundColor: Colors.teal,
                          child: Icon(Icons.phone_android, color: Colors.white, size: 18),
                        ),
                        title: Text(item.sender, style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text(item.body),
                        trailing: Text(
                          '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}',
                          style: const TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildP2pTab() {
    final primaryDispatcher = _hubServer.arbiter.getPrimaryDispatcher();
    final candidateNodes = _hubServer.arbiter.registeredNodes;
    final isHubOn = _hubServer.isRunning;
    final hubIp = _hubServer.localIp ?? '127.0.0.1';

    return ListView(
      padding: const EdgeInsets.all(16.0),
      children: [
        // 1. HOME HUB CENTRAL (Microservidor WebSocket & HTTP)
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.router_rounded,
                          color: isHubOn ? Colors.green : Colors.grey,
                          size: 28,
                        ),
                        const SizedBox(width: 10),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Servidor Central de Casa',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                            ),
                            Text(
                              isHubOn ? 'ACTIVO • ws://$hubIp:${_hubServer.port}/ws' : 'DETENIDO • En espera',
                              style: TextStyle(
                                fontSize: 12,
                                color: isHubOn ? Colors.green : Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    FilledButton.tonal(
                      onPressed: () async {
                        if (isHubOn) {
                          await _hubServer.stop();
                        } else {
                          await _runtime.startHub();
                        }
                        setState(() {});
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: isHubOn ? Colors.red.withValues(alpha: 0.2) : Colors.green.withValues(alpha: 0.2),
                        foregroundColor: isHubOn ? Colors.red : Colors.green,
                      ),
                      child: Text(isHubOn ? 'Detener' : 'Iniciar'),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Chip(
                      avatar: const Icon(Icons.people_outline, size: 16),
                      label: Text('Clientes: ${_hubServer.connectedClientsCount}'),
                    ),
                    Chip(
                      avatar: const Icon(Icons.sync_alt_rounded, size: 16),
                      label: Text('Mensajes P2P: ${_hubStatus?.totalMessagesRouted ?? 0}'),
                    ),
                    Chip(
                      avatar: const Icon(Icons.sms_outlined, size: 16),
                      label: Text('SMS Despachados: ${_hubStatus?.totalSmsDispatched ?? 0}'),
                    ),
                    Chip(
                      avatar: const Icon(Icons.wifi_rounded, size: 16),
                      label: const Text('mDNS: _familymesh._tcp'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // 2. ÁRBITRO DE PASARELA SMS (Prevención de Duplicados & Failover 5s)
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.shield_rounded, color: Colors.indigoAccent),
                    SizedBox(width: 8),
                    Text(
                      'Árbitro de Pasarela SMS',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'Garantiza que cuando varios Androids tienen SIM en la familia, un solo móvil envíe el SMS físico al Nokia. Si no confirma en 5 segundos, conmuta automáticamente al siguiente nodo.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.indigo.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.indigoAccent.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.star_rounded, color: Colors.amber),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Nodo Primario Designado:',
                              style: TextStyle(fontSize: 11, color: Colors.grey),
                            ),
                            Text(
                              primaryDispatcher != null
                                  ? '${primaryDispatcher.name} (${primaryDispatcher.isHomeHub ? "Enchufado 24/7" : "${primaryDispatcher.batteryPercent}% batería"})'
                                  : 'Ninguno disponible',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.green.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Text('ACTIVO', style: TextStyle(color: Colors.green, fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text('Dispositivos con SIM en la Familia:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: candidateNodes.map((n) {
                    final isPrimary = n.nodeId == primaryDispatcher?.nodeId;
                    return Chip(
                      avatar: Icon(
                        n.isHomeHub ? Icons.electrical_services_rounded : Icons.phone_android_rounded,
                        size: 16,
                        color: isPrimary ? Colors.amber : Colors.blueGrey,
                      ),
                      label: Text('${n.name} (${n.batteryPercent}%)'),
                      backgroundColor: isPrimary ? Colors.amber.withValues(alpha: 0.15) : null,
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: const Text('Simular Despacho', style: TextStyle(fontSize: 12)),
                        onPressed: () async {
                          final ticket = await _hubServer.arbiter.dispatchSms(
                            targetPhone: '+34600123456',
                            messageText: '[Casa] Papa: Ya salgo para casa',
                            requestingNodeId: 'node_iphone_papa',
                          );
                          if (ticket.assignedNodeId != null) {
                            _hubServer.arbiter.confirmSmsSent(ticket.ticketId, reportingNodeId: ticket.assignedNodeId!);
                          }
                          setState(() {
                            _arbiterTickets = _hubServer.arbiter.allTickets;
                            _p2pTestLog = 'Ticket #${ticket.ticketId.substring(0, 8)} despachado por ${ticket.assignedNodeId}';
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.timer_outlined, size: 16),
                        label: const Text('Probar Failover (5s)', style: TextStyle(fontSize: 12)),
                        onPressed: () async {
                          final dummyNode = SimCandidateNode(
                            nodeId: 'dummy_unresponsive',
                            name: 'Android Lento (No Responde)',
                            hasSim: true,
                            isOnline: true,
                            batteryPercent: 100,
                          );
                          _hubServer.arbiter.registerOrUpdateNode(dummyNode);
                          final ticket = await _hubServer.arbiter.dispatchSms(
                            targetPhone: '+34600123456',
                            messageText: '[Urgente] Aviso con failover',
                            requestingNodeId: 'node_iphone_papa',
                          );
                          setState(() {
                            _arbiterTickets = _hubServer.arbiter.allTickets;
                            _p2pTestLog = 'Ticket #${ticket.ticketId.substring(0, 8)} asignado a ${dummyNode.name}. Esperando 5s para failover automático...';
                          });
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const Text('Registro en Vivo de Despachos (Historial de Tickets):', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                const SizedBox(height: 8),
                if (_arbiterTickets.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    alignment: Alignment.center,
                    child: const Text('Aún no se han generado tickets de SMS.', style: TextStyle(color: Colors.grey, fontSize: 12)),
                  )
                else
                  ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _arbiterTickets.length > 5 ? 5 : _arbiterTickets.length,
                    separatorBuilder: (context, index) => const Divider(height: 8),
                    itemBuilder: (context, index) {
                      final t = _arbiterTickets[index];
                      Color statusColor;
                      String statusText;
                      switch (t.status) {
                        case SmsDispatchStatus.sent:
                          statusColor = Colors.green;
                          statusText = 'ENVIADO';
                          break;
                        case SmsDispatchStatus.assigned:
                          statusColor = Colors.amber;
                          statusText = 'ASIGNADO';
                          break;
                        case SmsDispatchStatus.accepted:
                          statusColor = Colors.lightGreen;
                          statusText = 'ENVIANDO';
                          break;
                        case SmsDispatchStatus.timeout:
                          statusColor = Colors.orange;
                          statusText = 'FAILOVER';
                          break;
                        case SmsDispatchStatus.failed:
                          statusColor = Colors.red;
                          statusText = 'FALLIDO';
                          break;
                        case SmsDispatchStatus.pending:
                          statusColor = Colors.blue;
                          statusText = 'PENDIENTE';
                          break;
                      }

                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(
                          radius: 14,
                          backgroundColor: statusColor.withValues(alpha: 0.2),
                          child: Icon(Icons.sms_rounded, size: 14, color: statusColor),
                        ),
                        title: Text('${t.targetPhone} • ${t.messageText}', maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text('Nodo: ${t.assignedNodeId ?? "Sin asignar"} | Reintentos: ${t.retryCount}'),
                        trailing: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            statusText,
                            style: TextStyle(color: statusColor, fontSize: 10, fontWeight: FontWeight.bold),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // 3. SMARTPHONE CLIENTE P2P (Descubrimiento Wi-Fi / STUN WebRTC)
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.smartphone_rounded,
                          color: _p2pClient.isConnected ? Colors.teal : Colors.grey,
                        ),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Cliente P2P (Smartphone)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                            Text(
                              'Estado: ${_clientState.name} | ${_p2pClient.activeTransport.name}',
                              style: TextStyle(
                                fontSize: 12,
                                color: _p2pClient.isConnected ? Colors.teal : Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (_p2pClient.isConnected)
                      TextButton(
                        onPressed: () {
                          _p2pClient.disconnect();
                          setState(() {});
                        },
                        child: const Text('Desconectar', style: TextStyle(color: Colors.red)),
                      ),
                  ],
                ),
                if (_lastDiscoveredHub != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8.0),
                    child: Text(
                      'Último Hub en red: ${_lastDiscoveredHub!.hubName} (${_lastDiscoveredHub!.ipAddress})',
                      style: const TextStyle(fontSize: 11, color: Colors.teal),
                    ),
                  ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
                    label: Text(
                      _runtime.identity.isPaired
                          ? 'Emparejado con ${_runtime.identity.hubName ?? "Hub"} • Volver a emparejar'
                          : 'Emparejar con el Home Hub (escanear QR)',
                      style: const TextStyle(fontSize: 12),
                    ),
                    onPressed: _openPairing,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonalIcon(
                        icon: const Icon(Icons.wifi_find_rounded, size: 16),
                        label: const Text('Buscar en Wi-Fi (mDNS)', style: TextStyle(fontSize: 12)),
                        onPressed: () async {
                          setState(() => _p2pTestLog = 'Buscando Home Hub en la red local mediante mDNS...');
                          final ok = _runtime.identity.isPaired
                              ? await _runtime.connectToHub()
                              : await _p2pClient.autoConnect(port: _hubServer.port);
                          setState(() {
                            _p2pTestLog = ok
                                ? 'Conectado al Hub por WebSocket local (${_p2pClient.connectedHubAddress})'
                                : (_p2pClient.lastError ??
                                    'No se encontró Hub. Empareja este móvil escaneando el QR del Hub.');
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.chat_bubble_outline_rounded, size: 16),
                        label: const Text('Enviar Mensaje P2P', style: TextStyle(fontSize: 12)),
                        onPressed: () async {
                          final msg = FamilyMessage(
                            id: _uuid.v4(),
                            groupId: _groups.isNotEmpty ? _groups.first.id : 'default_group',
                            senderId: _p2pClient.localNodeId,
                            text: 'Hola desde iPhone por canal P2P!',
                            timestampHlc: _clock.now().toString(),
                          );
                          final sent = await _p2pClient.sendMessage(msg);
                          setState(() {
                            _p2pTestLog = sent
                                ? 'Mensaje P2P enviado y replicado por el Hub.'
                                : 'No conectado: El mensaje se guardó en la DB local.';
                          });
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Consola P2P: $_p2pTestLog',
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDatabaseTab() {
    return ListView(
      padding: const EdgeInsets.all(16.0),
      children: [
        // Sembrar datos de prueba
        ElevatedButton.icon(
          onPressed: _seedDemoData,
          icon: const Icon(Icons.data_saver_on),
          label: const Text('Generar Familia de Prueba (Nokia, Padre, Hub)'),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.blue[700],
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),

        const SizedBox(height: 16),

        // Ventana de Contexto SMS (Fase 2)
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Ventana de Contexto SMS (SmsContextWindow)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    Text('${_contextWindows.length} registros', style: const TextStyle(color: Colors.grey)),
                  ],
                ),
                const Divider(),
                if (_contextWindows.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12.0),
                    child: Text('Sin ventanas de contexto activas.'),
                  )
                else
                  ..._contextWindows.map(
                    (ctx) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const CircleAvatar(
                        backgroundColor: Colors.orange,
                        child: Icon(Icons.sync_alt, color: Colors.white, size: 18),
                      ),
                      title: Text('Hijo: ${ctx.childPhone}'),
                      subtitle: Text('Último Grupo ID: ${ctx.lastGroupId} • Remitente: ${ctx.lastSenderId}'),
                    ),
                  ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // Nodos Familiares
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Dispositivos de la Familia (Nodes)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    Text('${_nodes.length} nodos', style: const TextStyle(color: Colors.grey)),
                  ],
                ),
                const Divider(),
                if (_nodes.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12.0),
                    child: Text('Sin nodos registrados. Pulsa el botón de arriba para sembrar datos.'),
                  )
                else
                  ..._nodes.map(
                    (node) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        node.role == NodeRole.childDumbphone
                            ? Icons.phone_android_sharp
                            : node.role == NodeRole.homeHub
                                ? Icons.home_repair_service
                                : Icons.smartphone,
                        color: Colors.blueAccent,
                      ),
                      title: Text(node.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${node.phone} • ${node.model} • [${node.role}]'),
                      trailing: node.isApproved
                          ? const Chip(
                              label: Text('Aprobado', style: TextStyle(fontSize: 10, color: Colors.green)),
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                            )
                          : const Chip(
                              label: Text('Bloqueado', style: TextStyle(fontSize: 10, color: Colors.red)),
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                            ),
                    ),
                  ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // Grupos Familiares
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Grupos Familiares (Groups)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    Text('${_groups.length} grupos', style: const TextStyle(color: Colors.grey)),
                  ],
                ),
                const Divider(),
                if (_groups.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12.0),
                    child: Text('Sin grupos registrados.'),
                  )
                else
                  ..._groups.map(
                    (g) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const CircleAvatar(child: Icon(Icons.group, size: 18)),
                      title: Text(g.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('Atajo SMS: "${g.shortCode ?? 'sin atajo'}" • ${g.memberNodeIds.length} miembros'),
                    ),
                  ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // Mensajes Registrados
        Card(
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Mensajes Registrados (Messages)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    Text('${_messages.length} mensajes', style: const TextStyle(color: Colors.grey)),
                  ],
                ),
                const Divider(),
                if (_messages.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12.0),
                    child: Text('Sin mensajes aún.'),
                  )
                else
                  ..._messages.map(
                    (m) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.chat_bubble_outline, size: 20),
                      title: Text(m.text),
                      subtitle: Text('HLC: ${m.timestampHlc} • Estado: ${m.deliveryStatus}'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRolesTab() {
    return ListView(
      padding: const EdgeInsets.all(16.0),
      children: [
        const Text(
          'Vistas de Rol para Pruebas (Fases 1 a 5)',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        _buildRoleTile(
          title: 'Servidor Central de Casa (Home Hub)',
          subtitle: 'Modo pantalla negra OLED, métricas de pasarela y código QR.',
          icon: Icons.home_max_rounded,
          color: Colors.black87,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const HomeHubScreen()),
          ),
        ),
        const SizedBox(height: 12),
        _buildRoleTile(
          title: 'Chat de Padres (Smartphones)',
          subtitle: 'Interfaz tipo WhatsApp para chats individuales y de grupo.',
          icon: Icons.chat_rounded,
          color: Colors.teal,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ParentChatScreen()),
          ),
        ),
        const SizedBox(height: 12),
        _buildRoleTile(
          title: 'Asistente "Mesa Redonda"',
          subtitle: 'Configuración automática por Bluetooth de Smartphones y Nokias.',
          icon: Icons.table_restaurant_rounded,
          color: Colors.blueAccent,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const RoundtableScreen()),
          ),
        ),
        const SizedBox(height: 12),
        _buildRoleTile(
          title: 'Modo Kiosco Infantil (Android Reciclado)',
          subtitle: 'Launcher simplificado con 3 botones grandes para niños.',
          icon: Icons.child_care_rounded,
          color: Colors.deepOrange,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ChildKioskScreen()),
          ),
        ),
      ],
    );
  }

  Widget _buildRoleTile({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color,
          foregroundColor: Colors.white,
          child: Icon(icon),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
        onTap: onTap,
      ),
    );
  }
}
