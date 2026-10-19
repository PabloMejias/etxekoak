import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Proveedor de Inteligencia Artificial disponible
enum AiProvider {
  localRules,
  gemini,
  openai,
  claude,
  groq;

  String get displayName {
    switch (this) {
      case AiProvider.localRules:
        return 'Motor de Reglas Local (Sin Internet / Recomendado)';
      case AiProvider.gemini:
        return 'Google Gemini (Gratuito / Recomendado)';
      case AiProvider.openai:
        return 'OpenAI (GPT mini)';
      case AiProvider.claude:
        return 'Anthropic Claude';
      case AiProvider.groq:
        return 'Groq (Ultra-Rápido, modelos abiertos)';
    }
  }

  /// Modelos por defecto (los anteriores, gemini-1.5-flash, claude-3-haiku y
  /// llama-3.1-8b-instant, están retirados). Se pueden cambiar en Ajustes.
  String get defaultModel {
    switch (this) {
      case AiProvider.localRules:
        return 'heuristic-v1';
      case AiProvider.gemini:
        return 'gemini-3.5-flash';
      case AiProvider.openai:
        return 'gpt-5.4-mini';
      case AiProvider.claude:
        return 'claude-opus-5-5';
      case AiProvider.groq:
        return 'openai/gpt-oss-20b';
    }
  }
}

/// Configuración del Asistente y LLM Orquestador
class AiConfig {
  static const String _prefProviderKey = 'ai_provider';
  static const String _prefApiKeyKey = 'ai_api_key';
  static const String _prefModelKey = 'ai_model';
  static const String _prefCustomBaseUrl = 'ai_custom_base_url';

  static const String _prefCloudMediaConsent = 'ai_cloud_media_consent';
  static const FlutterSecureStorage _secure = FlutterSecureStorage();

  AiProvider provider;
  String? apiKey;
  String model;
  String? customBaseUrl;

  /// Consentimiento explícito para enviar fotos y audios familiares a la IA en la nube
  /// (necesario para el traductor multimedia de la Fase 4.3).
  bool allowCloudMedia;

  AiConfig({
    this.provider = AiProvider.localRules,
    this.apiKey,
    String? model,
    this.customBaseUrl,
    this.allowCloudMedia = false,
  }) : model = model ?? provider.defaultModel;

  /// Carga la configuración. La API key se guarda en almacenamiento seguro
  /// (Keychain / Keystore), no en SharedPreferences en texto plano.
  static Future<AiConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    final providerName = prefs.getString(_prefProviderKey);
    String? apiKey;
    try {
      apiKey = await _secure.read(key: _prefApiKeyKey);
    } catch (_) {}
    // Migración: claves guardadas antes en texto plano
    final legacyKey = prefs.getString(_prefApiKeyKey);
    if (legacyKey != null) {
      apiKey ??= legacyKey;
      try {
        await _secure.write(key: _prefApiKeyKey, value: legacyKey);
        await prefs.remove(_prefApiKeyKey);
      } catch (_) {}
    }
    final model = prefs.getString(_prefModelKey);
    final baseUrl = prefs.getString(_prefCustomBaseUrl);

    final provider = AiProvider.values.firstWhere(
      (p) => p.name == providerName,
      orElse: () => AiProvider.localRules,
    );

    return AiConfig(
      provider: provider,
      apiKey: apiKey,
      model: model ?? provider.defaultModel,
      customBaseUrl: baseUrl,
      allowCloudMedia: prefs.getBool(_prefCloudMediaConsent) ?? false,
    );
  }

  /// Guarda la configuración actual en SharedPreferences
  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefProviderKey, provider.name);
    await prefs.setBool(_prefCloudMediaConsent, allowCloudMedia);
    try {
      if (apiKey != null && apiKey!.isNotEmpty) {
        await _secure.write(key: _prefApiKeyKey, value: apiKey!);
      } else {
        await _secure.delete(key: _prefApiKeyKey);
      }
      await prefs.remove(_prefApiKeyKey);
    } catch (_) {
      // Sin almacenamiento seguro disponible (escritorio/tests)
      if (apiKey != null && apiKey!.isNotEmpty) {
        await prefs.setString(_prefApiKeyKey, apiKey!);
      } else {
        await prefs.remove(_prefApiKeyKey);
      }
    }
    await prefs.setString(_prefModelKey, model);
    if (customBaseUrl != null && customBaseUrl!.isNotEmpty) {
      await prefs.setString(_prefCustomBaseUrl, customBaseUrl!);
    } else {
      await prefs.remove(_prefCustomBaseUrl);
    }
  }

  /// Indica si la configuración tiene los requisitos para operar con LLM en la nube
  bool get hasValidCloudCredentials {
    if (provider == AiProvider.localRules) return true;
    return apiKey != null && apiKey!.trim().isNotEmpty;
  }

  String get maskedApiKey {
    if (apiKey == null || apiKey!.isEmpty) return 'No configurada';
    if (apiKey!.length <= 8) return '********';
    return '${apiKey!.substring(0, 4)}...${apiKey!.substring(apiKey!.length - 4)}';
  }

  Map<String, dynamic> toMap() => {
        'provider': provider.name,
        'apiKey': apiKey != null && apiKey!.isNotEmpty ? '***${apiKey!.substring(apiKey!.length > 4 ? apiKey!.length - 4 : 0)}' : null,
        'model': model,
        'customBaseUrl': customBaseUrl,
      };
}
