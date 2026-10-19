import 'dart:async';

import 'package:flutter/foundation.dart';

import '../database/database_service.dart';
import '../database/hlc.dart';
import '../database/models/node_model.dart';
import '../native_bridge/native_sms_bridge.dart';
import '../p2p_network/hub_server.dart';
import '../p2p_network/mdns_discovery.dart';
import '../p2p_network/p2p_client.dart';
import '../protocol/usms_router.dart';
import 'family_identity.dart';

/// Núcleo de la app independiente de la interfaz.
///
/// Se inicializa en `main()` antes de `runApp`, así que también funciona cuando el
/// motor Flutter lo arranca el servicio 24/7 sin pantalla (Home Hub tras un reinicio):
/// - Si el modo Hub está activo, levanta el servidor y procesa los SMS entrantes.
/// - Si el móvil está emparejado con un Hub, se conecta y reenvía los SMS de los hijos.
class FamilyRuntime extends ChangeNotifier {
  FamilyRuntime._();
  static final FamilyRuntime instance = FamilyRuntime._();

  final DatabaseService db = DatabaseService();
  final NativeSmsBridge bridge = NativeSmsBridge();
  final LocalDiscoveryService discovery = LocalDiscoveryService();

  late FamilyIdentity identity;
  late HlcClock clock;
  late UsmsRouter router;
  HubServer? _hubServer;
  P2PClient? _p2pClient;

  bool _initialized = false;
  bool _deviceHasSim = false;
  bool _hubStarting = false;
  StreamSubscription<SmsEvent>? _smsSub;
  final List<SmsEvent> _unforwardedSms = [];

  final StreamController<SmsEvent> _smsEvents = StreamController<SmsEvent>.broadcast();
  final StreamController<UsmsRoutingResult> _routingResults = StreamController<UsmsRoutingResult>.broadcast();

  /// SMS recibidos en este dispositivo (para mostrarlos en la consola)
  Stream<SmsEvent> get smsEvents => _smsEvents.stream;

  /// Resultados del enrutador uSMS cuando este dispositivo es el Hub
  Stream<UsmsRoutingResult> get routingResults => _routingResults.stream;

  bool get isInitialized => _initialized;
  bool get isHubRunning => _hubServer?.isRunning ?? false;

  HubServer get hubServer => _hubServer ??= _buildHubServer();
  P2PClient get p2pClient => _p2pClient ??= _buildClient();

  Future<void> init() async {
    if (_initialized) return;
    identity = await FamilyIdentity.load();
    clock = HlcClock(localNodeId: identity.nodeId);
    router = UsmsRouter(dbService: db, clock: clock);
    _deviceHasSim = await bridge.hasSmsCapability();
    _initialized = true;

    _listenToSms();
    // SMS que llegaron con la app cerrada
    for (final event in await bridge.drainPendingSms()) {
      await _handleSms(event);
    }

    if (await bridge.isHubModeEnabled()) {
      await startHub();
    } else if (identity.isPaired) {
      unawaited(connectToHub());
    }
  }

  HubServer _buildHubServer() {
    return HubServer(
      hubNodeId: identity.nodeId,
      hubName: identity.deviceName,
      hasSim: false, // se actualiza en startHub() con la capacidad real del teléfono
      familySecret: identity.familySecret,
      dbService: db,
      discoveryService: discovery,
      nativeBridge: bridge,
      clock: clock,
      router: router,
    );
  }

  P2PClient _buildClient() {
    final client = P2PClient(
      localNodeId: identity.nodeId,
      localName: identity.deviceName,
      role: NodeRole.parent,
      // Un Android de padre con SIM se ofrece como pasarela SMS de respaldo
      hasSim: _deviceHasSim,
      familySecret: identity.familySecret,
      dbService: db,
      discoveryService: discovery,
      nativeBridge: bridge,
    );
    client.connectionStateStream.listen((state) {
      if (state == P2PConnectionState.connected) _flushUnforwardedSms();
      notifyListeners();
    });
    return client;
  }

  // ---------------------------------------------------------------------------
  // MODO HOME HUB
  // ---------------------------------------------------------------------------

  /// Activa el modo Hub de forma persistente (servicio 24/7 + servidor)
  Future<bool> enableHubMode() async {
    await bridge.requestIgnoreBatteryOptimizations();
    await bridge.startHomeHubService();
    return startHub();
  }

