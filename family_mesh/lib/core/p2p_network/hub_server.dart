import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:uuid/uuid.dart';

import '../database/database_service.dart';
import '../database/hlc.dart';
import '../database/models/group_model.dart';
import '../database/models/message_model.dart';
import '../database/models/node_model.dart';
import '../native_bridge/native_sms_bridge.dart';
import '../protocol/usms_codec.dart';
import '../protocol/usms_router.dart';
import '../security/frame_cipher.dart';
import '../security/security_service.dart';
import 'mdns_discovery.dart';
import 'network_models.dart';
import 'sms_gateway_arbiter.dart';

/// Cliente conectado activamente al Home Hub por WebSocket
class ConnectedPeer {
  final String nodeId;
  final String name;
  final String role;
  final bool hasSim;
  final WebSocket socket;
  final bool sealed;
  int batteryPercent;
  int lastSeen;

  ConnectedPeer({
    required this.nodeId,
    required this.name,
    required this.role,
    required this.hasSim,
    required this.socket,
    this.sealed = false,
    this.batteryPercent = 100,
    int? lastSeen,
  }) : lastSeen = lastSeen ?? DateTime.now().millisecondsSinceEpoch;
}

/// Estado de una conexión WebSocket antes y después del handshake
class _SocketSession {
  final WebSocket socket;
  String? nodeId;
  bool sealed = false;
  Future<void> queue = Future<void>.value();

  _SocketSession(this.socket);
}

/// Microservidor WebSocket y HTTP Local embebido para el "Home Hub"
/// Permite sincronización de mensajes en tiempo real entre smartphones en el Wi-Fi de casa,
/// gestiona la lista de nodos y coordina el árbitro de pasarelas SMS.
///
/// Seguridad:
/// - Si se configura [familySecret], todas las tramas WebSocket van cifradas y
///   autenticadas con AES-256-GCM. Solo los móviles emparejados por QR la conocen.
/// - Ningún mensaje se procesa antes de un handshake válido, y el remitente de cada
///   trama queda ligado al nodo autenticado en ese socket (no se puede suplantar).
/// - El portal micro-web exige un enlace personal por nodo (token derivado de la clave).
class HubServer {
  static const int maxHttpBodyBytes = 16384;

  final int port;
  final String hubNodeId;
  final String hubName;
  final bool hasSim;
  final DatabaseService _dbService;
  final SmsGatewayArbiter _arbiter;
  final LocalDiscoveryService _discoveryService;
  final NativeSmsBridge _nativeBridge;
  final HlcClock _clock;
  late final UsmsRouter _router;
  final FrameCipher? _cipher;
  final String _webSecret;
  final ReplayGuard _replayGuard = ReplayGuard();

  HttpServer? _server;
  bool _isRunning = false;
  String? _localIp;

  final Map<String, ConnectedPeer> _peers = {};
  int _messagesRoutedCount = 0;
  int _smsDispatchedCount = 0;

  final StreamController<FamilyMessage> _messageStreamController =
      StreamController<FamilyMessage>.broadcast();
  final StreamController<P2PEnvelope> _envelopeStreamController =
      StreamController<P2PEnvelope>.broadcast();
  final StreamController<HubServerStatus> _statusStreamController =
      StreamController<HubServerStatus>.broadcast();
  final StreamController<String> _sosStreamController = StreamController<String>.broadcast();

  Stream<FamilyMessage> get onMessageReceived => _messageStreamController.stream;
  Stream<P2PEnvelope> get onEnvelopeReceived => _envelopeStreamController.stream;
  Stream<HubServerStatus> get onStatusChanged => _statusStreamController.stream;

  /// Alertas SOS recibidas (para mostrarlas también en la pantalla del propio Hub)
  Stream<String> get onSosAlert => _sosStreamController.stream;

  bool get isRunning => _isRunning;
  String? get localIp => _localIp;
  int get connectedClientsCount => _peers.length;
  List<ConnectedPeer> get connectedPeers => _peers.values.toList();
  SmsGatewayArbiter get arbiter => _arbiter;
  bool get requiresEncryption => _cipher != null;

  HubServer({
    this.port = 8765,
    this.hubNodeId = 'home_hub_server',
    this.hubName = 'Home Hub Central',
    this.hasSim = true,
    String? familySecret,
    DatabaseService? dbService,
    SmsGatewayArbiter? arbiter,
    LocalDiscoveryService? discoveryService,
    NativeSmsBridge? nativeBridge,
    HlcClock? clock,
    UsmsRouter? router,
  })  : _dbService = dbService ?? DatabaseService(),
        _arbiter = arbiter ?? SmsGatewayArbiter(),
        _discoveryService = discoveryService ?? LocalDiscoveryService(),
        _nativeBridge = nativeBridge ?? NativeSmsBridge(),
        _clock = clock ?? HlcClock(localNodeId: hubNodeId),
        _cipher = familySecret != null ? FrameCipher(familySecret) : null,
        _webSecret = familySecret ?? SecurityService.generateFamilySecret() {
    _router = router ?? UsmsRouter(dbService: _dbService, clock: _clock);
    _arbiter.setSenderCallback(_handleArbiterSmsSend);
    _arbiter.setOfflineQueuePersister(
      (queue) => _dbService.replaceSmsOutbox(queue.map((t) => t.toJson()).toList()),
    );
  }

