/// Implementación de Hybrid Logical Clock (HLC) para sincronización y resolución
/// de conflictos en entornos distribuidos P2P sin servidor central continuo.
class Hlc implements Comparable<Hlc> {
  final int millis;
  final int counter;
  final String nodeId;

  const Hlc({
    required this.millis,
    required this.counter,
    required this.nodeId,
  });

  /// Crea un HLC a partir de una representación en cadena: "millis:counter:nodeId"
  factory Hlc.parse(String formatted) {
    final parts = formatted.split(':');
    if (parts.length < 3) {
      throw FormatException('Formato HLC inválido: $formatted');
    }
    final millis = int.parse(parts[0]);
    final counter = int.parse(parts[1]);
    final nodeId = parts.sublist(2).join(':');
    return Hlc(millis: millis, counter: counter, nodeId: nodeId);
  }

  /// Devuelve la cadena serializada única del HLC.
  /// Milisegundos y contador van rellenados con ceros para que el orden
  /// lexicográfico (ORDER BY en SQLite) coincida con el orden causal.
  String pack() =>
      '${millis.toString().padLeft(15, '0')}:${counter.toString().padLeft(5, '0')}:$nodeId';

  /// Genera un HLC estrictamente posterior a [previous] (o al reloj actual),
  /// útil para versionar cambios de estado sin un [HlcClock] a mano.
  static Hlc bump(String? previous, String nodeId) {
    final wall = DateTime.now().millisecondsSinceEpoch;
    if (previous == null || previous.isEmpty) {
      return Hlc(millis: wall, counter: 0, nodeId: nodeId);
    }
    final prev = Hlc.parse(previous);
    if (wall > prev.millis) {
      return Hlc(millis: wall, counter: 0, nodeId: nodeId);
    }
    return Hlc(millis: prev.millis, counter: prev.counter + 1, nodeId: nodeId);
  }

  @override
  String toString() => pack();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Hlc &&
          runtimeType == other.runtimeType &&
          millis == other.millis &&
          counter == other.counter &&
          nodeId == other.nodeId;

  @override
  int get hashCode => millis.hashCode ^ counter.hashCode ^ nodeId.hashCode;

  @override
  int compareTo(Hlc other) {
    if (millis != other.millis) {
      return millis.compareTo(other.millis);
    }
    if (counter != other.counter) {
      return counter.compareTo(other.counter);
    }
    return nodeId.compareTo(other.nodeId);
  }

  bool isBefore(Hlc other) => compareTo(other) < 0;
  bool isAfter(Hlc other) => compareTo(other) > 0;
}

/// Gestor de reloj HLC del nodo local.
/// Garantiza causalidad estricta y monotonía incluso ante desajustes del reloj del sistema.
class HlcClock {
  final String localNodeId;
  Hlc _lastHlc;

  HlcClock({required this.localNodeId})
      : _lastHlc = Hlc(
          millis: DateTime.now().millisecondsSinceEpoch,
          counter: 0,
          nodeId: localNodeId,
        );

  Hlc get current => _lastHlc;

  /// Genera un nuevo HLC para un evento o mensaje local.
  Hlc now() {
    final wallTime = DateTime.now().millisecondsSinceEpoch;
    final lastMillis = _lastHlc.millis;

    if (wallTime > lastMillis) {
      _lastHlc = Hlc(
        millis: wallTime,
        counter: 0,
        nodeId: localNodeId,
      );
    } else {
      _lastHlc = Hlc(
        millis: lastMillis,
        counter: _lastHlc.counter + 1,
        nodeId: localNodeId,
      );
    }
    return _lastHlc;
  }

  /// Actualiza el reloj local al recibir un mensaje con un HLC remoto.
  /// Garantiza que el próximo evento local ocurrirá causalmente después del recibido.
  Hlc receive(Hlc remoteHlc) {
    final wallTime = DateTime.now().millisecondsSinceEpoch;
    final lastMillis = _lastHlc.millis;
    final remoteMillis = remoteHlc.millis;

    final maxMillis = [wallTime, lastMillis, remoteMillis].reduce(
      (curr, next) => curr > next ? curr : next,
    );

    int nextCounter;
    if (maxMillis == lastMillis && maxMillis == remoteMillis) {
      final maxCounter = _lastHlc.counter > remoteHlc.counter
          ? _lastHlc.counter
          : remoteHlc.counter;
      nextCounter = maxCounter + 1;
    } else if (maxMillis == lastMillis) {
      nextCounter = _lastHlc.counter + 1;
    } else if (maxMillis == remoteMillis) {
      nextCounter = remoteHlc.counter + 1;
    } else {
      nextCounter = 0;
    }

    _lastHlc = Hlc(
      millis: maxMillis,
      counter: nextCounter,
      nodeId: localNodeId,
    );
    return _lastHlc;
  }
}
