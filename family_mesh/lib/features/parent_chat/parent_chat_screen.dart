import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/runtime/family_runtime.dart';
import 'package:uuid/uuid.dart';

import '../../ai_orchestrator/media_translator.dart';
import '../../core/database/database_service.dart';
import '../../core/database/hlc.dart';
import '../../core/database/models/group_model.dart';
import '../../core/database/models/message_model.dart';
import '../../core/database/models/node_model.dart';
import '../../core/native_bridge/native_sms_bridge.dart';

/// Estado de conectividad visual para los hijos/contactos
enum ChildConnectionState {
  wifiConnected, // 🟢 Conectado por Wi-Fi
  smsMode, // 🔵 Modo SMS (Nokia)
  sosAlert, // 🔴 SOS
}

/// Interfaz para Padres y Tutores (Paso 5.2 de PLAN_MAESTRO):
/// - Lista de chats individuales y grupales estilo WhatsApp en español
/// - Indicador visual al lado del nombre de cada hijo: 🟢 Wi-Fi, 🔵 Modo SMS (Nokia), 🔴 SOS
/// - Gestor visual de Permisos / Lista Blanca para autorizar números hacia los dumbphones
class ParentChatScreen extends StatefulWidget {
  final DatabaseService? dbService;
  final NativeSmsBridge? nativeBridge;
  final HlcClock? clock;
  /// Identidad del padre; por defecto la del dispositivo ([FamilyRuntime])
  final String? localParentId;
  final String? localParentName;

  final List<FamilyGroup>? initialGroups;
  final List<FamilyNode>? initialNodes;

  const ParentChatScreen({
    super.key,
    this.dbService,
    this.nativeBridge,
    this.clock,
    this.localParentId,
    this.localParentName,
    this.initialGroups,
    this.initialNodes,
  });

  @override
  State<ParentChatScreen> createState() => _ParentChatScreenState();
}

class _ParentChatScreenState extends State<ParentChatScreen> with SingleTickerProviderStateMixin {
  late final DatabaseService _db;
  late final HlcClock _clock;
  late final TabController _tabController;

  List<FamilyGroup> _groups = [];
  List<FamilyNode> _nodes = [];
  Map<String, FamilyMessage?> _lastGroupMessages = {};
  Map<String, ChildConnectionState> _nodeConnectionStates = {};
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _db = widget.dbService ?? DatabaseService();
    final runtime = FamilyRuntime.instance;
    _clock = widget.clock ?? (runtime.isInitialized ? runtime.clock : HlcClock(localNodeId: _localParentId));
    _tabController = TabController(length: 2, vsync: this);

