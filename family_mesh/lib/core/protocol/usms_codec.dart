/// Módulo de Protocolo uSMS: Códec de compresión GSM-7 y formateador de mensajes
/// Diseñado para garantizar que mensajes modernos entre smartphones y teléfonos básicos (Nokia/Dumbphones)
/// aprovechen los 160 septetos estándar sin saltar a codificación UCS-2 (que reduce el límite a 70 chars).
/// Nota: `totalChars` y los límites se expresan en septetos GSM-7 ([ ] { } ~ ^ | \ € cuentan doble).
class UsmsCodec {
  /// Límite de caracteres en un único SMS en GSM-7
  static const int singleSmsLimit = 160;

  /// Límite de caracteres por segmento en mensajes multipart (concatenados)
  static const int multipartSegmentLimit = 153;

  /// Diccionario enriquecido de transcripción de emojis hacia representaciones de texto ASCII
  static final Map<String, String> emojiFallbacks = {
    // Afecto y amor
    '❤️': '<3',
    '💕': '<3',
    '💖': '<3',
    '💗': '<3',
    '💓': '<3',
    '💙': '<3',
    '💚': '<3',
    '💛': '<3',
    '💜': '<3',
    '🧡': '<3',
    '🤍': '<3',
    '🤎': '<3',
    '🖤': '<3',
    '😘': ':*',
    '😗': ':*',
    '😙': ':*',
    '😚': ':*',
    '😍': '*.*',

    // Expresiones y gestos
    '👍': '(OK)',
    '👍🏻': '(OK)',
    '👍🏼': '(OK)',
    '👍🏽': '(OK)',
    '👍🏾': '(OK)',
    '👍🏿': '(OK)',
    '👎': '(NO)',
    '👌': '(OK)',
    '✌️': '(V)',
    '👏': '[Aplausos]',
    '🙌': '[Hurra]',
    '🙏': '[Gracias]',
    '💪': '[Fuerza]',
    '🤝': '[Trato]',

    // Caritas comunes
    '😀': ':D',
    '😃': ':D',
    '😄': ':D',
    '😁': ':D',
    '😆': ':D',
    '😂': ':D',
    '🤣': ':D',
    '😊': ':)',
    '🙂': ':)',
    '🙃': '(:',
    '😉': ';)',
    '😋': ':P',
    '😜': ';P',
    '😝': ':P',
    '🤔': '?',
    '🤨': '?',
    '😐': ':|',
    '😑': ':|',
    '😶': '...',
    '🙄': 'o_O',
    '😏': ';)',
    '😣': 'x(',
    '😥': ':(',
    '😮': ':O',
    '🤐': ':-x',
    '😯': ':O',
    '😪': 'zZZ',
    '😫': 'x(',
    '🥱': 'zZZ',
    '😴': 'zZZ',
    '😌': ':)',
    '😛': ':P',
    '😎': 'B)',
    '🥳': '[Fiesta]',
    '😒': ':/',
    '😞': ':(',
    '😔': ':(',
    '😟': ':(',
    '😕': ':/',
    '🙁': ':(',
    '☹️': ':(',
    '😖': 'x(',
    '🥺': ':(',
    '😢': ':(',
    '😭': ':\'(',
    '😤': '>:(',
    '😠': '>:(',
    '😡': '>:(',
    '🤬': '>:(',
    '🤯': '[BUM]',
    '😳': r':$',
    '🥵': '[Calor]',
    '🥶': '[Frio]',
    '😱': ':O',
    '😨': ':O',
    '😰': ':(',

    // Objetos y lugares familiares
    '🏠': '[Casa]',
    '🏡': '[Casa]',
    '🏫': '[Colegio]',
    '🏢': '[Trabajo]',
    '🏥': '[Hospital]',
    '🍕': '[Pizza]',
    '🍔': '[Hamburguesa]',
    '🍟': '[Patatas]',
    '🥪': '[Bocadillo]',
    '🍎': '[Manzana]',
    '🍌': '[Platano]',
    '🍦': '[Helado]',
    '☕': '[Cafe]',
    '🚗': '[Coche]',
    '🚌': '[Autobus]',
    '🚲': '[Bici]',
    '🚂': '[Tren]',
    '✈️': '[Avion]',
    '⏰': '[Alarma]',
    '⏱️': '[Tiempo]',
    '📱': '[Movil]',
    '💻': '[Ordenador]',
    '📷': '[Foto]',
    '📚': '[Libros]',
    '🔑': '[Llaves]',
    '💡': '[Idea]',
    '💰': '[Dinero]',
    '🔥': '[Fuego]',
    '✨': '*',
    '🌟': '*',
    '⭐': '*',
    '🎉': '[Fiesta]',
    '🎂': '[Tarta]',
    '🎈': '[Globo]',
    '🎁': '[Regalo]',
    '⚠️': '[AVISO]',
    '🚨': '[ALARMA]',
    '🆘': 'SOS',
    '❌': '(X)',
    '⭕': '(O)',
    '✔️': '(OK)',
    '✓': '(OK)',
    '❗': '!',
    '❓': '?',
  };

