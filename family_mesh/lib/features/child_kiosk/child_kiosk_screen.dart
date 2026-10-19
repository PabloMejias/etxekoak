import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../ai_orchestrator/media_translator.dart';
import '../../core/database/database_service.dart';
import '../../core/database/hlc.dart';
import '../../core/database/models/group_model.dart';
import '../../core/database/models/message_model.dart';
import '../../core/database/models/node_model.dart';
import '../../core/native_bridge/native_sms_bridge.dart';
import '../../core/p2p_network/p2p_client.dart';
import '../../core/runtime/family_runtime.dart';
import '../../core/security/security_service.dart';

/// Clave donde se guarda el hash PBKDF2 del PIN parental
const String kParentalPinPrefKey = 'parental_pin_hash';

/// Verificación del PIN fuera del hilo de la interfaz (PBKDF2 es costoso a propósito)
bool _verifyPinInIsolate(List<String> args) =>
    SecurityService.verifyPin(enteredPin: args[0], storedPinOrHash: args[1]);

/// Modo Kiosco Android para terminales reciclados de los niños (Paso 5.4 del PLAN_MAESTRO)
/// - Pantalla de inicio minimalista bloqueada por PIN parental. No hay PIN por defecto:
///   la primera vez que se pulsa el candado, los padres eligen uno (se guarda con PBKDF2).
/// - Al abrirse activa el bloqueo nativo (launcher HOME + lock task).
/// - 3 Botones Gigantes: Chat Familiar, Llamar a Familia y Cámara
/// - Conmuta sola entre Wi-Fi (en casa) y SMS (en la calle sin datos)
class ChildKioskScreen extends StatefulWidget {
  final DatabaseService? dbService;
  final NativeSmsBridge? nativeBridge;
  final HlcClock? clock;
  final String childName;
  final String childPhone;
  /// PIN o hash almacenado. Si es nulo se usa el guardado en el dispositivo.
  final String? parentalPin;
  final List<FamilyGroup>? initialGroups;
  final List<FamilyNode>? initialFamilyNodes;

  const ChildKioskScreen({
    super.key,
    this.dbService,
    this.nativeBridge,
    this.clock,
    this.childName = 'Lucas',
    this.childPhone = '+34600123456',
    this.parentalPin,
    this.initialGroups,
    this.initialFamilyNodes,
  });

  @override
  State<ChildKioskScreen> createState() => _ChildKioskScreenState();
}

class _ChildKioskScreenState extends State<ChildKioskScreen> {
  late final DatabaseService _db;
  late final NativeSmsBridge _bridge;
  late final HlcClock _clock;

  bool _isAtHomeWifi = true; // Auto-conmutación: true = Wi-Fi en casa, false = SMS en la calle
  List<FamilyGroup> _groups = [];
  List<FamilyNode> _familyNodes = [];
  String? _storedPin;
  StreamSubscription<P2PConnectionState>? _connectionSub;

  @override
  void initState() {
    super.initState();
    _db = widget.dbService ?? DatabaseService();
    _bridge = widget.nativeBridge ?? NativeSmsBridge();
    _clock = widget.clock ?? HlcClock(localNodeId: 'node_child_kiosk');

    _storedPin = widget.parentalPin;
    SecurityService().loadPersistedLockout();

    if (widget.initialGroups != null || widget.initialFamilyNodes != null) {
      _groups = widget.initialGroups ?? [];
      _familyNodes = widget.initialFamilyNodes ?? [];
    } else {
      _loadFamilyData();
      _enterKioskMode();
    }
  }