    if (widget.initialGroups != null && widget.initialNodes != null) {
      _groups = List.from(widget.initialGroups!);
      _nodes = List.from(widget.initialNodes!);
      _nodeConnectionStates = _calculateStates(_nodes);
      _isLoading = false;
    } else {
      _loadData();
    }
  }

  static Map<String, ChildConnectionState> _calculateStates(List<FamilyNode> nodes) {
    final states = <String, ChildConnectionState>{};
    for (final n in nodes) {
      if (n.role == NodeRole.childDumbphone) {
        states[n.id] = ChildConnectionState.smsMode;
      } else if (n.role == NodeRole.childKiosk) {
        states[n.id] = ChildConnectionState.wifiConnected;
      } else {
        states[n.id] = ChildConnectionState.wifiConnected;
      }
    }
    return states;
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    try {
      final nodes = await _db.getAllNodes();
      final groups = await _db.getAllGroups();

      final lastMsgs = <String, FamilyMessage?>{};
      for (final g in groups) {
        final msgs = await _db.getMessagesForGroup(g.id, limit: 1);
        lastMsgs[g.id] = msgs.isNotEmpty ? msgs.last : null;
      }

      final states = _calculateStates(nodes);

      if (mounted) {
        setState(() {
          _nodes = nodes;
          _groups = groups;
          _lastGroupMessages = lastMsgs;
          _nodeConnectionStates = states;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _triggerMockSos(String childNodeId) {
    setState(() {
      _nodeConnectionStates[childNodeId] = ChildConnectionState.sosAlert;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('🚨 Alerta SOS simulada activada en el terminal del hijo'),
        backgroundColor: Colors.redAccent,
      ),
    );
  }

  void _resolveSos(String childNodeId) {
    setState(() {
      final node = _nodes.firstWhere((n) => n.id == childNodeId);
      _nodeConnectionStates[childNodeId] = node.role == NodeRole.childDumbphone
          ? ChildConnectionState.smsMode
          : ChildConnectionState.wifiConnected;
    });
  }

  String get _localParentId {
    final runtime = FamilyRuntime.instance;
    return widget.localParentId ?? (runtime.isInitialized ? runtime.identity.nodeId : 'node_parent_carlos');
  }

  String get _localParentName {
    final runtime = FamilyRuntime.instance;
    return widget.localParentName ?? (runtime.isInitialized ? runtime.identity.deviceName : 'Papa');
  }

  /// Propaga un cambio del directorio al Hub (o lo aplica directamente si este móvil es el Hub)
  Future<void> _propagateNode(FamilyNode node) async {
    final runtime = FamilyRuntime.instance;
    if (!runtime.isInitialized || runtime.isHubRunning) return;
    await runtime.p2pClient.pushDirectoryUpdate(nodes: [node]);
  }

  Future<void> _toggleNodeApproval(FamilyNode node, bool approved) async {
    final updated = node.copyWith(
      isApproved: approved,
      updatedAtHlc: _clock.now().pack(),
    );
    setState(() {
      final index = _nodes.indexWhere((n) => n.id == node.id);
      if (index != -1) {
        _nodes[index] = updated;
      }
    });
    await _db.upsertNode(updated);
    await _propagateNode(updated);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            approved
                ? '${node.name} autorizado en la Lista Blanca'
                : '${node.name} bloqueado por el Cortafuegos',
          ),
          backgroundColor: approved ? Colors.teal : Colors.orange[800],
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _showAddWhitelistDialog() async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController(text: '+346');
    String selectedRole = 'familiar';

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.person_add_alt_1_rounded, color: Colors.teal),
              SizedBox(width: 10),
              Text('Autorizar Contacto'),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Añade un número de teléfono a la Lista Blanca para permitir que escriba y reciba mensajes de los dumbphones infantiles.',
                  style: TextStyle(fontSize: 13, color: Colors.grey),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nombre o Parentesco (ej: Abuela Carmen)',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.badge_outlined),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Teléfono Móvil',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.phone),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedRole,
                  decoration: const InputDecoration(
                    labelText: 'Categoría',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'familiar', child: Text('Familiar Cercano (Abuelos/Tíos)')),
                    DropdownMenuItem(value: 'colegio', child: Text('Colegio / Actividades')),
                    DropdownMenuItem(value: 'amigo', child: Text('Amigo de Confianza')),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => selectedRole = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: () async {
                final name = nameCtrl.text.trim();
                final phone = phoneCtrl.text.trim();
                if (name.isNotEmpty && phone.length >= 6) {
                  final newNode = FamilyNode(
                    id: 'node_contact_${const Uuid().v4().substring(0, 8)}',
                    name: name,
                    role: NodeRole.parent,
                    model: 'Contacto Externo',
                    capabilities: ['sms'],
                    phone: phone,
                    isApproved: true,
                    updatedAtHlc: _clock.now().pack(),
                  );
                  await _db.upsertNode(newNode);
                  await _propagateNode(newNode);
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadData();
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.teal,
                foregroundColor: Colors.white,
              ),
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('FamilyMesh Chat', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            Text('Modo Padres • Supervisión Activa', style: TextStyle(fontSize: 12, color: Colors.white70)),
          ],
        ),
        backgroundColor: const Color(0xFF075E54), // Verde WhatsApp premium
        foregroundColor: Colors.white,
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: Colors.white,
          indicatorWeight: 3,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white60,
          tabs: const [
            Tab(icon: Icon(Icons.chat_rounded), text: 'Chats Familiares'),
            Tab(icon: Icon(Icons.verified_user_rounded), text: 'Lista Blanca / Permisos'),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Actualizar',
            onPressed: _loadData,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFF075E54)))
          : TabBarView(
              controller: _tabController,
              children: [
                _buildChatsListTab(),
                _buildWhitelistTab(),
              ],
            ),
      floatingActionButton: _tabController.index == 1
          ? FloatingActionButton.extended(
              onPressed: _showAddWhitelistDialog,
              backgroundColor: const Color(0xFF075E54),
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('Autorizar Número'),
            )
          : null,
    );
  }

  Widget _buildChatsListTab() {
    if (_groups.isEmpty && _nodes.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.forum_outlined, size: 64, color: Colors.grey),
              const SizedBox(height: 12),
              const Text(
                'No hay chats activos todavía.',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'Sembrá datos de prueba en la pestaña nativa o realiza la configuración de Mesa Redonda.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _loadData,
                icon: const Icon(Icons.refresh),
                label: const Text('Recargar Datos'),
              ),
            ],
          ),
        ),
      );
    }

    final childNodes = _nodes.where((n) => n.role == NodeRole.childDumbphone || n.role == NodeRole.childKiosk).toList();

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        // Sección 1: Chats de Grupos Familiares
        if (_groups.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              'GRUPOS FAMILIARES',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 1),
            ),
          ),
          ..._groups.map((group) {
            final lastMsg = _lastGroupMessages[group.id];
            // Verificar si algún miembro del grupo tiene SOS activo
            final hasSosInGroup = group.memberNodeIds.any(
              (id) => _nodeConnectionStates[id] == ChildConnectionState.sosAlert,
            );

            return ListTile(
              leading: Stack(
                children: [
                  CircleAvatar(
                    backgroundColor: hasSosInGroup ? Colors.red[800] : const Color(0xFF128C7E),
                    radius: 24,
                    child: Icon(
                      hasSosInGroup ? Icons.warning_rounded : Icons.group,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                  if (hasSosInGroup)
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        padding: const EdgeInsets.all(2),
                        decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                        child: const Icon(Icons.circle, color: Colors.red, size: 12),
                      ),
                    ),
                ],
              ),
              title: Row(
                children: [
                  Text(group.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  if (group.shortCode != null) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.grey.withAlpha(30),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text('Atajo: ${group.shortCode}', style: const TextStyle(fontSize: 10, color: Colors.grey)),
                    ),
                  ],
                ],
              ),
              subtitle: Text(
                lastMsg != null ? lastMsg.text : 'Toca para iniciar conversación...',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: hasSosInGroup ? Colors.red[900] : Colors.grey[700],
                  fontWeight: hasSosInGroup ? FontWeight.bold : FontWeight.normal,
                ),
              ),
              trailing: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: Colors.grey),
                  const SizedBox(height: 4),
                  Text('${group.memberNodeIds.length} miembros', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                ],
              ),
              onTap: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ParentConversationScreen(
                      group: group,
                      dbService: _db,
                      clock: _clock,
                      senderId: _localParentId,
                      senderName: _localParentName,
                      nodes: _nodes,
                    ),
                  ),
                );
                _loadData();
              },
            );
          }),
          const Divider(height: 24),
        ],

        // Sección 2: Dispositivos de Hijos con Indicadores Visuales (Paso 5.2)
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            'HIJOS Y CONEXIONES DIRECTAS',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 1),
          ),
        ),
        if (childNodes.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No hay hijos registrados en la red familiar.', style: TextStyle(color: Colors.grey)),
          )
        else
          ...childNodes.map((child) {
            final state = _nodeConnectionStates[child.id] ?? ChildConnectionState.smsMode;
            return Card(
              margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: state == ChildConnectionState.sosAlert ? Colors.red : Colors.transparent,
                  width: state == ChildConnectionState.sosAlert ? 2 : 0,
                ),
              ),
              child: ListTile(
                leading: Stack(
                  children: [
                    CircleAvatar(
                      backgroundColor: _getStateColor(state).withAlpha(40),
                      radius: 22,
                      child: Icon(
                        child.role == NodeRole.childDumbphone ? Icons.phone_android : Icons.tablet_android,
                        color: _getStateColor(state),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: _buildBadgeDot(state),
                    ),
                  ],
                ),
                title: Row(
                  children: [
                    Text(child.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(width: 8),
                    _buildStatePill(state),
                  ],
                ),
                subtitle: Text('${child.phone} • ${child.model}'),
                trailing: PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert),
                  onSelected: (val) {
                    if (val == 'sos') {
                      _triggerMockSos(child.id);
                    } else if (val == 'resolve_sos') {
                      _resolveSos(child.id);
                    } else if (val == 'sms_mode') {
                      setState(() => _nodeConnectionStates[child.id] = ChildConnectionState.smsMode);
                    } else if (val == 'wifi_mode') {
                      setState(() => _nodeConnectionStates[child.id] = ChildConnectionState.wifiConnected);
                    }
                  },
                  itemBuilder: (ctx) => [
                    if (state == ChildConnectionState.sosAlert)
                      const PopupMenuItem(value: 'resolve_sos', child: Text('✅ Resolver Alerta SOS'))
                    else
                      const PopupMenuItem(value: 'sos', child: Text('🔴 Simular Alerta SOS')),
                    const PopupMenuItem(value: 'wifi_mode', child: Text('🟢 Forzar Modo Wi-Fi')),
                    const PopupMenuItem(value: 'sms_mode', child: Text('🔵 Forzar Modo SMS (Nokia)')),
                  ],
                ),
                onTap: () {
                  // Buscar si hay un grupo directo o abrir el principal
                  final targetGroup = _groups.isNotEmpty ? _groups.first : null;
                  if (targetGroup != null) {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ParentConversationScreen(
                          group: targetGroup,
                          dbService: _db,
                          clock: _clock,
                          senderId: _localParentId,
                          senderName: _localParentName,
                          nodes: _nodes,
                          targetChild: child,
                        ),
                      ),
                    );
                  }
                },
              ),
            );
          }),
      ],
    );
  }

  Widget _buildWhitelistTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Tarjeta informativa del cortafuegos
        Card(
          color: Colors.teal.withAlpha(20),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Colors.teal),
          ),
          child: const Padding(
            padding: EdgeInsets.all(16.0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.shield_outlined, color: Colors.teal, size: 28),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Cortafuegos y Filtro de Lista Blanca',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.teal),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Los dumbphones de los niños no tienen acceso a Internet. Para protegerlos de spam y desconocidos, el Home Hub bloquea cualquier SMS que provenga de un número no aprobado en esta lista.',
                        style: TextStyle(fontSize: 12, height: 1.3),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Contactos en el Sistema (${_nodes.length})',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            TextButton.icon(
              onPressed: _showAddWhitelistDialog,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Nuevo'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ..._nodes.map((node) {
          final isChild = node.role == NodeRole.childDumbphone || node.role == NodeRole.childKiosk;
          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: SwitchListTile(
              secondary: CircleAvatar(
                backgroundColor: node.isApproved ? Colors.teal : Colors.grey[400],
                foregroundColor: Colors.white,
                child: Icon(
                  isChild
                      ? Icons.child_care
                      : node.role == NodeRole.homeHub
                          ? Icons.router
                          : Icons.person,
                  size: 20,
                ),
              ),
              title: Text(node.name, style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text('${node.phone} • [${node.role}]'),
              value: node.isApproved,
              activeThumbColor: Colors.teal,
              onChanged: (val) => _toggleNodeApproval(node, val),
            ),
          );
        }),
      ],
    );
  }

  Color _getStateColor(ChildConnectionState state) {
    switch (state) {
      case ChildConnectionState.wifiConnected:
        return Colors.green;
      case ChildConnectionState.smsMode:
        return Colors.blue;
      case ChildConnectionState.sosAlert:
        return Colors.red;
    }
  }

  Widget _buildBadgeDot(ChildConnectionState state) {
    return Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        color: _getStateColor(state),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
      ),
    );
  }

  Widget _buildStatePill(ChildConnectionState state) {
    String label;
    Color color;
    switch (state) {
      case ChildConnectionState.wifiConnected:
        label = '🟢 Wi-Fi';
        color = Colors.green;
        break;
      case ChildConnectionState.smsMode:
        label = '🔵 Modo SMS (Nokia)';
        color = Colors.blue;
        break;
      case ChildConnectionState.sosAlert:
        label = '🔴 ALERTA SOS';
        color = Colors.red;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(25),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withAlpha(80)),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold),
      ),
    );
  }
}