  /// Caracteres no ASCII que sí pertenecen al alfabeto básico GSM 03.38.
  /// Se conservan tal cual: el Nokia los muestra y ocupan 1 septeto.
  static const String _gsm7BasicNonAscii = '£¥èéùìòÇØøÅåΔΦΓΛΩΠΨΣΘΞÆæßÉ¤¡ÄÖÑÜ§¿äöñüà';

  /// Caracteres de la tabla de extensión GSM-7: válidos, pero ocupan 2 septetos.
  static const String gsm7ExtensionChars = '^{}\\[~]|€';

  /// Sustituciones para caracteres que NO existen en GSM-7
  static const Map<String, String> _nonGsmReplacements = {
    'á': 'a', 'â': 'a', 'ã': 'a',
    'Á': 'A', 'À': 'A', 'Â': 'A', 'Ã': 'A',
    'ê': 'e', 'ë': 'e',
    'È': 'E', 'Ë': 'E', 'Ê': 'E',
    'í': 'i', 'ï': 'i', 'î': 'i',
    'Í': 'I', 'Ì': 'I', 'Ï': 'I', 'Î': 'I',
    'ó': 'o', 'ô': 'o', 'õ': 'o',
    'Ó': 'O', 'Ò': 'O', 'Ô': 'O', 'Õ': 'O',
    'ú': 'u', 'û': 'u',
    'Ú': 'U', 'Ù': 'U', 'Û': 'U',
    'ç': 'c',
    '«': '"', '»': '"',
    '“': '"', '”': '"',
    '‘': "'", '’': "'", '`': "'",
    '—': '-', '–': '-',
    '…': '...',
  };

  static List<MapEntry<String, String>>? _sortedEmojiCache;

  /// Diccionario de emojis normalizado (sin selector de variación) y ordenado
  /// de más largo a más corto, para que "👍🏻" se sustituya antes que "👍".
  static List<MapEntry<String, String>> get _sortedEmojis {
    return _sortedEmojiCache ??= (emojiFallbacks.entries
            .map((e) => MapEntry(e.key.replaceAll('️', ''), e.value))
            .toList()
          ..sort((a, b) => b.key.length.compareTo(a.key.length)));
  }

  static bool isGsm7Char(int rune) {
    if (rune == 10 || rune == 13) return true;
    if (rune >= 32 && rune <= 126) return rune != 0x60; // el acento grave no existe en GSM-7
    return _gsm7BasicNonAscii.runes.contains(rune) || rune == 0x20AC; // €
  }

