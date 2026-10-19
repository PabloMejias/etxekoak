import 'dart:async';
import 'network_models.dart';

/// Información de un nodo capaz de enviar SMS físicos en la red familiar
class SimCandidateNode {
  final String nodeId;
  final String name;
  final bool hasSim;
  bool isOnline;
  final bool isHomeHub;
  int batteryPercent;
  int lastSeen;

  SimCandidateNode({
    required this.nodeId,
    required this.name,
    required this.hasSim,
    this.isOnline = true,
    this.isHomeHub = false,
    this.batteryPercent = 100,
    int? lastSeen,
  }) : lastSeen = lastSeen ?? DateTime.now().millisecondsSinceEpoch;

  /// Puntuación de idoneidad: Home Hub enchufado tiene la mayor prioridad
  int get priorityScore {
    if (!hasSim || !isOnline) return -1;
    int score = 100;
    if (isHomeHub) score += 1000; // Preferir el servidor de casa por estar conectado a corriente
    score += batteryPercent; // Preferir dispositivos con mayor nivel de batería
    return score;
  }
}

/// Callback para delegar la orden física de envío de SMS a un nodo conectado.
/// Devuelve `false` si la orden ni siquiera pudo transmitirse al nodo.
typedef SmsSenderCallback = Future<bool> Function(String targetNodeId, SmsDispatchTicket ticket);

/// Callback para persistir la cola offline (SMS aún no asignados a ningún nodo)
typedef OfflineQueuePersister = Future<void> Function(List<SmsDispatchTicket> queue);

/// Árbitro de Pasarela SMS
///
/// Evita SMS duplicados cuando hay varios Android con SIM en la familia:
/// 1. Asigna el envío a un único nodo y espera su **aceptación** durante
///    [failoverTimeout] (5 s). Si no la confirma, hace failover al siguiente nodo.
/// 2. Una vez aceptado, NO se reasigna por tiempo: el envío real por la red móvil
///    puede tardar bastante y reasignarlo provocaría un SMS duplicado. Solo se
///    reintenta en otro nodo si el asignado informa de un fallo explícito.
/// 3. Cada nodo se intenta como máximo una vez por ticket (sin bucles infinitos).
class SmsGatewayArbiter {
  final Duration failoverTimeout;
  final Duration completionTimeout;
  final int maxRetainedTickets;
  final Map<String, SimCandidateNode> _simNodes = {};
  final Map<String, SmsDispatchTicket> _tickets = {};
  final Map<String, Timer> _activeTimers = {};
  final List<SmsDispatchTicket> _offlineQueue = [];

  SmsSenderCallback? _smsSenderCallback;
  OfflineQueuePersister? _queuePersister;

  final StreamController<SmsDispatchTicket> _ticketUpdatesController =
      StreamController<SmsDispatchTicket>.broadcast();

  Stream<SmsDispatchTicket> get ticketUpdates => _ticketUpdatesController.stream;
  List<SmsDispatchTicket> get allTickets => _tickets.values.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  List<SimCandidateNode> get registeredNodes => _simNodes.values.toList();
  List<SmsDispatchTicket> get offlineQueue => List.unmodifiable(_offlineQueue);

  SmsGatewayArbiter({
    Duration? failoverTimeout,
    Duration? completionTimeout,
    this.maxRetainedTickets = 200,
    SmsSenderCallback? smsSenderCallback,
  })  : failoverTimeout = failoverTimeout ?? const Duration(seconds: 5),
        completionTimeout = completionTimeout ?? const Duration(seconds: 120) {
    _smsSenderCallback = smsSenderCallback;
  }

  void setSenderCallback(SmsSenderCallback callback) {
    _smsSenderCallback = callback;
  }

  void setOfflineQueuePersister(OfflineQueuePersister persister) {
    _queuePersister = persister;
  }

  // ---------------------------------------------------------------------------
  // GESTIÓN DE CANDIDATOS CON SIM
  // ---------------------------------------------------------------------------

  /// Registra o actualiza el estado de un nodo con SIM en la red
  void registerOrUpdateNode(SimCandidateNode node) {
    _simNodes[node.nodeId] = node;
    _processOfflineQueue();
  }

  /// Elimina un nodo candidato (p. ej. al desemparejar un móvil)
  void unregisterNode(String nodeId) {
    _simNodes.remove(nodeId);
  }

  /// Actualiza el estado online/offline de un nodo
  void updateNodeConnectivity(String nodeId, bool isOnline) {
    final existing = _simNodes[nodeId];
    if (existing != null) {
      existing.isOnline = isOnline;
      existing.lastSeen = DateTime.now().millisecondsSinceEpoch;
      if (isOnline) _processOfflineQueue();
    }
  }

  /// Retorna el nodo primario designado actualmente para despachar SMS
  SimCandidateNode? getPrimaryDispatcher() {
    final available = getAvailableNodesSorted();
    return available.isNotEmpty ? available.first : null;
  }

