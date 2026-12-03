import 'usms_codec.dart';

/// Convierte fotos y notas de voz en un SMS de texto para los Nokia de la
/// familia. No usa servicios externos: el texto sale del pie de foto o de un
/// mensaje fijo, y todo se queda en el dispositivo.
///
/// Formato: "[Grupo] Remitente (Foto): pie de foto"
class MediaSms {
  const MediaSms._();

  /// SMS para una foto. Si no hay pie de foto, se usa un texto genérico.
  static String photo({
    required String groupName,
    required String senderName,
    String? caption,
  }) {
    final content = (caption != null && caption.trim().isNotEmpty)
        ? caption.trim()
        : 'Foto familiar compartida por $senderName';
    return format(
      groupName: groupName,
      senderName: senderName,
      tag: 'Foto',
      content: content,
    );
  }

  /// SMS para una nota de voz. Si no hay texto, se avisa de que hay un audio.
  static String audio({
    required String groupName,
    required String senderName,
    String? text,
  }) {
    final content = (text != null && text.trim().isNotEmpty)
        ? text.trim()
        : 'Nota de voz de $senderName. Escuchala en la app.';
    return format(
      groupName: groupName,
      senderName: senderName,
      tag: 'Audio',
      content: content,
    );
  }

  /// Ensambla el mensaje con su encabezado de grupo, lo pasa a GSM-7 y lo
  /// recorta para que quepa en un solo SMS (160 septetos).
  static String format({
    required String groupName,
    required String senderName,
    required String tag,
    required String content,
  }) {
    final cleanGroup = UsmsCodec.sanitizeToGsm7(groupName);
    final cleanSender = UsmsCodec.sanitizeToGsm7(senderName);
    final cleanContent = UsmsCodec.sanitizeToGsm7(content);

    final rawMessage = '[$cleanGroup] $cleanSender ($tag): $cleanContent';

    // Los corchetes del prefijo cuentan doble en GSM-7.
    if (UsmsCodec.gsm7Length(rawMessage) > UsmsCodec.singleSmsLimit) {
      final prefix = '[$cleanGroup] $cleanSender ($tag): ';
      final availableChars =
          UsmsCodec.singleSmsLimit - UsmsCodec.gsm7Length(prefix);
      if (availableChars > 20) {
        var body = cleanContent;
        while (body.isNotEmpty &&
            UsmsCodec.gsm7Length(body) > availableChars - 3) {
          body = body.substring(0, body.length - 1);
        }
        return '$prefix${body.trimRight()}...';
      }
    }

    return rawMessage;
  }
}
