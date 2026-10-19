/// Estados de entrega de un mensaje en la red FamilyMesh
class MessageDeliveryStatus {
  static const String pending = 'pending';
  static const String sentSms = 'sent_sms';
  static const String deliveredP2p = 'delivered_p2p';
  static const String failed = 'failed';
}

/// Modelo que representa un mensaje en el sistema FamilyMesh
class FamilyMessage {
  final String id;
  final String groupId;
  final String senderId;
  final String text;
  final String? attachmentPath;

  /// HLC de creación (orden cronológico del chat, inmutable)
  final String timestampHlc;

  /// HLC de la última modificación (estado de entrega, borrado...).
  /// Es la versión que usa la fusión CRDT LWW. Si es nulo equivale a [timestampHlc].
  final String? updatedAtHlc;
  final String deliveryStatus;
  final bool isDeleted;
  final String? rawSmsOrigin;

  const FamilyMessage({
    required this.id,
    required this.groupId,
    required this.senderId,
    required this.text,
    this.attachmentPath,
    required this.timestampHlc,
    this.updatedAtHlc,
    this.deliveryStatus = MessageDeliveryStatus.pending,
    this.isDeleted = false,
    this.rawSmsOrigin,
  });

  String get texto => text;

  /// Versión efectiva para la fusión LWW
  String get versionHlc => updatedAtHlc ?? timestampHlc;

  Map<String, dynamic> toJson() => toMap();

  factory FamilyMessage.fromJson(Map<String, dynamic> json) => FamilyMessage.fromMap(json);

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'group_id': groupId,
      'sender_id': senderId,
      'text': text,
      'attachment_path': attachmentPath,
      'timestamp_hlc': timestampHlc,
      'updated_at_hlc': versionHlc,
      'delivery_status': deliveryStatus,
      'is_deleted': isDeleted ? 1 : 0,
      'raw_sms_origin': rawSmsOrigin,
    };
  }

  factory FamilyMessage.fromMap(Map<String, dynamic> map) {
    return FamilyMessage(
      id: map['id'] as String,
      groupId: map['group_id'] as String,
      senderId: map['sender_id'] as String,
      text: map['text'] as String,
      attachmentPath: map['attachment_path'] as String?,
      timestampHlc: map['timestamp_hlc'] as String,
      updatedAtHlc: map['updated_at_hlc'] as String?,
      deliveryStatus: map['delivery_status'] as String? ?? MessageDeliveryStatus.pending,
      isDeleted: (map['is_deleted'] as int? ?? 0) == 1,
      rawSmsOrigin: map['raw_sms_origin'] as String?,
    );
  }

  FamilyMessage copyWith({
    String? id,
    String? groupId,
    String? senderId,
    String? text,
    String? attachmentPath,
    String? timestampHlc,
    String? updatedAtHlc,
    String? deliveryStatus,
    bool? isDeleted,
    String? rawSmsOrigin,
  }) {
    return FamilyMessage(
      id: id ?? this.id,
      groupId: groupId ?? this.groupId,
      senderId: senderId ?? this.senderId,
      text: text ?? this.text,
      attachmentPath: attachmentPath ?? this.attachmentPath,
      timestampHlc: timestampHlc ?? this.timestampHlc,
      updatedAtHlc: updatedAtHlc ?? this.updatedAtHlc,
      deliveryStatus: deliveryStatus ?? this.deliveryStatus,
      isDeleted: isDeleted ?? this.isDeleted,
      rawSmsOrigin: rawSmsOrigin ?? this.rawSmsOrigin,
    );
  }
}