  /// Retorna una lista ordenada de nodos disponibles, excluyendo los indicados
  List<SimCandidateNode> getAvailableNodesSorted({String? excludeNodeId, Set<String> excludeNodeIds = const {}}) {
    return _simNodes.values
        .where((n) =>
            n.hasSim &&
            n.isOnline &&
            n.nodeId != excludeNodeId &&
            !excludeNodeIds.contains(n.nodeId))
        .toList()
      ..sort((a, b) => b.priorityScore.compareTo(a.priorityScore));
  }

  // ---------------------------------------------------------------------------
  // DESPACHO DE SMS Y PREVENCIÓN DE DUPLICADOS
  // ---------------------------------------------------------------------------

  /// Solicita el despacho de un SMS evitando duplicados
  Future<SmsDispatchTicket> dispatchSms({
    required String targetPhone,
    required String messageText,
    required String requestingNodeId,
  }) async {
    final ticket = SmsDispatchTicket(
      targetPhone: targetPhone,
      messageText: messageText,
      requestingNodeId: requestingNodeId,
      status: SmsDispatchStatus.pending,
    );

    _tickets[ticket.ticketId] = ticket;
    _pruneTickets();
    _emitTicketUpdate(ticket);

    final primary = getPrimaryDispatcher();
    if (primary == null) {
      _enqueueOffline(ticket);
      return ticket;
    }

    await _assignTicketToNode(ticket, primary);
    return ticket;
  }

  /// Restaura tickets de la cola offline guardada (tras reiniciar el Hub)
  void restoreOfflineQueue(List<SmsDispatchTicket> tickets) {
    for (final t in tickets) {
      t.status = SmsDispatchStatus.pending;
      _tickets[t.ticketId] = t;
      if (!_offlineQueue.any((q) => q.ticketId == t.ticketId)) {
        _offlineQueue.add(t);
      }
    }
    _processOfflineQueue();
  }

  void _enqueueOffline(SmsDispatchTicket ticket) {
    ticket.status = SmsDispatchStatus.pending;
    ticket.assignedNodeId = null;
    ticket.errorMessage = 'No hay dispositivos con SIM conectados. Encolado.';
    _offlineQueue.add(ticket);
    _persistQueue();
    _emitTicketUpdate(ticket);
  }

  Future<void> _assignTicketToNode(SmsDispatchTicket ticket, SimCandidateNode targetNode) async {
    ticket.assignedNodeId = targetNode.nodeId;
    ticket.assignedAt = DateTime.now().millisecondsSinceEpoch;
    ticket.status = SmsDispatchStatus.assigned;
    ticket.errorMessage = null;
    ticket.triedNodeIds.add(targetNode.nodeId);
    _emitTicketUpdate(ticket);

    // Temporizador de aceptación (5 s) para failover
    _activeTimers[ticket.ticketId]?.cancel();
    _activeTimers[ticket.ticketId] = Timer(failoverTimeout, () {
      _handleAcceptTimeout(ticket.ticketId);
    });

    if (_smsSenderCallback != null) {
      try {
        final delivered = await _smsSenderCallback!(targetNode.nodeId, ticket);
        if (!delivered && ticket.assignedNodeId == targetNode.nodeId) {
          // Fallo inmediato de transporte: la orden no llegó, es seguro reintentar
          _failoverOrFail(ticket.ticketId, 'Error de transporte hacia ${targetNode.name}');
        }
      } catch (e) {
        if (ticket.assignedNodeId == targetNode.nodeId) {
          _failoverOrFail(ticket.ticketId, 'Excepción de envío: $e');
        }
      }
    }
  }

  /// No llegó la aceptación del nodo asignado en 5 s: failover
  void _handleAcceptTimeout(String ticketId) {
    final ticket = _tickets[ticketId];
    if (ticket == null || ticket.status != SmsDispatchStatus.assigned) return;

    ticket.status = SmsDispatchStatus.timeout;
    ticket.errorMessage =
        'Timeout (${failoverTimeout.inSeconds}s sin respuesta) en nodo asignado (${ticket.assignedNodeId}). Ejecutando failover.';
    _emitTicketUpdate(ticket);
    _failoverOrFail(ticketId, ticket.errorMessage!);
  }

  /// Reasigna a un nodo que aún no lo haya intentado, o marca como fallido
  void _failoverOrFail(String ticketId, String reason) {
    final ticket = _tickets[ticketId];
    if (ticket == null || ticket.status == SmsDispatchStatus.sent) return;

    _activeTimers.remove(ticketId)?.cancel();
    ticket.errorMessage = reason;

    final candidates = getAvailableNodesSorted(excludeNodeIds: ticket.triedNodeIds);
    if (candidates.isNotEmpty) {
      ticket.retryCount++;
      _assignTicketToNode(ticket, candidates.first);
      return;
    }

    if (getPrimaryDispatcher() == null) {
      // Nadie con SIM conectado ahora mismo: esperar en la cola offline
      ticket.triedNodeIds.clear();
      _enqueueOffline(ticket);
      return;
    }

    ticket.status = SmsDispatchStatus.failed;
    ticket.errorMessage = 'Todos los nodos con SIM fallaron: $reason';
    ticket.completedAt = DateTime.now().millisecondsSinceEpoch;
    _emitTicketUpdate(ticket);
  }

