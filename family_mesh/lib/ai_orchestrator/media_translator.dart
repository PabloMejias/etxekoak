import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../core/protocol/usms_codec.dart';
import 'ai_config.dart';

/// Traductor de contenidos multimedia (Fotos y Notas de Voz) a descripciones
/// concisas optimizadas para SMS (GSM-7) para teléfonos dumbphone (Nokia Nivel 1).
class MediaTranslator {
  final AiConfig config;
  final http.Client _httpClient;

  MediaTranslator({
    AiConfig? config,
    http.Client? httpClient,
  })  : config = config ?? AiConfig(),
        _httpClient = httpClient ?? http.Client();

  /// Traduce una foto a un SMS descriptivo con el formato especificado en PLAN_MAESTRO:
  /// "[Grupo] Remitente (Foto): Imagen de una pizza en la mesa del salon"
  Future<String> translatePhotoToSms({
    required String groupName,
    required String senderName,
    required String imagePath,
    String? caption,
  }) async {
    String description = '';

    // Solo con consentimiento explícito se envían fotos familiares a la nube
    if (_cloudMediaAllowed) {
      try {
        description = await _describeImageWithGemini(imagePath, caption);
      } catch (_) {
        // Fallback local silencioso si no hay conexión
      }
    }

    // Fallback local: si hay pie de foto o descripción heurística
    if (description.isEmpty) {
      if (caption != null && caption.trim().isNotEmpty) {
        description = caption.trim();
      } else {
        description = 'Foto familiar compartida por $senderName';
      }
    }

    return formatSms(
      groupName: groupName,
      senderName: senderName,
      tag: 'Foto',
      content: description,
    );
  }

  /// Traduce una nota de voz a un SMS con transcripción de texto:
  /// "[Grupo] Remitente (Audio): Llego a casa en 10 minutos"
  Future<String> translateAudioToSms({
    required String groupName,
    required String senderName,
    required String audioPath,
    String? fallbackText,
  }) async {
    String transcription = '';

    // Solo con consentimiento explícito se envían audios familiares a la nube
    if (_cloudMediaAllowed) {
      try {
        transcription = await _transcribeAudioWithGemini(audioPath);
      } catch (_) {
        // Fallback local si no hay internet
      }
    }

    if (transcription.isEmpty) {
      if (fallbackText != null && fallbackText.trim().isNotEmpty) {
        transcription = fallbackText.trim();
      } else {
        transcription = 'Mensaje de voz corto de $senderName';
      }
    }

    return formatSms(
      groupName: groupName,
      senderName: senderName,
      tag: 'Audio',
      content: transcription,
    );
  }

  bool get _cloudMediaAllowed =>
      config.allowCloudMedia && config.hasValidCloudCredentials && config.provider == AiProvider.gemini;

  /// Modelo multimodal: el elegido en ajustes si el proveedor es Gemini
  String get _geminiModel =>
      config.provider == AiProvider.gemini ? config.model : AiProvider.gemini.defaultModel;

  Uri get _geminiUrl =>
      Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$_geminiModel:generateContent');

  /// La clave va en cabecera: en la URL acabaría en logs de proxies y del sistema
  Map<String, String> get _geminiHeaders => {
        'Content-Type': 'application/json',
        'x-goog-api-key': config.apiKey ?? '',
      };

  static String _audioMimeType(String path) {
    final ext = path.split('.').last.toLowerCase();
    switch (ext) {
      case 'm4a':
      case 'mp4':
        return 'audio/mp4';
      case 'aac':
        return 'audio/aac';
      case 'ogg':
      case 'opus':
        return 'audio/ogg';
      case 'wav':
        return 'audio/wav';
      case 'amr':
        return 'audio/amr';
      default:
        return 'audio/mp3';
    }
  }