  /// Bloqueo nativo + conmutación automática Wi-Fi/SMS según la conexión con el Hub
  Future<void> _enterKioskMode() async {
    await _bridge.enableKioskMode();
    if (widget.parentalPin == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        _storedPin = prefs.getString(kParentalPinPrefKey);
      } catch (_) {}
    }
    final runtime = FamilyRuntime.instance;
    if (runtime.isInitialized) {
      final client = runtime.p2pClient;
      if (mounted) setState(() => _isAtHomeWifi = client.isConnected);
      _connectionSub = client.connectionStateStream.listen((state) {
        if (!mounted) return;
        final online = state == P2PConnectionState.connected;
        if (online != _isAtHomeWifi) setState(() => _isAtHomeWifi = online);
      });
    }
  }

  @override
  void dispose() {
    _connectionSub?.cancel();
    super.dispose();
  }

  Future<void> _loadFamilyData() async {
    final groups = await _db.getAllGroups();
    final nodes = await _db.getAllNodes();
    if (mounted) {
      setState(() {
        _groups = groups;
        _familyNodes = nodes.where((n) => n.role == NodeRole.parent || n.role == NodeRole.homeHub).toList();
      });
    }
  }

  void _toggleNetworkMode() {
    setState(() {
      _isAtHomeWifi = !_isAtHomeWifi;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _isAtHomeWifi
              ? 'Conectado a Wi-Fi de Casa (Mensajería sin costo)'
              : 'En la calle sin Wi-Fi: Conmutado a Modo SMS automáticamente',
        ),
        backgroundColor: _isAtHomeWifi ? Colors.green[800] : Colors.blue[800],
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// Primera vez: los padres eligen el PIN (mínimo 4 dígitos, con confirmación)
  Future<void> _showCreatePinDialog() async {
    final pinCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? errorText;
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Crear PIN parental'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Elige un PIN de 4 a 6 dígitos para salir del Modo Kiosco. No uses 1234 ni tu fecha de nacimiento.',
                style: TextStyle(fontSize: 13, color: Colors.grey),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(labelText: 'PIN nuevo', counterText: ''),
              ),
              TextField(
                controller: confirmCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: InputDecoration(labelText: 'Repite el PIN', counterText: '', errorText: errorText),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            ElevatedButton(
              onPressed: () async {
                final pin = pinCtrl.text.trim();
                const weak = {'0000', '1111', '1234', '4321', '123456', '000000'};
                if (!RegExp(r'^\d{4,6}$').hasMatch(pin)) {
                  setDialogState(() => errorText = 'Solo dígitos, de 4 a 6');
                  return;
                }
                if (weak.contains(pin)) {
                  setDialogState(() => errorText = 'PIN demasiado fácil');
                  return;
                }
                if (pin != confirmCtrl.text.trim()) {
                  setDialogState(() => errorText = 'Los PIN no coinciden');
                  return;
                }
                final hash = await compute(SecurityService.hashPinSecure, pin);
                try {
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString(kParentalPinPrefKey, hash);
                } catch (_) {}
                _storedPin = hash;
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool> _checkPin(String entered, String stored) async {
    if (stored.startsWith('pbkdf2_sha256\$')) {
      return compute(_verifyPinInIsolate, [entered, stored]);
    }
    return SecurityService.verifyPin(enteredPin: entered, storedPinOrHash: stored);
  }

  Future<void> _showParentalPinDialog() async {
    final stored = _storedPin;
    if (stored == null) {
      await _showCreatePinDialog();
      return;
    }
    final pinCtrl = TextEditingController();
    String? errorText;
    final secService = SecurityService();

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          final isLocked = secService.isLockedOut;
          final remaining = secService.remainingLockoutSeconds;

          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.lock_rounded, color: Colors.indigo),
                SizedBox(width: 8),
                Text('Control Parental'),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isLocked) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.red),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.timer_outlined, color: Colors.red, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Bloqueado por seguridad: espera $remaining s.',
                            style: const TextStyle(color: Colors.red, fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const Text(
                  'Introduce el PIN parental para salir del Modo Kiosco o acceder a los ajustes.',
                  style: TextStyle(fontSize: 13, color: Colors.grey),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: pinCtrl,
                  enabled: !isLocked,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 24, letterSpacing: 8, fontWeight: FontWeight.bold),
                  decoration: InputDecoration(
                    errorText: isLocked ? 'Demasiados intentos' : errorText,
                    counterText: '',
                    border: const OutlineInputBorder(),
                    hintText: '••••',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: isLocked
                    ? null
                    : () async {
                        final entered = pinCtrl.text.trim();
                        final isOk = await _checkPin(entered, stored);
                        if (!ctx.mounted) return;

                        if (isOk) {
                          secService.resetAttempts();
                          unawaited(_bridge.disableKioskMode()); // libera launcher + lock task
                          Navigator.pop(ctx); // Cierra diálogo
                          if (context.mounted) Navigator.pop(context); // Sale del modo Kiosco
                        } else {
                          secService.recordFailedAttempt();
                          setDialogState(() {
                            pinCtrl.clear();
                            errorText = secService.isLockedOut ? 'Demasiados intentos' : 'PIN incorrecto';
                          });
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.indigo,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Desbloquear'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _openChildChat() {
    final group = _groups.isNotEmpty
        ? _groups.first
        : FamilyGroup(
            id: 'default_kiosk_group',
            name: 'Familia',
            memberNodeIds: const [],
            updatedAtHlc: _clock.now().pack(),
          );

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChildChatView(
          group: group,
          dbService: _db,
          bridge: _bridge,
          clock: _clock,
          childName: widget.childName,
          childPhone: widget.childPhone,
          isAtHomeWifi: _isAtHomeWifi,
          parentNodes: _familyNodes,
        ),
      ),
    );
  }

  void _openCallFamilySheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.phone_in_talk_rounded, color: Colors.blue, size: 28),
                SizedBox(width: 10),
                Text(
                  'Llamar a la Familia',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Pulsa sobre un contacto autorizado para iniciar llamada directa:',
              style: TextStyle(color: Colors.grey, fontSize: 13),
            ),
            const SizedBox(height: 16),
            if (_familyNodes.isEmpty) ...[
              _buildCallTile(ctx, 'Mamá', '+34600555666', Icons.person),
              _buildCallTile(ctx, 'Papá', '+34600333444', Icons.person),
              _buildCallTile(ctx, 'Casa (Fijo/Hub)', '+34910000000', Icons.home),
            ] else ...[
              ..._familyNodes.map((n) => _buildCallTile(ctx, n.name, n.phone, Icons.person)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCallTile(BuildContext ctx, String name, String phone, IconData icon) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: CircleAvatar(
          radius: 24,
          backgroundColor: Colors.blue.withAlpha(30),
          child: Icon(icon, color: Colors.blue, size: 26),
        ),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
        subtitle: Text(phone, style: const TextStyle(fontSize: 14)),
        trailing: FilledButton.icon(
          onPressed: () {
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Iniciando llamada telefónica hacia $name ($phone)...'),
                backgroundColor: Colors.blue[800],
              ),
            );
          },
          icon: const Icon(Icons.call, size: 18),
          label: const Text('Llamar'),
          style: FilledButton.styleFrom(backgroundColor: Colors.green),
        ),
      ),
    );
  }

  void _openCameraAction() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.photo_camera_rounded, color: Colors.deepOrange),
            SizedBox(width: 8),
            Text('Cámara Rápida'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: 160,
              decoration: BoxDecoration(
                color: Colors.black87,
                borderRadius: BorderRadius.circular(14),
              ),
              alignment: Alignment.center,
              child: const Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.camera_alt, color: Colors.white60, size: 48),
                  SizedBox(height: 8),
                  Text('Vista Previa de Cámara', style: TextStyle(color: Colors.white70)),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Toma una foto rápida y se enviará al chat familiar con descripción automática por IA para los dumbphones.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cerrar'),
          ),
          ElevatedButton.icon(
            onPressed: () async {
              Navigator.pop(ctx);
              final group = _groups.isNotEmpty ? _groups.first : null;
              final groupId = group?.id ?? 'default_kiosk_group';
              final groupName = group?.name ?? 'Familia';

              final translator = MediaTranslator();
              final translated = await translator.translatePhotoToSms(
                groupName: groupName,
                senderName: widget.childName,
                imagePath: 'assets/kiosk_photo.jpg',
                caption: 'Foto tomada por el nino desde el modo kiosco',
              );

              final hlc = _clock.now().pack();
              final newMsg = FamilyMessage(
                id: const Uuid().v4(),
                groupId: groupId,
                senderId: 'node_child_kiosk',
                text: translated,
                attachmentPath: 'assets/kiosk_photo.jpg',
                timestampHlc: hlc,
                deliveryStatus: _isAtHomeWifi
                    ? MessageDeliveryStatus.deliveredP2p
                    : MessageDeliveryStatus.sentSms,
              );
              await _db.insertMessage(newMsg);

              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Foto enviada a la familia: "$translated"'),
                    backgroundColor: Colors.deepOrange[800],
                  ),
                );
              }
            },
            icon: const Icon(Icons.send_rounded),
            label: const Text('Enviar a Familia'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepOrange,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFE8EEF5),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 16.0),
          child: Column(
            children: [
              // Barra superior del Kiosco
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const CircleAvatar(
                        backgroundColor: Colors.indigo,
                        foregroundColor: Colors.white,
                        child: Icon(Icons.child_care_rounded),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '¡Hola, ${widget.childName}!',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            _isAtHomeWifi ? '🟢 En Casa (Wi-Fi)' : '🔵 En la Calle (SMS)',
                            style: TextStyle(
                              fontSize: 12,
                              color: _isAtHomeWifi ? Colors.green[800] : Colors.blue[800],
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      IconButton(
                        icon: Icon(_isAtHomeWifi ? Icons.wifi : Icons.signal_cellular_alt),
                        tooltip: 'Alternar Wi-Fi / SMS',
                        onPressed: _toggleNetworkMode,
                      ),
                      IconButton(
                        icon: const Icon(Icons.lock_outline_rounded, color: Colors.grey),
                        tooltip: 'Salir de Modo Kiosco (PIN)',
                        onPressed: _showParentalPinDialog,
                      ),
                    ],
                  ),
                ],
              ),

              const SizedBox(height: 20),

              // 3 BOTONES GIGANTES (Paso 5.4 del PLAN_MAESTRO)
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _buildBigKioskButton(
                      title: 'Chat Familiar',
                      subtitle: _isAtHomeWifi ? 'Mensajes por Wi-Fi' : 'Mensajes por SMS',
                      icon: Icons.chat_rounded,
                      color: const Color(0xFF2E7D32), // Verde amigable
                      onTap: _openChildChat,
                    ),
                    _buildBigKioskButton(
                      title: 'Llamar a Familia',
                      subtitle: 'Papá, Mamá o Casa',
                      icon: Icons.phone_in_talk_rounded,
                      color: const Color(0xFF1565C0), // Azul clásico
                      onTap: _openCallFamilySheet,
                    ),
                    _buildBigKioskButton(
                      title: 'Cámara',
                      subtitle: 'Enviar foto al grupo',
                      icon: Icons.photo_camera_rounded,
                      color: const Color(0xFFD84315), // Naranja cálido
                      onTap: _openCameraAction,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBigKioskButton({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 125,
      child: ElevatedButton(
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          elevation: 5,
          shadowColor: color.withAlpha(120),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(40),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 44),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 14, color: Colors.white70),
                  ),
                ],
              ),
            ),
            const Icon(Icons.arrow_forward_ios_rounded, color: Colors.white70, size: 22),
          ],
        ),
      ),
    );
  }
}

