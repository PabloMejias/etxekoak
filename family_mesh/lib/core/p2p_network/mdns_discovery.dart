import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:multicast_dns/multicast_dns.dart';
import 'network_models.dart';

/// Servicio de Descubrimiento Local P2P para FamilyMesh
/// El Hub se anuncia con una baliza UDP broadcast (puerto 53535). Los clientes la
/// escuchan y, además, consultan mDNS por si en el futuro el Hub se anuncia también
/// como servicio Bonjour (el paquete `multicast_dns` solo permite consultar, no anunciar).
/// En iOS la recepción de broadcast/multicast requiere el entitlement
/// `com.apple.developer.networking.multicast` (aprobación de Apple); sin él, el iPhone
/// debe emparejarse escaneando el QR, que ya incluye la IP del Hub.
class LocalDiscoveryService {
  static const String serviceType = '_familymesh._tcp';
  static const int defaultDiscoveryPort = 53535;
  static const Duration beaconInterval = Duration(seconds: 3);

  RawDatagramSocket? _beaconSocket;
  RawDatagramSocket? _listenSocket;
  Timer? _beaconTimer;
  MDnsClient? _mDnsClient;
  bool _isBroadcasting = false;
  bool _isListening = false;

  final StreamController<DiscoveredHub> _discoveredHubsController =
      StreamController<DiscoveredHub>.broadcast();

  Stream<DiscoveredHub> get discoveredHubs => _discoveredHubsController.stream;

  final Map<String, DiscoveredHub> _knownHubs = {};
  List<DiscoveredHub> get knownHubsList => _knownHubs.values.toList();

  // ---------------------------------------------------------------------------
  // ANUNCIANTE (Modo Home Hub)
  // ---------------------------------------------------------------------------

  /// Inicia la difusión periódica de presencia en la red local
  Future<void> startHubBeacon({
    required String hubId,
    required String hubName,
    required int port,
    required bool hasSim,
  }) async {
    if (_isBroadcasting) return;
    _isBroadcasting = true;

    try {
      _beaconSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      _beaconSocket?.broadcastEnabled = true;

      // Obtener IP local de la interfaz Wi-Fi
      final localIp = await getLocalWifiIp() ?? '127.0.0.1';

      final beaconData = {
        'service': 'familymesh_hub',
        'hub_id': hubId,
        'hub_name': hubName,
        'ip_address': localIp,
        'port': port,
        'has_sim': hasSim,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      };

      final payloadBytes = utf8.encode(jsonEncode(beaconData));

      // Emitir inmediatamente y luego periódicamente
      _sendBeacon(payloadBytes);
      _beaconTimer = Timer.periodic(beaconInterval, (_) {
        _sendBeacon(payloadBytes);
      });
    } catch (e) {
      // Ignorar o registrar error en entornos sin red física disponible
    }
  }

  void _sendBeacon(List<int> bytes) {
    try {
      _beaconSocket?.send(
        bytes,
        InternetAddress('255.255.255.255'),
        defaultDiscoveryPort,
      );
    } catch (_) {}
  }

  /// Detiene el anuncio del Home Hub
  Future<void> stopHubBeacon() async {
    _isBroadcasting = false;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _beaconSocket?.close();
    _beaconSocket = null;
  }

  // ---------------------------------------------------------------------------
  // DESCUBRIDOR (Modo Smartphones de Padres / Hijos)
  // ---------------------------------------------------------------------------

  /// Comienza a escuchar balizas en la red local y escanea por mDNS
  Future<void> startDiscoveryListener() async {
    if (_isListening) return;
    _isListening = true;

    try {
      _listenSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        defaultDiscoveryPort,
        reuseAddress: true,
      );

      _listenSocket?.listen((event) {
        if (event == RawSocketEvent.read) {
          final datagram = _listenSocket?.receive();
          if (datagram != null) {
            _processIncomingBeacon(datagram);
          }
        }
      });
    } catch (_) {}

