import 'dart:convert';

/// Roles de dispositivo en la red FamilyMesh
class NodeRole {
  static const String homeHub = 'home_hub';
  static const String parent = 'parent';
  static const String childDumbphone = 'child_dumbphone';
  static const String childKiosk = 'child_kiosk';
}

/// Modelo que representa un nodo/dispositivo en la red familiar
class FamilyNode {
  final String id;
  final String name;
  final String role; // home_hub, parent, child_dumbphone, child_kiosk
  final String model; // ej: "Nokia 3310", "Pixel 4a", "iPhone 13"
  final List<String> capabilities; // ['sms', 'ble', 'j2me', 'web', 'kiosk']
  final String phone; // Número telefónico normalizado
  final String? macAddress; // Dirección Bluetooth si aplica
  final bool isApproved; // Lista blanca para cortafuegos de mensajes
  final String updatedAtHlc;

  const FamilyNode({
    required this.id,
    required this.name,
    required this.role,
    required this.model,
    required this.capabilities,
    required this.phone,
    this.macAddress,
    this.isApproved = true,
    required this.updatedAtHlc,
  });

  bool get isDumbphone => role == NodeRole.childDumbphone;
  String? get phoneNumber => phone;

  Map<String, dynamic> toJson() => toMap();

  factory FamilyNode.fromJson(Map<String, dynamic> json) => FamilyNode.fromMap(json);

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'role': role,
      'model': model,
      'capabilities': jsonEncode(capabilities),
      'phone': phone,
      'mac_address': macAddress,
      'is_approved': isApproved ? 1 : 0,
      'updated_at_hlc': updatedAtHlc,
    };
  }

  factory FamilyNode.fromMap(Map<String, dynamic> map) {
    List<String> caps = [];
    if (map['capabilities'] != null) {
      try {
        final decoded = jsonDecode(map['capabilities'] as String);
        if (decoded is List) {
          caps = decoded.map((e) => e.toString()).toList();
        }
      } catch (_) {
        caps = [];
      }
    }

    return FamilyNode(
      id: map['id'] as String,
      name: map['name'] as String,
      role: map['role'] as String,
      model: map['model'] as String,
      capabilities: caps,
      phone: map['phone'] as String,
      macAddress: map['mac_address'] as String?,
      isApproved: (map['is_approved'] as int? ?? 1) == 1,
      updatedAtHlc: map['updated_at_hlc'] as String,
    );
  }

  FamilyNode copyWith({
    String? id,
    String? name,
    String? role,
    String? model,
    List<String>? capabilities,
    String? phone,
    String? macAddress,
    bool? isApproved,
    String? updatedAtHlc,
  }) {
    return FamilyNode(
      id: id ?? this.id,
      name: name ?? this.name,
      role: role ?? this.role,
      model: model ?? this.model,
      capabilities: capabilities ?? this.capabilities,
      phone: phone ?? this.phone,
      macAddress: macAddress ?? this.macAddress,
      isApproved: isApproved ?? this.isApproved,
      updatedAtHlc: updatedAtHlc ?? this.updatedAtHlc,
    );
  }
}