  // ---------------------------------------------------------------------------
  // CONFIRMACIONES Y ACUSES DE RECIBO (ACKS)
  // ---------------------------------------------------------------------------

  bool _isFromAssigned(SmsDispatchTicket ticket, String? reportingNodeId) =>
      reportingNodeId == null || ticket.assignedNodeId == null || ticket.assignedNodeId == reportingNodeId;

  /// El nodo asignado confirma que ha recibido la orden y va a enviar el SMS
  void confirmSmsAccepted(String ticketId, {String? reportingNodeId}) {
    final ticket = _tickets[ticketId];
    if (ticket == null || !_isFromAssigned(ticket, reportingNodeId)) return;
    if (ticket.status != SmsDispatchStatus.assigned && ticket.status != SmsDispatchStatus.timeout) return;

    ticket.status = SmsDispatchStatus.accepted;
    _activeTimers[ticketId]?.cancel();
    _activeTimers[ticketId] = Timer(completionTimeout, () {
      final t = _tickets[ticketId];
      if (t == null || t.status != SmsDispatchStatus.accepted) return;
      // Resultado desconocido: no se reintenta para no duplicar el SMS
      t.status = SmsDispatchStatus.failed;
      t.errorMessage = 'Sin confirmación final del nodo ${t.assignedNodeId}; no se reintenta para evitar duplicados.';
      t.completedAt = DateTime.now().millisecondsSinceEpoch;
      _activeTimers.remove(ticketId);
      _emitTicketUpdate(t);
    });
    _emitTicketUpdate(ticket);
  }

  /// Confirmación recibida del nodo físico que envió el SMS con éxito
  void confirmSmsSent(String ticketId, {String? reportingNodeId}) {
    final ticket = _tickets[ticketId];
    if (ticket == null || !_isFromAssigned(ticket, reportingNodeId)) return;

    _activeTimers.remove(ticketId)?.cancel();

    ticket.status = SmsDispatchStatus.sent;
    ticket.completedAt = DateTime.now().millisecondsSinceEpoch;
    ticket.errorMessage = null;
    _emitTicketUpdate(ticket);
  }

  /// Reporte de error explícito emitido por el nodo asignado.
  /// Si [retryable] es `false` (resultado incierto: el SMS pudo salir), no se
  /// reasigna a otro nodo para evitar duplicados.
  void reportSmsFailed(String ticketId, String reason, {String? reportingNodeId, bool retryable = true}) {
    final ticket = _tickets[ticketId];
    if (ticket == null || !_isFromAssigned(ticket, reportingNodeId)) return;

    if (!retryable) {
      _activeTimers.remove(ticketId)?.cancel();
      ticket.status = SmsDispatchStatus.failed;
      ticket.errorMessage = reason;
      ticket.completedAt = DateTime.now().millisecondsSinceEpoch;
      _emitTicketUpdate(ticket);
      return;
    }
    _failoverOrFail(ticketId, reason);
  }

  void _processOfflineQueue() {
    if (_offlineQueue.isEmpty) return;
    final primary = getPrimaryDispatcher();
    if (primary == null) return;

    final pending = List<SmsDispatchTicket>.from(_offlineQueue);
    _offlineQueue.clear();
    _persistQueue();

    for (final ticket in pending) {
      _assignTicketToNode(ticket, primary);
    }
  }

  void _persistQueue() {
    final persister = _queuePersister;
    if (persister == null) return;
    persister(List<SmsDispatchTicket>.from(_offlineQueue)).catchError((_) {});
  }

  /// Limita la memoria en el Hub 24/7: se olvidan los tickets terminados más antiguos
  void _pruneTickets() {
    if (_tickets.length <= maxRetainedTickets) return;
    final finished = _tickets.values
        .where((t) => t.status == SmsDispatchStatus.sent || t.status == SmsDispatchStatus.failed)
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    for (final t in finished) {
      if (_tickets.length <= maxRetainedTickets) break;
      _tickets.remove(t.ticketId);
    }
  }

  void _emitTicketUpdate(SmsDispatchTicket ticket) {
    if (!_ticketUpdatesController.isClosed) {
      _ticketUpdatesController.add(ticket);
    }
  }

  void dispose() {
    for (final timer in _activeTimers.values) {
      timer.cancel();
    }
    _activeTimers.clear();
    _ticketUpdatesController.close();
  }
}
