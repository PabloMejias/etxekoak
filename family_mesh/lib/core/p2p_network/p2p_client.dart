import 'dart:async';
import 'dart:io';

import '../database/database_service.dart';
import '../database/models/group_model.dart';
import '../database/models/message_model.dart';
import '../database/models/node_model.dart';
import '../native_bridge/native_sms_bridge.dart';
import '../security/frame_cipher.dart';
import 'mdns_discovery.dart';
import 'network_models.dart';

/// Modos de conexión del cliente P2P
enum P2PTransportMode {
  none,

  /// WebSocket directo al Hub en el Wi-Fi de casa
  localWebSocket,

  /// WebSocket al Hub a través de un túnel/VPN (p. ej. Tailscale) cuando se está
  /// fuera de casa. Sustituye al WebRTC del plan original, que necesitaba un
  /// servidor de señalización y TURN para funcionar en redes 4G con CGNAT.
  remoteTunnel,
}

/// Estados de ciclo de vida de la conexión P2P
enum P2PConnectionState {
  disconnected,
  discovering,
  connecting,
  connected,
  failed,
}

/// Cliente P2P para smartphones (Padres y Kiosco infantil).
///
/// - Conecta al Home Hub por Wi-Fi local (descubrimiento por baliza) o, fuera de
///   casa, a la dirección remota configurada (IP de Tailscale del Hub).
/// - Todas las tramas van cifradas con la clave familiar obtenida al emparejar por QR.
/// - Sincroniza en los dos sentidos: descarga lo nuevo del Hub (cursor de secuencia
///   del Hub, con paginación) y sube lo escrito sin conexión.
/// - Se reconecta automáticamente con espera exponencial si se cae la conexión.
class P2PClient {
  final String localNodeId;
  final String localName;
  final String role;
  final bool hasSim;
  final String? phone;
  final String? model;

  final DatabaseService _dbService;
  final LocalDiscoveryService _discoveryService;
  final NativeSmsBridge _nativeBridge;
  FrameCipher? _cipher;
  final ReplayGuard _replayGuard = ReplayGuard();

  WebSocket? _socket;
  Completer<bool>? _handshakeCompleter;
  Future<void> _incomingQueue = Future<void>.value();

  P2PConnectionState _connectionState = P2PConnectionState.disconnected;
  P2PTransportMode _activeTransport = P2PTransportMode.none;
  String? _connectedHubAddress;
  String? _hubNodeId;
  String? _lastError;

  // Reconexión automática
  bool autoReconnect;
  bool _manualDisconnect = false;
  bool _disposed = false;
  bool _everConnected = false;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  String? _lastIp;
  int _lastPort = 8765;
  P2PTransportMode _lastTransport = P2PTransportMode.localWebSocket;

  final StreamController<P2PConnectionState> _stateController =
      StreamController<P2PConnectionState>.broadcast();
  final StreamController<FamilyMessage> _incomingMessagesController =
      StreamController<FamilyMessage>.broadcast();
  final StreamController<String> _sosAlertsController = StreamController<String>.broadcast();

  Stream<P2PConnectionState> get connectionStateStream => _stateController.stream;
  Stream<FamilyMessage> get incomingMessages => _incomingMessagesController.stream;
  Stream<String> get sosAlerts => _sosAlertsController.stream;

  P2PConnectionState get state => _connectionState;
  P2PTransportMode get activeTransport => _activeTransport;
  bool get isConnected => _connectionState == P2PConnectionState.connected;
  String? get connectedHubAddress => _connectedHubAddress;
  String? get hubNodeId => _hubNodeId;

  /// Cambia la clave familiar (tras escanear el QR de emparejamiento)
  void updateFamilySecret(String? familySecret) {
    _cipher = familySecret != null ? FrameCipher(familySecret) : null;
  }

  /// Último error comunicado por el Hub (p. ej. nodo no autorizado)
  String? get lastError => _lastError;

  P2PClient({
    required this.localNodeId,
    required this.localName,
    this.role = 'parent',
    this.hasSim = false,
    this.phone,
    this.model,
    String? familySecret,
    this.autoReconnect = true,
    DatabaseService? dbService,
    LocalDiscoveryService? discoveryService,
    NativeSmsBridge? nativeBridge,
  })  : _dbService = dbService ?? DatabaseService(),
        _discoveryService = discoveryService ?? LocalDiscoveryService(),
        _nativeBridge = nativeBridge ?? NativeSmsBridge(),
        _cipher = familySecret != null ? FrameCipher(familySecret) : null;

  // ---------------------------------------------------------------------------
  // AUTO-CONEXIÓN (Wi-Fi local -> dirección remota por túnel)
  // ---------------------------------------------------------------------------