  /// Ensambla el mensaje final con encabezado de grupo y filtro GSM-7
  String formatSms({
    required String groupName,
    required String senderName,
    required String tag,
    required String content,
  }) {
    // Sanitizar acentos y caracteres especiales a GSM-7
    final cleanGroup = UsmsCodec.sanitizeToGsm7(groupName);
    final cleanSender = UsmsCodec.sanitizeToGsm7(senderName);
    final cleanContent = UsmsCodec.sanitizeToGsm7(content);

    // Formato exacto requerido: [Casa] Papa (Foto): Imagen de una pizza en la mesa del salon
    final rawMessage = '[$cleanGroup] $cleanSender ($tag): $cleanContent';

    // Limitar a 1 segmento SMS (160 septetos; los corchetes cuentan doble en GSM-7)
    if (UsmsCodec.gsm7Length(rawMessage) > UsmsCodec.singleSmsLimit) {
      final prefix = '[$cleanGroup] $cleanSender ($tag): ';
      final availableChars = UsmsCodec.singleSmsLimit - UsmsCodec.gsm7Length(prefix);
      if (availableChars > 20) {
        var body = cleanContent;
        while (body.isNotEmpty && UsmsCodec.gsm7Length(body) > availableChars - 3) {
          body = body.substring(0, body.length - 1);
        }
        return '$prefix${body.trimRight()}...';
      }
    }

    return rawMessage;
  }

  // ===========================================================================
  // LLAMADAS MULTIMODALES CON GEMINI VISION / AUDIO
  // ===========================================================================
  Future<String> _describeImageWithGemini(String imagePath, String? caption) async {
    final file = File(imagePath);
    if (!await file.exists()) {
      return '';
    }

    final bytes = await file.readAsBytes();
    final base64Image = base64Encode(bytes);
    final url = _geminiUrl;

    final promptText = caption != null && caption.isNotEmpty
        ? 'Describe en una sola frase breve (max 10 palabras) en espanol que se ve en la foto para un nino con movil basico. Contexto: "$caption".'
        : 'Describe en una sola frase breve (max 10 palabras) en espanol que se ve en la foto para un nino con movil basico Nokia sin pantalla a color.';

    final body = {
      'contents': [
        {
          'parts': [
            {'text': promptText},
            {
              'inline_data': {
                'mime_type': 'image/jpeg',
                'data': base64Image,
              }
            }
          ]
        }
      ],
      'generationConfig': {
        'maxOutputTokens': 50,
        'temperature': 0.2,
      }
    };

    final response = await _httpClient.post(
      url,
      headers: _geminiHeaders,
      body: json.encode(body),
    ).timeout(const Duration(seconds: 10));

    if (response.statusCode == 200) {
      final data = json.decode(response.body);
      final text = data['candidates']?[0]?['content']?['parts']?[0]?['text'] as String?;
      if (text != null && text.trim().isNotEmpty) {
        return text.trim().replaceAll('\n', ' ');
      }
    }
    return '';
  }

  Future<String> _transcribeAudioWithGemini(String audioPath) async {
    final file = File(audioPath);
    if (!await file.exists()) {
      return '';
    }

    final bytes = await file.readAsBytes();
    final base64Audio = base64Encode(bytes);
    final url = _geminiUrl;

    final body = {
      'contents': [
        {
          'parts': [
            {
              'text': 'Transcribe esta nota de voz familiar en espanol en una oracion directa y clara:'
            },
            {
              'inline_data': {
                'mime_type': _audioMimeType(audioPath),
                'data': base64Audio,
              }
            }
          ]
        }
      ],
      'generationConfig': {
        'maxOutputTokens': 60,
        'temperature': 0.1,
      }
    };

    final response = await _httpClient.post(
      url,
      headers: _geminiHeaders,
      body: json.encode(body),
    ).timeout(const Duration(seconds: 10));

    if (response.statusCode == 200) {
      final data = json.decode(response.body);
      final text = data['candidates']?[0]?['content']?['parts']?[0]?['text'] as String?;
      if (text != null && text.trim().isNotEmpty) {
        return text.trim().replaceAll('\n', ' ');
      }
    }
    return '';
  }
}
