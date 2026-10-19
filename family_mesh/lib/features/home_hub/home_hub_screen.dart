import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/native_bridge/native_sms_bridge.dart';
import '../../core/database/database_service.dart';
import '../../core/p2p_network/mdns_discovery.dart';
import '../../core/runtime/family_runtime.dart';

/// Pantalla optimizada para el "Home Hub" (Nodo Central de Casa enchufado 24/7)
/// Diseño con fondo negro puro (#000000) para protección de pantallas AMOLED/OLED.
/// (Paso 5.3 del PLAN_MAESTRO)
class HomeHubScreen extends StatefulWidget {
  final NativeSmsBridge? nativeBridge;
  final DatabaseService? dbService;
  final int port;
  final bool? initialRunning;
  final bool? initialHasSim;
  final int? initialNodesCount;
  final int? initialMessagesCount;
  final String? initialLocalIp;

  /// Contenido del QR de emparejamiento (por defecto lo genera [FamilyRuntime])
  final String? pairingData;

  const HomeHubScreen({
    super.key,
    this.nativeBridge,
    this.dbService,
    this.port = 8765,
    this.initialRunning,
    this.initialHasSim,
    this.initialNodesCount,
    this.initialMessagesCount,
    this.initialLocalIp,
    this.pairingData,
  });

  @override
  State<HomeHubScreen> createState() => _HomeHubScreenState();
}

class _HomeHubScreenState extends State<HomeHubScreen> {
  late final NativeSmsBridge _bridge;
  late final DatabaseService _db;

  bool _isServiceRunning = false;
  bool _hasSim = false;
  String _localIp = '127.0.0.1';
  int _totalMessages = 0;
  int _nodesCount = 0;
  bool _isLoading = true;
  String? _pairingData;
  List<MapEntry<String, String>> _portalLinks = const [];

  @override
  void initState() {
    super.initState();
    _bridge = widget.nativeBridge ?? NativeSmsBridge();
    _db = widget.dbService ?? DatabaseService();
    _pairingData = widget.pairingData;

    if (widget.initialRunning != null || widget.initialNodesCount != null) {
      _isServiceRunning = widget.initialRunning ?? false;
      _hasSim = widget.initialHasSim ?? false;
      _localIp = widget.initialLocalIp ?? '127.0.0.1';
      _nodesCount = widget.initialNodesCount ?? 0;
      _totalMessages = widget.initialMessagesCount ?? 0;
      _isLoading = false;
    } else {
      _refreshStatus();
    }
  }

  Future<void> _refreshStatus() async {
    setState(() => _isLoading = true);
    final running = await _bridge.isHomeHubServiceRunning();
    final hasSim = await _bridge.hasSmsCapability();
    final ip = await LocalDiscoveryService.getLocalWifiIp() ?? '127.0.0.1';
    final msgCount = await _db.getMessagesCount();
    final nodes = await _db.getAllNodes();
    final runtime = FamilyRuntime.instance;
    final pairing = widget.pairingData ?? (runtime.isInitialized ? await runtime.pairingUri() : null);
    // Enlaces personales del portal micro-web (para guardar como marcador en cada teléfono básico)
    final links = <MapEntry<String, String>>[];
    if (runtime.isInitialized && runtime.isHubRunning) {
      for (final n in nodes.where((n) => n.isApproved && n.role != 'home_hub' && n.role != 'parent')) {
        links.add(MapEntry(n.name, runtime.hubServer.webAccessUrl(n.id)));
      }
    }

    if (mounted) {
      setState(() {
        _isServiceRunning = running;
        _hasSim = hasSim;
        _localIp = ip;
        _totalMessages = msgCount;
        _nodesCount = nodes.length;
        _pairingData = pairing;
        _portalLinks = links;
        _isLoading = false;
      });
    }
  }