  /// Sanitiza el texto de entrada para que quepa en GSM-7 (160 caracteres por SMS):
  /// 1. Reemplaza emojis por representaciones de texto inteligibles.
  /// 2. Conserva los caracteres españoles que sí son GSM-7 (ñ, ¿, ¡, é, ü...).
  /// 3. Sustituye los que no lo son (á, í, ó, ú...) por su forma sin tilde.
  static String sanitizeToGsm7(String input) {
    if (input.isEmpty) return '';

    // Quitar selectores de variación, ZWJ y modificadores de tono de piel
    String output = input
        .replaceAll('️', '')
        .replaceAll('‍', '');

    for (final entry in _sortedEmojis) {
      output = output.replaceAll(entry.key, entry.value);
    }
    output = output.replaceAll(RegExp('[\u{1F3FB}-\u{1F3FF}]', unicode: true), '');

    _nonGsmReplacements.forEach((special, replacement) {
      output = output.replaceAll(special, replacement);
    });

    final buffer = StringBuffer();
    for (final rune in output.runes) {
      if (isGsm7Char(rune)) {
        buffer.writeCharCode(rune);
      } else {
        // Carácter no representable en GSM-7: sustituir por espacio
        buffer.write(' ');
      }
    }

    return buffer.toString().replaceAll(RegExp(r' +'), ' ').trim();
  }

  /// Longitud en septetos GSM-7 (los caracteres de extensión cuentan doble)
  static int gsm7Length(String sanitized) {
    var length = 0;
    for (final rune in sanitized.runes) {
      length += gsm7ExtensionChars.runes.contains(rune) ? 2 : 1;
    }
    return length;
  }

  /// Formatea un mensaje saliente hacia un terminal básico o Nokia.
  /// Añade el prefijo identificador del grupo y remitente.
  /// Ejemplo de salida: "[Casa] Mama: Ya salio papá a buscarte"
  static String formatOutgoingMessage({
    required String groupName,
    required String senderName,
    required String messageText,
  }) {
    final cleanGroup = sanitizeToGsm7(groupName).trim();
    final cleanSender = sanitizeToGsm7(senderName).trim();
    final cleanBody = sanitizeToGsm7(messageText).trim();

    return '[$cleanGroup] $cleanSender: $cleanBody';
  }

  /// Alias de formatOutgoingMessage para envíos salientes
  static String formatOutbound({
    required String groupName,
    required String senderName,
    required String content,
  }) =>
      formatOutgoingMessage(
        groupName: groupName,
        senderName: senderName,
        messageText: content,
      );

  /// Calcula el número de segmentos SMS necesarios para enviar este texto.
  /// Devuelve el total de partes y caracteres restantes en el segmento actual.
  static SmsSegmentCount calculateSegments(String text) {
    final sanitized = sanitizeToGsm7(text);
    final length = gsm7Length(sanitized);

    if (length == 0) {
      return const SmsSegmentCount(
        segments: 1,
        totalChars: 0,
        remainingInCurrentSegment: singleSmsLimit,
      );
    }

    if (length <= singleSmsLimit) {
      return SmsSegmentCount(
        segments: 1,
        totalChars: length,
        remainingInCurrentSegment: singleSmsLimit - length,
      );
    }

    final segments = (length / multipartSegmentLimit).ceil();
    final remainder = length % multipartSegmentLimit;
    final remainingInCurrent = remainder == 0 ? 0 : multipartSegmentLimit - remainder;

    return SmsSegmentCount(
      segments: segments,
      totalChars: length,
      remainingInCurrentSegment: remainingInCurrent,
    );
  }
}

/// Información de particionado SMS
class SmsSegmentCount {
  final int segments;
  final int totalChars;
  final int remainingInCurrentSegment;

  const SmsSegmentCount({
    required this.segments,
    required this.totalChars,
    required this.remainingInCurrentSegment,
  });

  @override
  String toString() =>
      'SmsSegmentCount($segments partes, $totalChars chars, faltan $remainingInCurrentSegment)';
}