    // Escaneo complementario mediante multicast_dns
    _startMDnsQuery();
  }

  void _processIncomingBeacon(Datagram datagram) {
    try {
      final rawString = utf8.decode(datagram.data);
      final json = jsonDecode(rawString) as Map<String, dynamic>;

      if (json['service'] == 'familymesh_hub') {
        final hub = DiscoveredHub(
          hubId: json['hub_id'] as String,
          hubName: json['hub_name'] as String,
          ipAddress: (json['ip_address'] as String?)?.isNotEmpty == true
              ? json['ip_address'] as String
              : datagram.address.address,
          port: (json['port'] as int?) ?? 8765,
          hasSim: (json['has_sim'] as bool?) ?? false,
          lastSeen: DateTime.now().millisecondsSinceEpoch,
        );

        _registerDiscoveredHub(hub);
      }
    } catch (_) {}
  }

  void _startMDnsQuery() async {
    try {
      _mDnsClient = MDnsClient();
      await _mDnsClient?.start();

      await for (final PtrResourceRecord ptr in _mDnsClient!
          .lookup<PtrResourceRecord>(
            ResourceRecordQuery.serverPointer('$serviceType.local'),
          )
          .timeout(const Duration(seconds: 4), onTimeout: (sink) => sink.close())) {
        await for (final SrvResourceRecord srv in _mDnsClient!
            .lookup<SrvResourceRecord>(
              ResourceRecordQuery.service(ptr.domainName),
            )
            .timeout(const Duration(seconds: 4), onTimeout: (sink) => sink.close())) {
          await for (final IPAddressResourceRecord ip in _mDnsClient!
              .lookup<IPAddressResourceRecord>(
                ResourceRecordQuery.addressIPv4(srv.target),
              )
              .timeout(const Duration(seconds: 4), onTimeout: (sink) => sink.close())) {
            final hub = DiscoveredHub(
              hubId: srv.target,
              hubName: srv.target.replaceAll('.local', ''),
              ipAddress: ip.address.address,
              port: srv.port,
              hasSim: false,
              lastSeen: DateTime.now().millisecondsSinceEpoch,
            );
            _registerDiscoveredHub(hub);
          }
        }
      }
    } catch (_) {}
  }

  void _registerDiscoveredHub(DiscoveredHub hub) {
    _knownHubs[hub.hubId] = hub;
    if (!_discoveredHubsController.isClosed) {
      _discoveredHubsController.add(hub);
    }
  }

  /// Busca activamente el primer Home Hub disponible con tiempo límite
  Future<DiscoveredHub?> findFirstHub({Duration timeout = const Duration(seconds: 5)}) async {
    // Solo se reutiliza un Hub visto recientemente (su IP puede haber cambiado por DHCP)
    final now = DateTime.now().millisecondsSinceEpoch;
    final recent = _knownHubs.values.where((h) => now - h.lastSeen < 30000).toList()
      ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
    if (recent.isNotEmpty) {
      return recent.first;
    }

    await startDiscoveryListener();

    try {
      return await discoveredHubs.first.timeout(timeout);
    } catch (_) {
      return null;
    }
  }

  /// Detiene la escucha de descubrimiento
  Future<void> stopDiscoveryListener() async {
    _isListening = false;
    _listenSocket?.close();
    _listenSocket = null;
    try {
      _mDnsClient?.stop();
      _mDnsClient = null;
    } catch (_) {}
  }

  /// Obtiene la dirección IPv4 local del dispositivo en la red Wi-Fi
  static Future<String?> getLocalWifiIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );

      String? fallback;
      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          if (addr.isLoopback || addr.type != InternetAddressType.IPv4) continue;
          // Preferir redes privadas de casa (192.168.x.x, 10.x.x.x, 172.16-31.x.x);
          // descartar 100.64/10 (CGNAT de datos móviles y Tailscale)
          if (isPrivateLanAddress(addr.address)) return addr.address;
          fallback ??= addr.address;
        }
      }
      return fallback;
    } catch (_) {}
    return null;
  }

  static bool isPrivateLanAddress(String ip) {
    final parts = ip.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((p) => p == null)) return false;
    final a = parts[0]!, b = parts[1]!;
    return a == 10 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31);
  }

  void dispose() {
    stopHubBeacon();
    stopDiscoveryListener();
    _discoveredHubsController.close();
  }
}
