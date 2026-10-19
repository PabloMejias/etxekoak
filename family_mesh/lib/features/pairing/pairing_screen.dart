import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/runtime/family_runtime.dart';

/// Emparejamiento de un móvil con el Home Hub escaneando su código QR.
/// El QR contiene la IP del Hub y la clave familiar con la que se cifra todo el tráfico.
class PairingScreen extends StatefulWidget {
  const PairingScreen({super.key});

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  final FamilyRuntime _runtime = FamilyRuntime.instance;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _remoteCtrl;
  final TextEditingController _manualCtrl = TextEditingController();
  bool _busy = false;
  bool _scanning = true;
  String? _status;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: _runtime.identity.deviceName);
    _remoteCtrl = TextEditingController(text: _runtime.identity.remoteAddress ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _remoteCtrl.dispose();
    _manualCtrl.dispose();
    super.dispose();
  }

  Future<void> _pair(String raw) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _scanning = false;
      _status = 'Conectando con el Hub...';
    });
    await _runtime.identity.setDeviceName(_nameCtrl.text.trim().isEmpty ? 'Mi móvil' : _nameCtrl.text.trim());
    await _runtime.identity.setRemoteAddress(_remoteCtrl.text);
    final ok = await _runtime.pair(raw);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _status = _runtime.identity.isPaired
          ? 'Código guardado, pero el Hub no responde: ${_runtime.p2pClient.lastError ?? "¿estás en el Wi-Fi de casa?"}'
          : 'El código no es un QR válido de FamilyMesh.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Emparejar con el Home Hub')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: 'Nombre de este móvil (ej. "Móvil de Mamá")',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _remoteCtrl,
            decoration: const InputDecoration(
              labelText: 'Dirección remota del Hub (opcional)',
              helperText: 'Para conectar fuera de casa: IP de Tailscale del Hub (100.x.x.x)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          if (_scanning)
            SizedBox(
              height: 280,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: MobileScanner(
                  onDetect: (capture) {
                    final value = capture.barcodes.firstOrNull?.rawValue;
                    if (value != null && value.startsWith('familymesh://')) {
                      _pair(value);
                    }
                  },
                ),
              ),
            ),
          if (_status != null) ...[
            const SizedBox(height: 12),
            Text(_status!, textAlign: TextAlign.center),
          ],
          const SizedBox(height: 16),
          ExpansionTile(
            title: const Text('¿No funciona la cámara? Pega el código'),
            children: [
              TextField(
                controller: _manualCtrl,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  hintText: 'familymesh://pair?...',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _busy ? null : () => _pair(_manualCtrl.text),
                  child: const Text('Emparejar'),
                ),
              ),
            ],
          ),
          if (!_scanning && !_busy)
            TextButton(
              onPressed: () => setState(() => _scanning = true),
              child: const Text('Volver a escanear'),
            ),
        ],
      ),
    );
  }
}
