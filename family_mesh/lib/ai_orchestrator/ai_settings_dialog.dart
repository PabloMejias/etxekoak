import 'package:flutter/material.dart';
import 'ai_config.dart';

/// Diálogo interactivo para configurar el Proveedor de IA y la clave API
class AiSettingsDialog extends StatefulWidget {
  final AiConfig initialConfig;
  final ValueChanged<AiConfig> onSaved;

  const AiSettingsDialog({
    super.key,
    required this.initialConfig,
    required this.onSaved,
  });

  @override
  State<AiSettingsDialog> createState() => _AiSettingsDialogState();
}

class _AiSettingsDialogState extends State<AiSettingsDialog> {
  late AiProvider _selectedProvider;
  late TextEditingController _apiKeyController;
  late TextEditingController _modelController;
  bool _obscureKey = true;
  late bool _allowCloudMedia;

  @override
  void initState() {
    super.initState();
    _selectedProvider = widget.initialConfig.provider;
    _apiKeyController = TextEditingController(text: widget.initialConfig.apiKey ?? '');
    _modelController = TextEditingController(text: widget.initialConfig.model);
    _allowCloudMedia = widget.initialConfig.allowCloudMedia;
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    _modelController.dispose();
    super.dispose();
  }

  void _onProviderChanged(AiProvider? provider) {
    if (provider == null) return;
    setState(() {
      _selectedProvider = provider;
      _modelController.text = provider.defaultModel;
    });
  }

  Future<void> _save() async {
    final newConfig = AiConfig(
      provider: _selectedProvider,
      apiKey: _apiKeyController.text.trim().isNotEmpty ? _apiKeyController.text.trim() : null,
      model: _modelController.text.trim().isNotEmpty
          ? _modelController.text.trim()
          : _selectedProvider.defaultModel,
      allowCloudMedia: _allowCloudMedia,
    );
    await newConfig.save();
    widget.onSaved(newConfig);
    if (mounted) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Configuración de IA guardada con éxito'),
          backgroundColor: Colors.teal,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.smart_toy_outlined, color: Colors.blueAccent),
          SizedBox(width: 10),
          Text('Ajustes del Asistente IA', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Selecciona el motor de orquestación para la Mesa Redonda y traducción multimedia:',
              style: TextStyle(fontSize: 13, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            const Text('Proveedor:', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            const SizedBox(height: 6),
            DropdownButtonFormField<AiProvider>(
              initialValue: _selectedProvider,
              isExpanded: true,
              decoration: InputDecoration(
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              items: AiProvider.values.map((p) {
                return DropdownMenuItem<AiProvider>(
                  value: p,
                  child: Text(p.displayName, style: const TextStyle(fontSize: 13)),
                );
              }).toList(),
              onChanged: _onProviderChanged,
            ),
            const SizedBox(height: 16),
            if (_selectedProvider != AiProvider.localRules) ...[
              const Text('API Key:', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
              const SizedBox(height: 6),
              TextField(
                controller: _apiKeyController,
                obscureText: _obscureKey,
                decoration: InputDecoration(
                  hintText: 'Introduce tu clave de ${_selectedProvider.displayName}',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  suffixIcon: IconButton(
                    icon: Icon(_obscureKey ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Nota: Tu clave nunca sale de tu teléfono y solo se usa para llamadas directas.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
              const SizedBox(height: 14),
              const Text('Modelo:', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
              const SizedBox(height: 6),
              TextField(
                controller: _modelController,
                decoration: InputDecoration(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              if (_selectedProvider == AiProvider.gemini)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _allowCloudMedia,
                  onChanged: (v) => setState(() => _allowCloudMedia = v),
                  title: const Text('Describir fotos y audios con la IA', style: TextStyle(fontSize: 14)),
                  subtitle: const Text(
                    'Las fotos y notas de voz de la familia se envían a Google para resumirlas por SMS a los Nokia. Desactivado = solo se envía el pie de foto.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.blue.withAlpha(25),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.blue.withAlpha(50)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.shield_outlined, color: Colors.blue),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'El motor de reglas local analiza los dispositivos mediante SDP Bluetooth y perfiles de hardware sin necesidad de internet ni claves externas.',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _save,
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}