  // ---------------------------------------------------------------------------
  // CICLO DE VIDA DEL SERVIDOR
  // ---------------------------------------------------------------------------

  /// Inicia el servidor HTTP / WebSocket y la baliza de descubrimiento
  Future<bool> start() async {
    if (_isRunning) return true;

    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, port);

      _isRunning = true;
      _localIp = await LocalDiscoveryService.getLocalWifiIp() ?? '127.0.0.1';

      // Registrar el propio Hub como candidato en el Árbitro (solo si de verdad tiene SIM)
      _arbiter.registerOrUpdateNode(SimCandidateNode(
        nodeId: hubNodeId,
        name: hubName,
        hasSim: hasSim,
        isOnline: true,
        isHomeHub: true,
      ));

      // Recuperar los SMS que quedaron en cola antes de un reinicio
      try {
        final saved = await _dbService.loadSmsOutbox();
        if (saved.isNotEmpty) {
          _arbiter.restoreOfflineQueue(saved.map(SmsDispatchTicket.fromJson).toList());
        }
      } catch (_) {}

      _server?.listen(_handleHttpRequest);

      await _discoveryService.startHubBeacon(
        hubId: hubNodeId,
        hubName: hubName,
        port: port,
        hasSim: hasSim,
      );

      _emitStatus();
      return true;
    } catch (e) {
      _isRunning = false;
      return false;
    }
  }

  /// Detiene el servidor y cierra todas las conexiones
  Future<void> stop() async {
    _isRunning = false;
    await _discoveryService.stopHubBeacon();

    for (final peer in _peers.values) {
      try {
        await peer.socket.close();
      } catch (_) {}
    }
    _peers.clear();

    await _server?.close(force: true);
    _server = null;
    _emitStatus();
  }

  // ---------------------------------------------------------------------------
  // PORTAL MICRO-WEB: ENLACES PERSONALES POR NODO
  // ---------------------------------------------------------------------------

  String _webToken(String nodeId) =>
      SecurityService.webAccessToken(nodeId: nodeId, secretKey: _webSecret);

  /// Ruta personal del portal para un nodo (se guarda como marcador en su navegador)
  String webAccessPath(String nodeId) =>
      '/?n=${Uri.encodeQueryComponent(nodeId)}&k=${_webToken(nodeId)}';

  /// URL completa del portal personal de un nodo
  String webAccessUrl(String nodeId) => 'http://${_localIp ?? '127.0.0.1'}:$port${webAccessPath(nodeId)}';

  /// Devuelve el nodo autenticado por los parámetros `n` y `k`, o `null`
  Future<FamilyNode?> _authenticateWeb(Map<String, String> params) async {
    final nodeId = params['n'];
    final token = params['k'];
    if (nodeId == null || token == null) return null;
    if (!SecurityService.fixedTimeEquals(token, _webToken(nodeId))) return null;
    final node = await _dbService.getNodeById(nodeId);
    if (node == null || !node.isApproved) return null;
    return node;
  }

  String _authQuery(FamilyNode node) => 'n=${Uri.encodeQueryComponent(node.id)}&k=${_webToken(node.id)}';

  Future<void> _writeHtml(HttpRequest request, int status, String html) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.html;
    request.response.headers.set('Cache-Control', 'no-store');
    request.response.write(html);
    await request.response.close();
  }

  Future<void> _rejectWeb(HttpRequest request) {
    return _writeHtml(request, HttpStatus.unauthorized, '''
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Acceso restringido</title></head>
<body style="background:#000;color:#f33;font-family:monospace;padding:16px;">
  <h3>Acceso restringido</h3>
  <p>Abre el enlace personal que te dio tu familia (lo encuentran en el Home Hub).</p>
</body></html>
''');
  }

  // ---------------------------------------------------------------------------
  // MANEJO DE PETICIONES HTTP Y UPGRADE A WEBSOCKET
  // ---------------------------------------------------------------------------

  void _handleHttpRequest(HttpRequest request) async {
    try {
      await _routeHttpRequest(request);
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _routeHttpRequest(HttpRequest request) async {
    final path = request.uri.path;

    if (path == '/ws') {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        try {
          final socket = await WebSocketTransformer.upgrade(request);
          _handleWebSocketConnection(socket);
        } catch (_) {
          request.response.statusCode = HttpStatus.badRequest;
          await request.response.close();
        }
      } else {
        request.response.statusCode = HttpStatus.badRequest;
        request.response.write('Se esperaba solicitud de actualización WebSocket');
        await request.response.close();
      }
      return;
    }

    if (path == '/health' || path == '/status') {
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({
        'status': 'online',
        'hub_node_id': hubNodeId,
        'port': port,
        'encrypted': requiresEncryption,
      }));
      await request.response.close();
      return;
    }

    // Ruta /send: el límite de tamaño se comprueba antes que nada (anti-DoS)
    if (path == '/send' && request.method == 'POST') {
      await _handleWebSend(request);
      return;
    }

    final node = await _authenticateWeb(request.uri.queryParameters);
    if (node == null) {
      await _rejectWeb(request);
      return;
    }

    if (path == '/chat') {
      await _handleWebChat(request, node);
      return;
    }

    if (path == '/sos') {
      await raiseSos(
        senderNodeId: node.id,
        senderName: node.name,
        text: 'SOS emitido desde el Portal Micro-Web',
      );
      await _writeHtml(request, HttpStatus.ok, '''
<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>ALERTA SOS</title></head>
<body style="background:#300;color:#f33;font-family:monospace;padding:16px;">
  <h2>*** ALERTA SOS ENVIADA ***</h2>
  <p>Todos los padres han recibido la senal de auxilio inmediata.</p>
  <p><a href="/?${_authQuery(node)}" accesskey="9" style="color:#fff;">[9] Volver al Inicio</a></p>
</body>
</html>
''');
      return;
    }

    // Ruta raíz (menú del portal para feature phones / KaiOS)
    final auth = _authQuery(node);
    await _writeHtml(request, HttpStatus.ok, '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>FamilyMesh Portal Micro-Web</title>
</head>
<body style="background:#000;color:#0f0;font-family:monospace;padding:16px;max-width:480px;">
  <h2>FamilyMesh Home Hub</h2>
  <p>Hola, ${SecurityService.sanitizeHtml(node.name)}</p>
  <p>Estado: ACTIVO | Dispositivos Conectados: ${_peers.length}</p>
  <hr style="border:1px dashed #0f0;">
  <h3>Menu Principal (Usa el teclado numerico):</h3>
  <p><a href="/chat?$auth" accesskey="1" style="color:#0ff;font-size:16px;">[1] Entrar al Chat Familiar</a></p>
  <p><a href="/?$auth" accesskey="2" style="color:#0f0;font-size:16px;">[2] Actualizar Estado</a></p>
  <p><a href="/sos?$auth" accesskey="3" style="color:#f33;font-size:16px;font-weight:bold;">[3] Enviar Alerta SOS</a></p>
  <hr style="border:1px dashed #0f0;">
  <small>FamilyMesh HTML 2.0 - Compatible con KaiOS, Opera Mini y WAP</small>
</body>
</html>
''');
  }

  Future<void> _handleWebChat(HttpRequest request, FamilyNode node) async {
    final groups = await _dbService.getGroupsForNode(node.id);
    if (groups.isEmpty) {
      await _writeHtml(request, HttpStatus.ok,
          '<!DOCTYPE html><html><head><meta charset="utf-8"></head><body>No perteneces a ningun grupo.</body></html>');
      return;
    }
    final requested = request.uri.queryParameters['g'];
    final group = groups.firstWhere((g) => g.id == requested, orElse: () => groups.first);
    final messages = await _dbService.getMessagesForGroup(group.id, limit: 15);
    final auth = _authQuery(node);

    final msgListHtml = StringBuffer();
    if (messages.isEmpty) {
      msgListHtml.write('<li><em>No hay mensajes aún en el grupo.</em></li>');
    } else {
      for (final m in messages) {
        final senderNode = await _dbService.getNodeById(m.senderId);
        final safeSender = SecurityService.sanitizeHtml(senderNode?.name ?? m.senderId);
        final safeText = SecurityService.sanitizeHtml(m.text);
        msgListHtml.write('<li><strong>$safeSender:</strong> $safeText</li>');
      }
    }

    final groupLinks = StringBuffer();
    for (final g in groups) {
      if (g.id == group.id) continue;
      groupLinks.write(
          '<p><a href="/chat?$auth&amp;g=${Uri.encodeQueryComponent(g.id)}" style="color:#ff0;">&gt; ${SecurityService.sanitizeHtml(g.name)}</a></p>');
    }

    await _writeHtml(request, HttpStatus.ok, '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>Chat Familiar - FamilyMesh</title>
</head>
<body style="background:#000;color:#0f0;font-family:monospace;padding:12px;max-width:480px;">
  <h3>--- CHAT FAMILIAR ---</h3>
  <p>Grupo: ${SecurityService.sanitizeHtml(group.name)}</p>
  <ul style="list-style-type:none;padding-left:0;">
    $msgListHtml
  </ul>
  <hr style="border:1px dashed #0f0;">
  <form method="POST" action="/send">
    <input type="hidden" name="group_id" value="${SecurityService.sanitizeHtml(group.id)}">
    <input type="hidden" name="n" value="${SecurityService.sanitizeHtml(node.id)}">
    <input type="hidden" name="k" value="${_webToken(node.id)}">
    <p>Mensaje:<br><input type="text" name="message" size="24" accesskey="m"></p>
    <p><input type="submit" value="Enviar [0]" accesskey="0"></p>
  </form>
  <hr style="border:1px dashed #0f0;">
  $groupLinks
  <p><a href="/chat?$auth&amp;g=${Uri.encodeQueryComponent(group.id)}" accesskey="r" style="color:#0ff;">[r] Recargar Mensajes</a></p>
  <p><a href="/?$auth" accesskey="9" style="color:#ff0;">[9] Volver al Menu Principal</a></p>
</body>
</html>
''');
  }

  Future<void> _handleWebSend(HttpRequest request) async {
    if (request.contentLength > maxHttpBodyBytes) {
      await _rejectTooLarge(request);
      return;
    }

    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
      if (bytes.length > maxHttpBodyBytes) {
        await _rejectTooLarge(request);
        return;
      }
    }

    final params = Uri.splitQueryString(utf8.decode(bytes, allowMalformed: true));
    final node = await _authenticateWeb(params);
    if (node == null) {
      await _rejectWeb(request);
      return;
    }

    final groups = await _dbService.getGroupsForNode(node.id);
    final requestedGroup = params['group_id'];
    final group = groups.where((g) => g.id == requestedGroup).firstOrNull ?? groups.firstOrNull;
    final safeRawText = SecurityService.sanitizeAndTruncateText(params['message']?.trim() ?? '', maxLength: 500);

    if (group != null && safeRawText.isNotEmpty) {
      final newMsg = FamilyMessage(
        id: const Uuid().v4(),
        groupId: group.id,
        senderId: node.id,
        text: safeRawText,
        timestampHlc: _clock.now().pack(),
        deliveryStatus: MessageDeliveryStatus.deliveredP2p,
        rawSmsOrigin: 'web_portal',
      );
      await _dbService.insertMessage(newMsg);
      await publishLocalMessage(newMsg);
    }

    final escapedConfirmation = SecurityService.sanitizeHtml(safeRawText);
    final back = '/chat?${_authQuery(node)}${group != null ? '&amp;g=${Uri.encodeQueryComponent(group.id)}' : ''}';
    await _writeHtml(request, HttpStatus.ok, '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <meta http-equiv="refresh" content="1; url=$back">
  <title>Mensaje Enviado</title>
</head>
<body style="background:#000;color:#0f0;font-family:monospace;padding:12px;">
  <h3>Mensaje Procesado con Exito</h3>
  <p>"$escapedConfirmation"</p>
  <p><a href="$back" accesskey="1" style="color:#0ff;">[1] Volver al Chat</a></p>
</body>
</html>
''');
  }

  Future<void> _rejectTooLarge(HttpRequest request) async {
    request.response.statusCode = HttpStatus.requestEntityTooLarge;
    request.response.headers.contentType = ContentType.text;
    request.response.write('Petición rechazada: tamaño superior al límite permitido (máx 16 KB).');
    await request.response.close();
  }

  // ---------------------------------------------------------------------------
  // MANEJO DE CONEXIÓN WEBSOCKET DE CLIENTES
  // ---------------------------------------------------------------------------

  void _handleWebSocketConnection(WebSocket socket) {
    socket.pingInterval = const Duration(seconds: 20);
    final session = _SocketSession(socket);

    socket.listen(
      (data) {
        if (data is! String) return;
        // Las tramas de un mismo socket se procesan en orden (el handshake
        // siempre termina antes de atender la siguiente trama).
        session.queue = session.queue.then((_) => _onFrame(session, data)).catchError((_) {});
      },
      onDone: () => _handleSocketClosed(session),
      onError: (_) => _handleSocketClosed(session),
      cancelOnError: true,
    );
  }

  Future<void> _onFrame(_SocketSession session, String raw) async {
    P2PEnvelope? envelope;
    if (_cipher != null) {
      if (!FrameCipher.isSealedFrame(raw)) {
        await _rejectAndClose(session, null, 'Dispositivo no emparejado: rechazado por el Cortafuegos de Lista Blanca.');
        return;
      }
      envelope = await _cipher.open(raw);
      if (envelope == null) {
        await _rejectAndClose(session, null, 'Clave familiar incorrecta: rechazado por el Cortafuegos de Lista Blanca.');
        return;
      }
      session.sealed = true;
    } else {
      envelope = P2PEnvelope.tryDecode(raw);
      if (envelope == null) return;
    }

    if (!_replayGuard.accept(envelope)) return;

    if (session.nodeId == null) {
      if (envelope.type != P2PMessageType.handshake) {
        await _rejectAndClose(session, envelope.senderNodeId, 'Se requiere handshake antes de enviar datos.',
            code: 'HANDSHAKE_REQUIRED');
        return;
      }
      await _handleHandshake(session, envelope);
      return;
    }

    // El remitente declarado debe ser el nodo autenticado en este socket
    if (envelope.senderNodeId != session.nodeId) return;

    final peer = _peers[session.nodeId!];
    if (peer != null) peer.lastSeen = DateTime.now().millisecondsSinceEpoch;
    _envelopeStreamController.add(envelope);

    switch (envelope.type) {
      case P2PMessageType.syncRequest:
        await _handleSyncRequest(session, envelope);
        break;
      case P2PMessageType.syncPush:
        await _handleSyncPush(session, envelope);
        break;
      case P2PMessageType.chatMessage:
        final json = envelope.payload['message'];
        if (json is Map<String, dynamic>) {
          await _acceptPeerMessage(session.nodeId!, FamilyMessage.fromJson(json));
          _emitStatus();
        }
        break;
      case P2PMessageType.smsDispatch:
        await _handleSmsDispatchRequest(envelope);
        break;
      case P2PMessageType.smsAccepted:
        final ticketId = envelope.payload['ticket_id'] as String?;
        if (ticketId != null) _arbiter.confirmSmsAccepted(ticketId, reportingNodeId: session.nodeId);
        break;
      case P2PMessageType.smsAck:
        _handleSmsAck(session.nodeId!, envelope);
        break;
      case P2PMessageType.smsInbound:
        await _handleSmsInbound(envelope);
        break;
      case P2PMessageType.directoryUpdate:
        await _handleDirectoryUpdate(session.nodeId!, envelope);
        break;
      case P2PMessageType.sosAlert:
        final node = await _dbService.getNodeById(session.nodeId!);
        await raiseSos(
          senderNodeId: session.nodeId!,
          senderName: (envelope.payload['child_name'] as String?) ?? node?.name ?? 'Menor',
          text: (envelope.payload['message_text'] as String?) ?? 'EMERGENCIA',
        );
        break;
      case P2PMessageType.ping:
        await _send(session, P2PEnvelope(
          type: P2PMessageType.pong,
          senderNodeId: hubNodeId,
          targetNodeId: envelope.senderNodeId,
        ));
        break;
      default:
        break;
    }
  }

  Future<void> _send(_SocketSession session, P2PEnvelope envelope) async {
    final cipher = _cipher;
    final frame = session.sealed && cipher != null ? await cipher.seal(envelope) : envelope.encode();
    try {
      session.socket.add(frame);
    } catch (_) {}
  }

  Future<bool> _sendToPeer(ConnectedPeer peer, P2PEnvelope envelope) async {
    final cipher = _cipher;
    try {
      final frame = peer.sealed && cipher != null ? await cipher.seal(envelope) : envelope.encode();
      peer.socket.add(frame);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _broadcast(P2PEnvelope envelope, {String? excludeNodeId}) async {
    for (final peer in _peers.values.toList()) {
      if (peer.nodeId == excludeNodeId) continue;
      await _sendToPeer(peer, envelope);
    }
  }

  Future<void> _rejectAndClose(_SocketSession session, String? targetNodeId, String message,
      {String code = 'UNAUTHORIZED_NODE'}) async {
    await _send(session, P2PEnvelope(
      type: P2PMessageType.error,
      senderNodeId: hubNodeId,
      targetNodeId: targetNodeId,
      payload: {'code': code, 'message': message},
    ));
    Future.delayed(const Duration(milliseconds: 100), () async {
      try {
        await session.socket.close(WebSocketStatus.policyViolation, 'Nodo no autorizado');
      } catch (_) {}
    });
  }

  Future<void> _handleHandshake(_SocketSession session, P2PEnvelope envelope) async {
    final senderId = envelope.senderNodeId;
    final name = SecurityService.sanitizeAndTruncateText(
        (envelope.payload['name'] as String?) ?? 'Dispositivo', maxLength: 60);
    final requestedRole = (envelope.payload['role'] as String?) ?? NodeRole.parent;
    final peerHasSim = (envelope.payload['has_sim'] as bool?) ?? false;
    final battery = (envelope.payload['battery_percent'] as int?) ?? 100;

    final existingNode = await _dbService.getNodeById(senderId);
    if (existingNode != null && !existingNode.isApproved) {
      await _rejectAndClose(session, senderId, 'Dispositivo bloqueado por el Cortafuegos de Lista Blanca.');
      return;
    }

    if (existingNode == null) {
      if (!session.sealed) {
        // Sin clave familiar solo entran nodos dados de alta y aprobados
        await _rejectAndClose(session, senderId, 'Dispositivo no registrado: rechazado por el Cortafuegos de Lista Blanca.');
        return;
      }
      // Emparejado por QR (conoce la clave familiar): se da de alta automáticamente
      final role = requestedRole == NodeRole.childKiosk ? NodeRole.childKiosk : NodeRole.parent;
      await _dbService.upsertNode(FamilyNode(
        id: senderId,
        name: name,
        role: role,
        model: SecurityService.sanitizeAndTruncateText(
            (envelope.payload['model'] as String?) ?? 'Smartphone', maxLength: 60),
        capabilities: ['p2p', if (peerHasSim) 'sms'],
        phone: (envelope.payload['phone'] as String?) ?? '',
        isApproved: true,
        updatedAtHlc: _clock.now().pack(),
      ));
    }

    // Si el mismo nodo ya tenía otra conexión abierta, se sustituye
    final previous = _peers[senderId];
    if (previous != null && previous.socket != session.socket) {
      try {
        await previous.socket.close(WebSocketStatus.normalClosure, 'Reemplazada por nueva conexión');
      } catch (_) {}
    }

    session.nodeId = senderId;
    _peers[senderId] = ConnectedPeer(
      nodeId: senderId,
      name: existingNode?.name ?? name,
      role: existingNode?.role ?? requestedRole,
      hasSim: peerHasSim,
      socket: session.socket,
      sealed: session.sealed,
      batteryPercent: battery,
    );

    _arbiter.registerOrUpdateNode(SimCandidateNode(
      nodeId: senderId,
      name: existingNode?.name ?? name,
      hasSim: peerHasSim,
      isOnline: true,
      batteryPercent: battery,
    ));

    await _send(session, P2PEnvelope(
      type: P2PMessageType.handshakeAck,
      senderNodeId: hubNodeId,
      targetNodeId: senderId,
      payload: {
        'hub_node_id': hubNodeId,
        'hub_name': hubName,
        'active_sim_primary': _arbiter.getPrimaryDispatcher()?.nodeId,
        'connected_peers': _peers.keys.toList(),
      },
    ));

    _emitStatus();
  }

  void _handleSocketClosed(_SocketSession session) {
    final nodeId = session.nodeId;
    if (nodeId == null) return;
    final peer = _peers[nodeId];
    // Solo se elimina si es esta misma conexión (no una reconexión posterior)
    if (peer != null && peer.socket == session.socket) {
      _peers.remove(nodeId);
      _arbiter.updateNodeConnectivity(nodeId, false);
      _emitStatus();
    }
  }

  // ---------------------------------------------------------------------------
  // SINCRONIZACIÓN CRDT Y MENSAJERÍA EN TIEMPO REAL
  // ---------------------------------------------------------------------------

  /// Responde con los mensajes posteriores al cursor `since_seq` del cliente
  /// (secuencia local del Hub) más el directorio de nodos y grupos.
  Future<void> _handleSyncRequest(_SocketSession session, P2PEnvelope envelope) async {
    final sinceSeq = (envelope.payload['since_seq'] as num?)?.toInt() ?? 0;
    final page = await _dbService.getMessagesSinceSeq(sinceSeq);
    final nodes = await _dbService.getAllNodes();
    final groups = await _dbService.getAllGroups();

    await _send(session, P2PEnvelope(
      type: P2PMessageType.syncResponse,
      senderNodeId: hubNodeId,
      targetNodeId: envelope.senderNodeId,
      payload: {
        'hub_node_id': hubNodeId,
        'messages': page.messages.map((m) => m.toJson()).toList(),
        'max_seq': page.maxSeq,
        'has_more': page.hasMore,
        'nodes': nodes.map((n) => n.toJson()).toList(),
        'groups': groups.map((g) => g.toMap()).toList(),
      },
    ));
  }

  /// Mensajes escritos por el cliente mientras estaba sin conexión
  Future<void> _handleSyncPush(_SocketSession session, P2PEnvelope envelope) async {
    final rawList = envelope.payload['messages'];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map<String, dynamic>) {
          await _acceptPeerMessage(session.nodeId!, FamilyMessage.fromJson(item));
        }
      }
    }
    await _send(session, P2PEnvelope(
      type: P2PMessageType.syncPushAck,
      senderNodeId: hubNodeId,
      targetNodeId: session.nodeId,
      payload: {'up_to_seq': envelope.payload['up_to_seq']},
    ));
    _emitStatus();
  }

  /// Fusiona un mensaje de un móvil. Solo se acepta si su autor es el propio nodo
  /// y solo se retransmite / se envía por SMS si es realmente nuevo (idempotente).
  Future<void> _acceptPeerMessage(String peerNodeId, FamilyMessage message) async {
    if (message.senderId != peerNodeId) return;
    final group = await _dbService.getGroupById(message.groupId);
    if (group != null && !group.memberNodeIds.contains(peerNodeId)) return;

    final sanitized = message.copyWith(
      text: SecurityService.sanitizeAndTruncateText(message.text, maxLength: 2000),
    );
    final isNew = await _dbService.mergeMessage(sanitized);
    if (!isNew) return;
    await publishLocalMessage(sanitized, alreadyFromPeer: peerNodeId);
  }

  /// Difunde un mensaje ya guardado en la base de datos del Hub: lo retransmite a
  /// los smartphones conectados y envía SMS a los dumbphones del grupo.
  Future<void> publishLocalMessage(FamilyMessage message, {String? alreadyFromPeer}) async {
    _messagesRoutedCount++;
    _messageStreamController.add(message);
    await _broadcast(
      P2PEnvelope(
        type: P2PMessageType.chatMessage,
        senderNodeId: hubNodeId,
        payload: {'message': message.toJson()},
      ),
      excludeNodeId: alreadyFromPeer,
    );
    await _checkAndDispatchSmsForGroupMembers(message);
    _emitStatus();
  }

  /// Procesa un SMS entrante (recibido por el Hub o reenviado por un móvil con SIM)
  /// con el enrutador uSMS y difunde el resultado a toda la familia.
  Future<UsmsRoutingResult> ingestIncomingSms({
    required String senderPhone,
    required String body,
    int? timestampMillis,
  }) async {
    final result = await _router.routeIncomingSms(
      senderPhone: senderPhone,
      rawBody: body,
      timestampMillis: timestampMillis,
    );
    await publishRoutingResult(result);
    return result;
  }

  /// Difunde el resultado del enrutador uSMS (mensaje normal o alerta SOS)
  Future<void> publishRoutingResult(UsmsRoutingResult result) async {
    if (!result.isAccepted || result.senderNode == null) return;
    if (result.isSos) {
      await raiseSos(
        senderNodeId: result.senderNode!.id,
        senderName: result.senderNode!.name,
        text: 'Ha enviado SOS por SMS desde ${result.senderNode!.phone}',
        message: result.generatedMessage,
      );
      return;
    }
    final message = result.generatedMessage;
    if (message != null) {
      await publishLocalMessage(message);
    }
  }

  /// Dispara una alerta SOS: aviso inmediato a todos los smartphones conectados y,
  /// además, SMS a todos los padres con número (por si no tienen datos).
  Future<void> raiseSos({
    required String senderNodeId,
    required String senderName,
    required String text,
    FamilyMessage? message,
  }) async {
    var sosMessage = message;
    if (sosMessage == null) {
      final groups = await _dbService.getGroupsForNode(senderNodeId);
      final allGroups = groups.isNotEmpty ? groups : await _dbService.getAllGroups();
      if (allGroups.isNotEmpty) {
        sosMessage = FamilyMessage(
          id: const Uuid().v4(),
          groupId: allGroups.first.id,
          senderId: senderNodeId,
          text: '🚨 [EMERGENCIA SOS] $senderName: $text',
          timestampHlc: _clock.now().pack(),
          deliveryStatus: MessageDeliveryStatus.deliveredP2p,
        );
        await _dbService.insertMessage(sosMessage);
      }
    }

    _sosStreamController.add('$senderName: $text');
    await _broadcast(P2PEnvelope(
      type: P2PMessageType.sosAlert,
      senderNodeId: hubNodeId,
      payload: {
        'child_node_id': senderNodeId,
        'child_name': senderName,
        'message_text': text,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      },
    ));
    if (sosMessage != null) {
      _messageStreamController.add(sosMessage);
      await _broadcast(P2PEnvelope(
        type: P2PMessageType.chatMessage,
        senderNodeId: hubNodeId,
        payload: {'message': sosMessage.toJson()},
      ));
    }

    final smsText = UsmsCodec.sanitizeToGsm7('SOS FamilyMesh: $senderName necesita ayuda. $text');
    final nodes = await _dbService.getAllNodes();
    for (final parent in nodes.where((n) => n.role == NodeRole.parent && n.isApproved && n.phone.isNotEmpty)) {
      if (parent.id == senderNodeId) continue;
      await _arbiter.dispatchSms(
        targetPhone: parent.phone,
        messageText: smsText,
        requestingNodeId: hubNodeId,
      );
    }
    _emitStatus();
  }

  Future<void> _checkAndDispatchSmsForGroupMembers(FamilyMessage message) async {
    final group = await _dbService.getGroupById(message.groupId);
    if (group == null) return;

    final senderNode = await _dbService.getNodeById(message.senderId);
    final senderName = senderNode?.name ?? 'Familia';

    for (final memberId in group.memberNodeIds) {
      if (memberId == message.senderId) continue; // No reenviar al remitente

      final memberNode = await _dbService.getNodeById(memberId);
      if (memberNode == null || !memberNode.isDumbphone || memberNode.phone.isEmpty || !memberNode.isApproved) {
        continue;
      }

      final formattedSms = _formatForDumbphone(group, senderName, message);

      // Ventana de contexto: el niño podrá responder sin códigos a este grupo
      await _dbService.updateSmsContext(
        childPhone: memberNode.phone,
        childNodeId: memberNode.id,
        groupId: group.id,
        senderId: message.senderId,
        updatedAtHlc: _clock.now().pack(),
      );

      await _arbiter.dispatchSms(
        targetPhone: memberNode.phone,
        messageText: formattedSms,
        requestingNodeId: message.senderId,
      );
    }
  }

  String _formatForDumbphone(FamilyGroup group, String senderName, FamilyMessage message) {
    return UsmsCodec.formatOutbound(
      groupName: group.name,
      senderName: senderName,
      content: message.texto,
    );
  }

  /// Un móvil pide enviar un SMS: solo se permite hacia números de la familia
  /// (impide usar el Hub para mandar SMS a números de tarificación especial).
  Future<void> _handleSmsDispatchRequest(P2PEnvelope envelope) async {
    final targetPhone = envelope.payload['target_phone'] as String?;
    final messageText = envelope.payload['message_text'] as String?;
    if (targetPhone == null || messageText == null) return;

    final target = await _dbService.findNodeByPhone(targetPhone);
    if (target == null || !target.isApproved) return;

    await _arbiter.dispatchSms(
      targetPhone: target.phone,
      messageText: UsmsCodec.sanitizeToGsm7(messageText),
      requestingNodeId: envelope.senderNodeId,
    );
  }

  /// Solo un padre aprobado puede modificar el directorio familiar. Los cambios
  /// se fusionan por HLC (LWW) y llegan al resto de móviles en su próxima sincronización.
  Future<void> _handleDirectoryUpdate(String peerNodeId, P2PEnvelope envelope) async {
    final author = await _dbService.getNodeById(peerNodeId);
    if (author == null || !author.isApproved || author.role != NodeRole.parent) return;

    final rawNodes = envelope.payload['nodes'];
    if (rawNodes is List) {
      for (final item in rawNodes) {
        if (item is! Map<String, dynamic>) continue;
        final node = FamilyNode.fromMap(item);
        // Un padre no puede convertir otro dispositivo en Hub ni bloquear al propio Hub
        if (node.role == NodeRole.homeHub || node.id == hubNodeId) continue;
        await _dbService.mergeNode(node);
      }
    }
    final rawGroups = envelope.payload['groups'];
    if (rawGroups is List) {
      for (final item in rawGroups) {
        if (item is Map<String, dynamic>) await _dbService.mergeGroup(FamilyGroup.fromMap(item));
      }
    }
    _emitStatus();
  }

  Future<void> _handleSmsInbound(P2PEnvelope envelope) async {
    final sender = envelope.payload['sender'] as String?;
    final body = envelope.payload['body'] as String?;
    if (sender == null || body == null) return;
    await ingestIncomingSms(
      senderPhone: sender,
      body: body,
      timestampMillis: (envelope.payload['timestamp'] as num?)?.toInt(),
    );
  }

  void _handleSmsAck(String reportingNodeId, P2PEnvelope envelope) {
    final ticketId = envelope.payload['ticket_id'] as String?;
    final success = (envelope.payload['success'] as bool?) ?? false;
    final uncertain = (envelope.payload['uncertain'] as bool?) ?? false;

    if (ticketId != null) {
      if (success) {
        _arbiter.confirmSmsSent(ticketId, reportingNodeId: reportingNodeId);
        _smsDispatchedCount++;
      } else {
        final reason = (envelope.payload['reason'] as String?) ?? 'Error reportado por el nodo';
        _arbiter.reportSmsFailed(ticketId, reason, reportingNodeId: reportingNodeId, retryable: !uncertain);
      }
    }
    _emitStatus();
  }

  // ---------------------------------------------------------------------------
  // EJECUCIÓN DE ORDEN DE SMS POR EL ÁRBITRO
  // ---------------------------------------------------------------------------

  Future<bool> _handleArbiterSmsSend(String targetNodeId, SmsDispatchTicket ticket) async {
    if (targetNodeId == hubNodeId) {
      // El Hub envía el SMS con su propio hardware: acepta al instante y espera
      // el resultado real del módem antes de confirmar o hacer failover.
      _arbiter.confirmSmsAccepted(ticket.ticketId, reportingNodeId: hubNodeId);
      final result = await _nativeBridge.sendSms(
        phoneNumber: ticket.targetPhone,
        messageText: ticket.messageText,
      );
      if (result.success) {
        _arbiter.confirmSmsSent(ticket.ticketId, reportingNodeId: hubNodeId);
        _smsDispatchedCount++;
      } else {
        _arbiter.reportSmsFailed(
          ticket.ticketId,
          result.error ?? 'Fallo del módem del Hub',
          reportingNodeId: hubNodeId,
          retryable: !result.uncertain,
        );
      }
      _emitStatus();
      return true;
    }

    final peer = _peers[targetNodeId];
    if (peer == null) return false;
    return _sendToPeer(peer, P2PEnvelope(
      type: P2PMessageType.smsDispatch,
      senderNodeId: hubNodeId,
      targetNodeId: targetNodeId,
      payload: ticket.toJson(),
    ));
  }

  void _emitStatus() {
    if (!_statusStreamController.isClosed) {
      _statusStreamController.add(HubServerStatus(
        isRunning: _isRunning,
        hubNodeId: hubNodeId,
        hubName: hubName,
        localIp: _localIp,
        port: port,
        connectedClientsCount: _peers.length,
        connectedNodeNames: _peers.values.map((p) => p.name).toList(),
        totalMessagesRouted: _messagesRoutedCount,
        totalSmsDispatched: _smsDispatchedCount,
        activeSimNodesCount: _arbiter.registeredNodes.where((n) => n.hasSim && n.isOnline).length,
        activeSmsPrimaryNode: _arbiter.getPrimaryDispatcher()?.name,
      ));
    }
  }

  void dispose() {
    stop();
    _messageStreamController.close();
    _envelopeStreamController.close();
    _statusStreamController.close();
    _sosStreamController.close();
    _arbiter.dispose();
    _discoveryService.dispose();
  }
}