  /// Intenta conectar: IP manual/caché -> Hub descubierto en el Wi-Fi ->
  /// dirección remota (p. ej. la IP de Tailscale del Hub) si se está fuera de casa.
  Future<bool> autoConnect({String? manualHubIp, String? remoteHubAddress, int port = 8765}) async {
    _manualDisconnect = false;
    _setConnectionState(P2PConnectionState.discovering);

    if (manualHubIp != null && manualHubIp.isNotEmpty) {
      if (await connectLocalWebSocket(manualHubIp, port: port)) return true;
    }

    final discoveredHub = await _discoveryService.findFirstHub(timeout: const Duration(seconds: 3));
    if (discoveredHub != null) {
      if (await connectLocalWebSocket(discoveredHub.ipAddress, port: discoveredHub.port)) return true;
    }

    if (remoteHubAddress != null && remoteHubAddress.isNotEmpty) {
      if (await connectLocalWebSocket(remoteHubAddress, port: port, transport: P2PTransportMode.remoteTunnel)) {
        return true;
      }
    }

    _setConnectionState(P2PConnectionState.failed);
    return false;
  }

  // ---------------------------------------------------------------------------
  // CONEXIÓN WEBSOCKET + HANDSHAKE
  // ---------------------------------------------------------------------------

  /// Conecta por WebSocket al Hub y espera la confirmación del handshake.
  /// Devuelve `false` si el Hub rechaza el dispositivo o no responde.
  Future<bool> connectLocalWebSocket(
    String ip, {
    int port = 8765,
    P2PTransportMode transport = P2PTransportMode.localWebSocket,
  }) async {
    _manualDisconnect = false;
    _setConnectionState(P2PConnectionState.connecting);
    await _closeSocket();

    try {
      final socket = await WebSocket.connect('ws://$ip:$port/ws').timeout(const Duration(seconds: 4));
      socket.pingInterval = const Duration(seconds: 20);
      _socket = socket;
      _lastIp = ip;
      _lastPort = port;
      _lastTransport = transport;

      final handshake = Completer<bool>();
      _handshakeCompleter = handshake;

      socket.listen(
        (data) {
          if (data is String) {
            _incomingQueue = _incomingQueue.then((_) => _handleIncomingData(data)).catchError((_) {});
          }
        },
        onDone: () => _handleDisconnect(socket),
        onError: (_) => _handleDisconnect(socket),
        cancelOnError: true,
      );

      await _sendEnvelope(P2PEnvelope(
        type: P2PMessageType.handshake,
        senderNodeId: localNodeId,
        payload: {
          'name': localName,
          'role': role,
          'has_sim': hasSim,
          'battery_percent': 100,
          if (phone != null) 'phone': phone,
          if (model != null) 'model': model,
        },
      ));

      final accepted = await handshake.future.timeout(const Duration(seconds: 5), onTimeout: () => false);
      if (!accepted) {
        await _closeSocket();
        _setConnectionState(P2PConnectionState.failed);
        return false;
      }

      _connectedHubAddress = '$ip:$port';
      _activeTransport = transport;
      _reconnectAttempt = 0;
      _everConnected = true;
      _setConnectionState(P2PConnectionState.connected);

      await requestSync();
      await pushOfflineMessages();
      return true;
    } catch (_) {
      await _closeSocket();
      _setConnectionState(P2PConnectionState.disconnected);
      _scheduleReconnect();
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // TRANSMISIÓN Y SINCRONIZACIÓN
  // ---------------------------------------------------------------------------

  /// Guarda el mensaje y, si hay conexión, lo envía al Hub. Si no la hay, queda
  /// guardado y se subirá automáticamente al reconectar ([pushOfflineMessages]).
  Future<bool> sendMessage(FamilyMessage message) async {
    await _dbService.mergeMessage(message);

    if (isConnected) {
      await _sendEnvelope(P2PEnvelope(
        type: P2PMessageType.chatMessage,
        senderNodeId: localNodeId,
        payload: {'message': message.toJson()},
      ));
      return true;
    }
    return false;
  }

  String get _hubSeqKey => 'hub_seq:${_hubNodeId ?? 'unknown'}';
  String get _pushedSeqKey => 'pushed_seq:${_hubNodeId ?? 'unknown'}';

  /// Pide al Hub los mensajes posteriores al último cursor recibido
  Future<void> requestSync() async {
    final since = int.tryParse(await _dbService.getSyncValue(_hubSeqKey) ?? '') ?? 0;
    await _sendEnvelope(P2PEnvelope(
      type: P2PMessageType.syncRequest,
      senderNodeId: localNodeId,
      payload: {'since_seq': since},
    ));
  }

  /// Sube al Hub los mensajes propios escritos desde la última subida confirmada
  Future<void> pushOfflineMessages() async {
    if (!isConnected) return;
    final since = int.tryParse(await _dbService.getSyncValue(_pushedSeqKey) ?? '') ?? 0;
    final page = await _dbService.getMessagesSinceSeq(since, senderId: localNodeId);
    if (page.messages.isEmpty) return;
    await _sendEnvelope(P2PEnvelope(
      type: P2PMessageType.syncPush,
      senderNodeId: localNodeId,
      payload: {
        'messages': page.messages.map((m) => m.toJson()).toList(),
        'up_to_seq': page.maxSeq,
      },
    ));
  }

  /// Envía al Hub cambios del directorio familiar hechos en este móvil
  /// (aprobar/bloquear en la lista blanca, nuevos contactos, grupos)
  Future<bool> pushDirectoryUpdate({List<FamilyNode> nodes = const [], List<FamilyGroup> groups = const []}) async {
    if (!isConnected) return false;
    await _sendEnvelope(P2PEnvelope(
      type: P2PMessageType.directoryUpdate,
      senderNodeId: localNodeId,
      payload: {
        'nodes': nodes.map((n) => n.toJson()).toList(),
        'groups': groups.map((g) => g.toMap()).toList(),
      },
    ));
    return true;
  }

  /// Reenvía al Hub un SMS recibido en este móvil, pero solo si viene de un hijo
  /// registrado (los SMS personales de los padres nunca salen del teléfono).
  Future<bool> forwardIncomingSms({
    required String sender,
    required String body,
    int? timestamp,
  }) async {
    if (!isConnected) return false;
    final node = await _dbService.findNodeByPhone(sender);
    if (node == null || !(node.isDumbphone || node.role == NodeRole.childKiosk)) return false;
    await _sendEnvelope(P2PEnvelope(
      type: P2PMessageType.smsInbound,
      senderNodeId: localNodeId,
      payload: {'sender': sender, 'body': body, 'timestamp': timestamp},
    ));
    return true;
  }

  /// Dispara una alerta de emergencia SOS a toda la red familiar
  Future<void> sendSosAlert(String childName, String messageText) {
    return _sendEnvelope(P2PEnvelope(
      type: P2PMessageType.sosAlert,
      senderNodeId: localNodeId,
      payload: {
        'child_name': childName,
        'message_text': messageText,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      },
    ));
  }

  Future<void> _sendEnvelope(P2PEnvelope envelope) async {
    final socket = _socket;
    if (socket == null) return;
    final cipher = _cipher;
    try {
      socket.add(cipher != null ? await cipher.seal(envelope) : envelope.encode());
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // PROCESAMIENTO DE MENSAJES RECIBIDOS
  // ---------------------------------------------------------------------------

  Future<void> _handleIncomingData(String rawData) async {
    final cipher = _cipher;
    P2PEnvelope? envelope;
    if (cipher != null && FrameCipher.isSealedFrame(rawData)) {
      envelope = await cipher.open(rawData);
    } else {
      // Tramas en claro: solo se aceptan si no hay clave familiar, salvo los errores
      // de rechazo (el Hub los envía en claro a quien no está emparejado).
      envelope = P2PEnvelope.tryDecode(rawData);
      if (cipher != null && envelope?.type != P2PMessageType.error) return;
    }
    if (envelope == null || !_replayGuard.accept(envelope)) return;

    switch (envelope.type) {
      case P2PMessageType.handshakeAck:
        _hubNodeId = envelope.payload['hub_node_id'] as String? ?? envelope.senderNodeId;
        if (!(_handshakeCompleter?.isCompleted ?? true)) _handshakeCompleter!.complete(true);
        break;

      case P2PMessageType.error:
        _lastError = (envelope.payload['message'] as String?) ?? 'Error del Hub';
        if (envelope.payload['code'] == 'UNAUTHORIZED_NODE') {
          // No tiene sentido reintentar hasta volver a emparejar
          _manualDisconnect = true;
        }
        if (!(_handshakeCompleter?.isCompleted ?? true)) _handshakeCompleter!.complete(false);
        break;

      case P2PMessageType.chatMessage:
        final msgJson = envelope.payload['message'];
        if (msgJson is Map<String, dynamic>) {
          final incoming = FamilyMessage.fromJson(msgJson);
          if (await _dbService.mergeMessage(incoming)) {
            _incomingMessagesController.add(incoming);
          }
        }
        break;

      case P2PMessageType.syncResponse:
        await _applySyncResponse(envelope);
        break;

      case P2PMessageType.syncPushAck:
        final upTo = (envelope.payload['up_to_seq'] as num?)?.toInt();
        if (upTo != null) {
          await _dbService.setSyncValue(_pushedSeqKey, '$upTo');
          await pushOfflineMessages(); // por si quedaban más páginas
        }
        break;

      case P2PMessageType.smsDispatch:
        await _executeSmsDispatchOrder(envelope);
        break;

      case P2PMessageType.sosAlert:
        final childName = (envelope.payload['child_name'] as String?) ?? 'Menor';
        final text = (envelope.payload['message_text'] as String?) ?? 'EMERGENCIA';
        _sosAlertsController.add('$childName: $text');
        break;
    }
  }

  Future<void> _applySyncResponse(P2PEnvelope envelope) async {
    final rawNodes = envelope.payload['nodes'];
    if (rawNodes is List) {
      for (final item in rawNodes) {
        if (item is Map<String, dynamic>) await _dbService.mergeNode(FamilyNode.fromMap(item));
      }
    }
    final rawGroups = envelope.payload['groups'];
    if (rawGroups is List) {
      for (final item in rawGroups) {
        if (item is Map<String, dynamic>) await _dbService.mergeGroup(FamilyGroup.fromMap(item));
      }
    }
    final rawList = envelope.payload['messages'];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map<String, dynamic>) {
          final msg = FamilyMessage.fromJson(item);
          if (await _dbService.mergeMessage(msg)) {
            _incomingMessagesController.add(msg);
          }
        }
      }
    }
    final maxSeq = (envelope.payload['max_seq'] as num?)?.toInt();
    if (maxSeq != null) {
      await _dbService.setSyncValue(_hubSeqKey, '$maxSeq');
    }
    if (envelope.payload['has_more'] == true) {
      await requestSync();
    }
  }

  /// Ejecuta la orden del árbitro para enviar un SMS físico con la SIM de este móvil
  Future<void> _executeSmsDispatchOrder(P2PEnvelope envelope) async {
    final ticketJson = envelope.payload;
    final ticketId = ticketJson['ticket_id'] as String?;
    final targetPhone = ticketJson['target_phone'] as String?;
    final messageText = ticketJson['message_text'] as String?;

    if (ticketId == null || targetPhone == null || messageText == null) return;

    // 1. Aceptación inmediata: el Hub no hará failover mientras enviamos
    await _sendEnvelope(P2PEnvelope(
      type: P2PMessageType.smsAccepted,
      senderNodeId: localNodeId,
      targetNodeId: envelope.senderNodeId,
      payload: {'ticket_id': ticketId},
    ));

    // 2. Envío real (espera la confirmación del módem)
    final result = await _nativeBridge.sendSms(phoneNumber: targetPhone, messageText: messageText);

    // 3. Resultado final
    await _sendEnvelope(P2PEnvelope(
      type: P2PMessageType.smsAck,
      senderNodeId: localNodeId,
      targetNodeId: envelope.senderNodeId,
      payload: {
        'ticket_id': ticketId,
        'success': result.success,
        'uncertain': result.uncertain,
        if (result.error != null) 'reason': result.error,
      },
    ));
  }

  // ---------------------------------------------------------------------------
  // DESCONEXIÓN Y RECONEXIÓN
  // ---------------------------------------------------------------------------

  void _handleDisconnect(WebSocket socket) {
    if (_socket != socket) return; // conexión antigua ya sustituida
    _socket = null;
    _activeTransport = P2PTransportMode.none;
    _connectedHubAddress = null;
    if (!(_handshakeCompleter?.isCompleted ?? true)) _handshakeCompleter!.complete(false);
    _setConnectionState(P2PConnectionState.disconnected);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    // Solo se reintenta una conexión que llegó a funcionar (no cada intento fallido)
    if (!autoReconnect || _manualDisconnect || _disposed || !_everConnected || _lastIp == null) return;
    if (_reconnectTimer?.isActive ?? false) return;
    final seconds = (2 << _reconnectAttempt.clamp(0, 5)).clamp(2, 60);
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: seconds), () {
      if (_manualDisconnect || _disposed || isConnected) return;
      connectLocalWebSocket(_lastIp!, port: _lastPort, transport: _lastTransport);
    });
  }

  Future<void> _closeSocket() async {
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        await socket.close();
      } catch (_) {}
    }
  }

  void disconnect() {
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    _activeTransport = P2PTransportMode.none;
    _connectedHubAddress = null;
    _closeSocket();
    _setConnectionState(P2PConnectionState.disconnected);
  }

  void _setConnectionState(P2PConnectionState newState) {
    if (_connectionState != newState) {
      _connectionState = newState;
      if (!_stateController.isClosed) {
        _stateController.add(newState);
      }
    }
  }

  void dispose() {
    _disposed = true;
    disconnect();
    _stateController.close();
    _incomingMessagesController.close();
    _sosAlertsController.close();
    _discoveryService.dispose();
  }
}