/// Pantalla de Conversación Individual / Grupal de Padres
class ParentConversationScreen extends StatefulWidget {
  final FamilyGroup group;
  final DatabaseService dbService;
  final HlcClock clock;
  final String senderId;
  final String senderName;
  final List<FamilyNode> nodes;
  final FamilyNode? targetChild;

  const ParentConversationScreen({
    super.key,
    required this.group,
    required this.dbService,
    required this.clock,
    required this.senderId,
    required this.senderName,
    required this.nodes,
    this.targetChild,
  });

  @override
  State<ParentConversationScreen> createState() => _ParentConversationScreenState();
}

class _ParentConversationScreenState extends State<ParentConversationScreen> {
  final TextEditingController _msgController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  List<FamilyMessage> _messages = [];
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    _loadMessages();
  }

  @override
  void dispose() {
    _msgController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadMessages() async {
    final msgs = await widget.dbService.getMessagesForGroup(widget.group.id, limit: 100);
    if (mounted) {
      setState(() => _messages = msgs);
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage({String? customText, String? attachmentPath}) async {
    final text = (customText ?? _msgController.text).trim();
    if (text.isEmpty && attachmentPath == null) return;

    setState(() => _isSending = true);

    final hlc = widget.clock.now().pack();
    final messageId = const Uuid().v4();

    final newMsg = FamilyMessage(
      id: messageId,
      groupId: widget.group.id,
      senderId: widget.senderId,
      text: text,
      attachmentPath: attachmentPath,
      timestampHlc: hlc,
      deliveryStatus: MessageDeliveryStatus.deliveredP2p,
    );

    final runtime = FamilyRuntime.instance;
    if (runtime.isInitialized && runtime.isHubRunning) {
      // Este móvil es el Hub: guardar y difundir (incluye SMS a los Nokia del grupo)
      await widget.dbService.insertMessage(newMsg);
      await runtime.hubServer.publishLocalMessage(newMsg);
    } else if (runtime.isInitialized) {
      // Se envía al Hub, que hace llegar el SMS a los dumbphones y actualiza su
      // ventana de contexto. Sin conexión queda pendiente y se sube al reconectar.
      final sent = await runtime.p2pClient.sendMessage(
        newMsg.copyWith(deliveryStatus: MessageDeliveryStatus.pending),
      );
      if (!sent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sin conexión con el Hub: el mensaje se enviará al reconectar')),
        );
      }
    } else {
      await widget.dbService.insertMessage(newMsg);
    }

    _msgController.clear();
    setState(() => _isSending = false);
    await _loadMessages();
  }

  /// Simulación de envío de foto traducida automáticamente por IA para dumbphones (Fase 4 y 5)
  Future<void> _sendPhotoWithAiTranslation() async {
    final translator = MediaTranslator();
    const samplePhotoCaption = 'Pizza familiar en la mesa del comedor';
    final translatedSms = await translator.translatePhotoToSms(
      groupName: widget.group.name,
      senderName: widget.senderName,
      imagePath: 'assets/sample_photo.jpg',
      caption: samplePhotoCaption,
    );

    await _sendMessage(
      customText: translatedSms,
      attachmentPath: 'assets/sample_photo.jpg',
    );

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Foto procesada por IA y traducida a SMS: "$translatedSms"'),
          backgroundColor: Colors.teal[800],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasDumbphoneMembers = widget.group.memberNodeIds.any((id) {
      final n = widget.nodes.cast<FamilyNode?>().firstWhere((node) => node?.id == id, orElse: () => null);
      return n?.isDumbphone == true;
    });

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.group.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
            Text(
              hasDumbphoneMembers
                  ? 'Incluye terminales Nokia (uSMS asistido)'
                  : 'Red Mesh Wi-Fi directa',
              style: const TextStyle(fontSize: 11, color: Colors.white70),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF075E54),
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.photo_camera_rounded),
            tooltip: 'Enviar foto traducida por IA',
            onPressed: _sendPhotoWithAiTranslation,
          ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          color: const Color(0xFFECE5DD), // Color de fondo clásico WhatsApp
        ),
        child: Column(
          children: [
            // Banner informativo si hay miembros con Nokia
            if (hasDumbphoneMembers)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                color: Colors.blue.withAlpha(30),
                child: const Row(
                  children: [
                    Icon(Icons.sms_outlined, size: 18, color: Colors.blueAccent),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Los mensajes se retransmiten automáticamente por SMS a los Nokia del grupo.',
                        style: TextStyle(fontSize: 11, color: Colors.blueGrey),
                      ),
                    ),
                  ],
                ),
              ),

            // Lista de Mensajes
            Expanded(
              child: _messages.isEmpty
                  ? Center(
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white70,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text('Sé el primero en escribir en este grupo familiar.'),
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      itemCount: _messages.length,
                      itemBuilder: (ctx, idx) {
                        final m = _messages[idx];
                        final isMe = m.senderId == widget.senderId;
                        final senderNode = widget.nodes.cast<FamilyNode?>().firstWhere(
                              (n) => n?.id == m.senderId,
                              orElse: () => null,
                            );
                        final senderLabel = isMe ? 'Tú' : (senderNode?.name ?? m.senderId);

                        return Align(
                          alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
                          child: Container(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            constraints: BoxConstraints(
                              maxWidth: MediaQuery.of(context).size.width * 0.78,
                            ),
                            decoration: BoxDecoration(
                              color: isMe ? const Color(0xFFDCF8C6) : Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black12,
                                  offset: Offset(0, 1),
                                  blurRadius: 1,
                                )
                              ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (!isMe)
                                  Text(
                                    senderLabel,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                      color: Color(0xFF075E54),
                                    ),
                                  ),
                                if (m.attachmentPath != null) ...[
                                  Container(
                                    height: 120,
                                    margin: const EdgeInsets.symmetric(vertical: 4),
                                    decoration: BoxDecoration(
                                      color: Colors.grey[300],
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    alignment: Alignment.center,
                                    child: const Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Icon(Icons.image, size: 36, color: Colors.grey),
                                        SizedBox(height: 4),
                                        Text('Foto Familiar (Adjunto)', style: TextStyle(fontSize: 11, color: Colors.black54)),
                                      ],
                                    ),
                                  ),
                                ],
                                Text(m.text, style: const TextStyle(fontSize: 15)),
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    if (m.rawSmsOrigin != null)
                                      const Padding(
                                        padding: EdgeInsets.only(right: 4),
                                        child: Icon(Icons.sms, size: 11, color: Colors.blueAccent),
                                      ),
                                    Text(
                                      m.deliveryStatus == MessageDeliveryStatus.deliveredP2p ? '✓✓' : '✓',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: m.deliveryStatus == MessageDeliveryStatus.deliveredP2p
                                            ? Colors.blue
                                            : Colors.grey,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),

            // Barra de entrada de texto
            SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                color: Colors.white,
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.camera_alt, color: Color(0xFF075E54)),
                      tooltip: 'Adjuntar Foto (IA)',
                      onPressed: _sendPhotoWithAiTranslation,
                    ),
                    Expanded(
                      child: TextField(
                        controller: _msgController,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: InputDecoration(
                          hintText: 'Escribe un mensaje familiar...',
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: BorderSide.none,
                          ),
                          filled: true,
                          fillColor: const Color(0xFFF0F0F0),
                        ),
                        onSubmitted: (_) => _sendMessage(),
                      ),
                    ),
                    const SizedBox(width: 6),
                    CircleAvatar(
                      backgroundColor: const Color(0xFF075E54),
                      radius: 22,
                      child: IconButton(
                        icon: _isSending
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                            : const Icon(Icons.send, color: Colors.white, size: 20),
                        onPressed: _isSending ? null : () => _sendMessage(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
