import 'dart:async';

/// Canal de transporte P2P para comunicación directa entre smartphones y Home Hub.
/// (Estructura base para Fase 3: WebRTC / Local HTTP / mDNS)
abstract class P2PChannel {
  bool get isConnected;
  Stream<List<int>> get dataStream;
  Future<void> connect(String remoteEndpoint);
  Future<void> send(List<int> bytes);
  Future<void> disconnect();
}