  Future<void> disableHubMode() async {
    await bridge.stopHomeHubService();
    await _hubServer?.stop();
    notifyListeners();
  }

  /// Levanta el servidor del Hub con la clave familiar y la SIM real del teléfono
  Future<bool> startHub() async {
    if (isHubRunning || _hubStarting) return isHubRunning;
    _hubStarting = true;
    try {
      final secret = await identity.ensureFamilySecret();
      final hasSim = await bridge.hasSmsCapability();
      final previous = _hubServer;
      if (previous == null || previous.hasSim != hasSim || !previous.requiresEncryption) {
        previous?.dispose();
        _hubServer = HubServer(
          hubNodeId: identity.nodeId,
          hubName: identity.deviceName,
          hasSim: hasSim,
          familySecret: secret,
          dbService: db,
          discoveryService: discovery,
          nativeBridge: bridge,
          clock: clock,
          router: router,
        );
      }

      // El propio Hub figura en el directorio familiar
      if (await db.getNodeById(identity.nodeId) == null) {
        await db.upsertNode(FamilyNode(
          id: identity.nodeId,
          name: identity.deviceName,
          role: NodeRole.homeHub,
          model: 'Home Hub',
          capabilities: ['p2p', 'crdt_master', if (hasSim) 'sms'],
          phone: '',
          isApproved: true,
          updatedAtHlc: clock.now().pack(),
        ));
      }

      final ok = await _hubServer!.start();
      notifyListeners();
      if (ok) _flushUnforwardedSms();
      return ok;
    } finally {
      _hubStarting = false;
    }
  }

  /// Contenido del QR de emparejamiento que muestra el Hub
  Future<String?> pairingUri() async {
    final secret = identity.familySecret;
    if (secret == null) return null;
    final ip = hubServer.localIp ?? await LocalDiscoveryService.getLocalWifiIp() ?? '127.0.0.1';
    return PairingPayload(
      hubId: identity.nodeId,
      hubName: identity.deviceName,
      ip: ip,
      port: hubServer.port,
      familySecret: secret,
      remoteAddress: identity.remoteAddress,
    ).toUri();
  }

  // ---------------------------------------------------------------------------
  // MODO CLIENTE (móvil de padre / kiosco)
  // ---------------------------------------------------------------------------

  /// Aplica el QR escaneado y se conecta al Hub de la familia
  Future<bool> pair(String scanned) async {
    final payload = PairingPayload.tryParse(scanned);
    if (payload == null) return false;
    await identity.applyPairing(payload);
    p2pClient.updateFamilySecret(payload.familySecret);
    notifyListeners();
    return connectToHub();
  }

  Future<bool> connectToHub() async {
    if (!identity.isPaired) return false;
    final ok = await p2pClient.autoConnect(
      manualHubIp: identity.hubIp,
      remoteHubAddress: identity.remoteAddress,
      port: identity.hubPort,
    );
    notifyListeners();
    return ok;
  }

  // ---------------------------------------------------------------------------
  // SMS ENTRANTES
  // ---------------------------------------------------------------------------

  void _listenToSms() {
    _smsSub ??= bridge.incomingSmsStream.listen(_handleSms, onError: (_) {});
  }

  Future<void> _handleSms(SmsEvent event) async {
    _smsEvents.add(event);
    if (isHubRunning) {
      final result = await hubServer.ingestIncomingSms(
        senderPhone: event.sender,
        body: event.body,
        timestampMillis: event.timestamp,
      );
      _routingResults.add(result);
      return;
    }
    if (_p2pClient?.isConnected ?? false) {
      await p2pClient.forwardIncomingSms(sender: event.sender, body: event.body, timestamp: event.timestamp);
      return;
    }
    // Ni Hub ni conexión: se guarda y se reenvía al reconectar
    if (_unforwardedSms.length < 200) _unforwardedSms.add(event);
  }

  void _flushUnforwardedSms() {
    if (_unforwardedSms.isEmpty) return;
    final pending = List<SmsEvent>.from(_unforwardedSms);
    _unforwardedSms.clear();
    for (final event in pending) {
      _handleSms(event);
    }
  }
}
