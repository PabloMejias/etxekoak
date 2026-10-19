import 'dart:convert';

/// Modelo que representa un grupo familiar de chat (ej: Casa, Niños, Emergencias)
class FamilyGroup {
  final String id;
  final String name;
  final List<String> memberNodeIds;
  final String? shortCode; // Atajo corto para SMS desde dumbphones (ej: 'c', '1', 'casa')
  final String updatedAtHlc;

  const FamilyGroup({
    required this.id,
    required this.name,
    required this.memberNodeIds,
    this.shortCode,
    required this.updatedAtHlc,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'member_node_ids': jsonEncode(memberNodeIds),
      'short_code': shortCode?.toLowerCase().trim(),
      'updated_at_hlc': updatedAtHlc,
    };
  }

  factory FamilyGroup.fromMap(Map<String, dynamic> map) {
    List<String> members = [];
    if (map['member_node_ids'] != null) {
      try {
        final decoded = jsonDecode(map['member_node_ids'] as String);
        if (decoded is List) {
          members = decoded.map((e) => e.toString()).toList();
        }
      } catch (_) {
        members = [];
      }
    }

    return FamilyGroup(
      id: map['id'] as String,
      name: map['name'] as String,
      memberNodeIds: members,
      shortCode: map['short_code'] as String?,
      updatedAtHlc: map['updated_at_hlc'] as String,
    );
  }

  FamilyGroup copyWith({
    String? id,
    String? name,
    List<String>? memberNodeIds,
    String? shortCode,
    String? updatedAtHlc,
  }) {
    return FamilyGroup(
      id: id ?? this.id,
      name: name ?? this.name,
      memberNodeIds: memberNodeIds ?? this.memberNodeIds,
      shortCode: shortCode ?? this.shortCode,
      updatedAtHlc: updatedAtHlc ?? this.updatedAtHlc,
    );
  }
}
