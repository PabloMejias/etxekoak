/// Registro de la ventana de contexto de SMS para dumbphones/teléfonos básicos.
/// Permite que un niño responda un SMS natural (sin códigos ni prefijos) y el sistema
/// enrute automáticamente la respuesta al grupo o padre correcto.
class SmsContextWindow {
  final String childPhone; // Teléfono normalizado del niño
  final String childNodeId; // ID del nodo hijo registrado
  final String lastGroupId; // Último grupo desde el cual se le envió un SMS
  final String lastSenderId; // Último nodo/persona que le escribió
  final int lastMessageTimestamp; // Época en milisegundos del último SMS enviado
  final String updatedAtHlc; // Timestamp HLC para sincronización CRDT

  const SmsContextWindow({
    required this.childPhone,
    required this.childNodeId,
    required this.lastGroupId,
    required this.lastSenderId,
    required this.lastMessageTimestamp,
    required this.updatedAtHlc,
  });

  Map<String, dynamic> toMap() {
    return {
      'child_phone': childPhone,
      'child_node_id': childNodeId,
      'last_group_id': lastGroupId,
      'last_sender_id': lastSenderId,
      'last_message_timestamp': lastMessageTimestamp,
      'updated_at_hlc': updatedAtHlc,
    };
  }

  factory SmsContextWindow.fromMap(Map<String, dynamic> map) {
    return SmsContextWindow(
      childPhone: map['child_phone'] as String,
      childNodeId: map['child_node_id'] as String,
      lastGroupId: map['last_group_id'] as String,
      lastSenderId: map['last_sender_id'] as String,
      lastMessageTimestamp: map['last_message_timestamp'] as int,
      updatedAtHlc: map['updated_at_hlc'] as String,
    );
  }

  SmsContextWindow copyWith({
    String? childPhone,
    String? childNodeId,
    String? lastGroupId,
    String? lastSenderId,
    int? lastMessageTimestamp,
    String? updatedAtHlc,
  }) {
    return SmsContextWindow(
      childPhone: childPhone ?? this.childPhone,
      childNodeId: childNodeId ?? this.childNodeId,
      lastGroupId: lastGroupId ?? this.lastGroupId,
      lastSenderId: lastSenderId ?? this.lastSenderId,
      lastMessageTimestamp: lastMessageTimestamp ?? this.lastMessageTimestamp,
      updatedAtHlc: updatedAtHlc ?? this.updatedAtHlc,
    );
  }
}