  Future<void> _toggleService() async {
    final runtime = FamilyRuntime.instance;
    if (_isServiceRunning) {
      runtime.isInitialized ? await runtime.disableHubMode() : await _bridge.stopHomeHubService();
    } else {
      // Activa servicio 24/7 + servidor con clave familiar (genera el QR de emparejamiento)
      runtime.isInitialized ? await runtime.enableHubMode() : await _bridge.startHomeHubService();
    }
    await _refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    final qrData = _pairingData;

    return Scaffold(
      backgroundColor: Colors.black, // Fondo 100% negro para protección OLED
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Home Hub (Servidor 24/7)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _refreshStatus,
            tooltip: 'Actualizar estado',
          )
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Colors.greenAccent))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const SizedBox(height: 8),

                  // Indicador de estado del servicio 24/7
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    decoration: BoxDecoration(
                      color: _isServiceRunning ? const Color(0xFF003311) : const Color(0xFF331100),
                      border: Border.all(
                        color: _isServiceRunning ? Colors.greenAccent : Colors.redAccent,
                        width: 1.5,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _isServiceRunning ? Icons.check_circle : Icons.error_outline,
                          color: _isServiceRunning ? Colors.greenAccent : Colors.redAccent,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          _isServiceRunning
                              ? 'SERVICIO 24/7 ACTIVO (WAKELOCK + WIFILOCK)'
                              : 'SERVICIO 24/7 DETENIDO',
                          style: TextStyle(
                            color: _isServiceRunning ? Colors.greenAccent : Colors.redAccent,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.5,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 20),

                  // Botón de alternar servicio 24/7
                  ElevatedButton.icon(
                    onPressed: _toggleService,
                    icon: Icon(_isServiceRunning ? Icons.stop_circle : Icons.play_circle_fill),
                    label: Text(_isServiceRunning ? 'Detener Servicio 24/7' : 'Activar Servicio 24/7'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _isServiceRunning ? Colors.red[900] : Colors.green[800],
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),

                  const SizedBox(height: 28),

                  // Métricas de salud en verde fósforo estilo terminal OLED
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _buildMetricCard('Nodos', '$_nodesCount', Icons.devices),
                      _buildMetricCard('Mensajes', '$_totalMessages', Icons.message),
                      _buildMetricCard('SIM Activa', _hasSim ? 'SI' : 'NO', Icons.sim_card),
                      _buildMetricCard('Wi-Fi', 'Activo', Icons.wifi),
                    ],
                  ),

                  const SizedBox(height: 24),

                  // Tarjeta informativa del Portal Micro-Web (KaiOS / Feature phones)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F1A12),
                      border: Border.all(color: Colors.greenAccent.withAlpha(80)),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.public_rounded, color: Colors.greenAccent, size: 18),
                            SizedBox(width: 8),
                            Text(
                              'Portal Micro-Web KaiOS Activo',
                              style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'URL local: http://$_localIp:${widget.port}/',
                          style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 12),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Cualquier feature phone o dumbphone con navegador web puede conectarse a este enlace para chatear sin gastar SMS.',
                          style: TextStyle(color: Colors.white54, fontSize: 11),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 28),

                  // Código QR para emparejamiento con teléfonos de padres
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: qrData != null
                        ? QrImageView(
                            data: qrData,
                            version: QrVersions.auto,
                            size: 180.0,
                          )
                        : const SizedBox(
                            width: 180,
                            height: 180,
                            child: Center(
                              child: Text(
                                'Activa el servicio 24/7 para generar el código de emparejamiento',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.black54, fontSize: 12),
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Escanea con el móvil de los padres para emparejar.\nEl código contiene la clave familiar: no lo compartas fuera de casa.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  if (_portalLinks.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    const Text(
                      'Enlaces personales del Portal Micro-Web',
                      style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    for (final link in _portalLinks)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: SelectableText(
                          '${link.key}: ${link.value}',
                          style: const TextStyle(color: Colors.white70, fontSize: 11, fontFamily: 'monospace'),
                        ),
                      ),
                  ],
                ],
              ),
            ),
    );
  }

  Widget _buildMetricCard(String label, String value, IconData icon) {
    return Container(
      width: 76,
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF111111),
        border: Border.all(color: const Color(0xFF225522)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Icon(icon, color: Colors.greenAccent, size: 20),
          const SizedBox(height: 6),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.greenAccent,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(color: Colors.white54, fontSize: 10),
          ),
        ],
      ),
    );
  }
}
