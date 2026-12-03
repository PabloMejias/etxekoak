import 'package:flutter_test/flutter_test.dart';
import 'package:family_mesh/core/protocol/media_sms.dart';
import 'package:family_mesh/core/protocol/usms_codec.dart';

void main() {
  group('MediaSms: fotos y audios a SMS sin servicios externos', () {
    test('Foto con pie de foto en el formato del plan', () {
      final sms = MediaSms.photo(
        groupName: 'Casa',
        senderName: 'Papa',
        caption: 'Imagen de una pizza en la mesa del salon',
      );
      expect(sms, equals('[Casa] Papa (Foto): Imagen de una pizza en la mesa del salon'));
    });

    test('Foto sin pie de foto usa un texto generico', () {
      final sms = MediaSms.photo(groupName: 'Casa', senderName: 'Mama');
      expect(sms, equals('[Casa] Mama (Foto): Foto familiar compartida por Mama'));
    });

    test('Pasa tildes y emojis a GSM-7', () {
      final sms = MediaSms.photo(
        groupName: 'Familia Gómez',
        senderName: 'Mamá',
        caption: '¡Qué rica paella! 🥘',
      );
      expect(sms, contains('[Familia Gomez] Mama (Foto):'));
      expect(sms, isNot(contains('á')));
      expect(sms, isNot(contains('ó')));
      expect(sms, isNot(contains('🥘')));
    });

    test('Nota de voz con texto', () {
      final sms = MediaSms.audio(
        groupName: 'Casa',
        senderName: 'Papa',
        text: 'Llego a casa en 10 minutos',
      );
      expect(sms, equals('[Casa] Papa (Audio): Llego a casa en 10 minutos'));
    });

    test('Recorta el texto largo a un solo SMS', () {
      final formatted = MediaSms.format(
        groupName: 'Casa',
        senderName: 'Papa',
        tag: 'Foto',
        content: 'A' * 200,
      );
      expect(UsmsCodec.gsm7Length(formatted), lessThanOrEqualTo(UsmsCodec.singleSmsLimit));
      expect(formatted, endsWith('...'));
    });
  });
}