/// Vista de Chat Simplificada para Niños (Modo Kiosco)
class ChildChatView extends StatefulWidget {
  final FamilyGroup group;
  final DatabaseService dbService;
  final NativeSmsBridge bridge;
  final HlcClock clock;
  final String childName;
  final String childPhone;
  final bool isAtHomeWifi;
  final List<FamilyNode> parentNodes;
  final List<FamilyMessage>? initialMessages;

  const ChildChatView({
    super.key,
    required this.group,
    required this.dbService,
    required this.bridge,
    required this.clock,
    required this.childName,
    required this.childPhone,
    required this.isAtHomeWifi,
    required this.parentNodes,
    this.initialMessages,
  });

  @override
  State<ChildChatView> createState() => _ChildChatViewState();
}

class _ChildChatViewState extends State<ChildChatView> {
  final TextEditingController _textCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  List<FamilyMessage> _messages = [];

  final List<String> _quickChips = [
    'Ya salgo 👍',
    'Estoy en casa 🏠',
    '¡Gol! ⚽',
    'Vale ❤️',
    '¿Venís a buscarme? 🚗',
  ];

  @override
  void initState() {
    super.initState();
    _messages = widget.initialMessages ?? [];
    if (widget.initialMessages == null) {
      _loadMessages();
    }
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadMessages() async {
    final msgs = await widget.dbService.getMessagesForGroup(widget.group.id, limit: 50);
    if (mounted) {
      setState(() => _messages = msgs);
    }
  }

  Future<void> _sendMessage(String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;

    final hlc = widget.clock.now().pack();
    final runtime = FamilyRuntime.instance;
    final newMsg = FamilyMessage(
      id: const Uuid().v4(),
      groupId: widget.group.id,
      senderId: runtime.isInitialized ? runtime.identity.nodeId : 'node_child_kiosk',
      text: clean,
      timestampHlc: hlc,
      deliveryStatus: widget.isAtHomeWifi
          ? MessageDeliveryStatus.deliveredP2p
          : MessageDeliveryStatus.sentSms,
    );

    if (widget.isAtHomeWifi && runtime.isInitialized) {
      // Por Wi-Fi: el cliente P2P lo guarda y lo sube al Hub (o lo encola si se corta)
      await runtime.p2pClient.sendMessage(newMsg);
    } else {
      await widget.dbService.insertMessage(newMsg);
    }

    // En la calle: SMS al Hub (o a un padre, que lo reenvía al Hub) con el atajo del
    // grupo como prefijo, para que el enrutador uSMS lo coloque en el chat correcto
    if (!widget.isAtHomeWifi) {
      await _sendViaSms(clean);
    }

    if (_textCtrl.text.isNotEmpty) {
      _textCtrl.clear();
    }
    if (mounted) {
      setState(() {
        _messages = [..._messages, newMsg];
      });
    }
  }

  Future<void> _sendViaSms(String text) async {
    final targets = [
      ...widget.parentNodes.where((n) => n.role == NodeRole.homeHub && n.phone.isNotEmpty),
      ...widget.parentNodes.where((n) => n.role == NodeRole.parent && n.phone.isNotEmpty),
    ];
    if (targets.isEmpty) return;
    final prefix = widget.group.shortCode;
    await widget.bridge.sendSms(
      phoneNumber: targets.first.phone,
      messageText: prefix != null && prefix.isNotEmpty ? '$prefix $text' : text,
    );
  }

  Future<void> _triggerSos() async {
    final runtime = FamilyRuntime.instance;
    if (runtime.isInitialized && runtime.p2pClient.isConnected) {
      await runtime.p2pClient.sendSosAlert(widget.childName, 'Ha pulsado el botón SOS del kiosco');
    } else {
      // Sin Wi-Fi: "SOS" por SMS dispara la alerta en el enrutador del Hub. Si el Hub
      // no tiene número, se avisa a cada padre directamente (lo leen aunque no tengan datos).
      final hubs = widget.parentNodes.where((n) => n.role == NodeRole.homeHub && n.phone.isNotEmpty).toList();
      final targets = hubs.isNotEmpty ? hubs : widget.parentNodes.where((n) => n.phone.isNotEmpty).toList();
      for (final t in targets) {
        await widget.bridge.sendSms(phoneNumber: t.phone, messageText: 'SOS');
      }
    }
    await _sendMessage('🚨 SOS - NECESITO AYUDA');
  }

  void _sendSosAlert() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.red, size: 28),
            SizedBox(width: 8),
            Text('¿Enviar Alerta SOS?'),
          ],
        ),
        content: const Text(
          'Se avisará de inmediato a todos los teléfonos de papá y mamá con una alarma de auxilio urgente.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(ctx);
              _triggerSos();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('SÍ, ENVIAR SOS'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Chat Familiar • ${widget.childName}'),
        backgroundColor: const Color(0xFF2E7D32),
        foregroundColor: Colors.white,
        actions: [
          TextButton.icon(
            onPressed: _sendSosAlert,
            icon: const Icon(Icons.emergency, color: Colors.white),
            label: const Text('SOS', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            style: TextButton.styleFrom(backgroundColor: Colors.red[800]),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          // Banner de modo
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            color: widget.isAtHomeWifi ? Colors.green.withAlpha(20) : Colors.blue.withAlpha(20),
            child: Text(
              widget.isAtHomeWifi
                  ? '🟢 Modo Wi-Fi en Casa (Sin costo)'
                  : '🔵 Modo SMS en la Calle (Enviando por SMS a Papá)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: widget.isAtHomeWifi ? Colors.green[800] : Colors.blue[800],
              ),
            ),
          ),

          // Lista de mensajes con tipografía grande y legible
          Expanded(
            child: ListView.builder(
              controller: _scrollCtrl,
              padding: const EdgeInsets.all(14),
              itemCount: _messages.length,
              itemBuilder: (ctx, idx) {
                final m = _messages[idx];
                final isMe = m.senderId == 'node_child_kiosk';
                return Align(
                  alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.of(context).size.width * 0.8,
                    ),
                    decoration: BoxDecoration(
                      color: isMe ? const Color(0xFFDCF8C6) : Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: const [
                        BoxShadow(color: Colors.black12, blurRadius: 2, offset: Offset(0, 1))
                      ],
                    ),
                    child: Text(
                      m.text,
                      style: const TextStyle(fontSize: 18),
                    ),
                  ),
                );
              },
            ),
          ),

          // Chips de respuestas rápidas
          Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _quickChips.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (ctx, idx) {
                final chipText = _quickChips[idx];
                return ActionChip(
                  label: Text(chipText, style: const TextStyle(fontSize: 14)),
                  backgroundColor: Colors.white,
                  onPressed: () => _sendMessage(chipText),
                );
              },
            ),
          ),

          // Input de texto grande
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(10.0),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _textCtrl,
                      style: const TextStyle(fontSize: 18),
                      decoration: InputDecoration(
                        hintText: 'Escribe aquí...',
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      ),
                      onSubmitted: _sendMessage,
                    ),
                  ),
                  const SizedBox(width: 8),
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: const Color(0xFF2E7D32),
                    child: IconButton(
                      icon: const Icon(Icons.send_rounded, color: Colors.white, size: 24),
                      onPressed: () => _sendMessage(_textCtrl.text),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
