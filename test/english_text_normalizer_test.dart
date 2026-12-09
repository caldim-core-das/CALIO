import 'package:flutter_test/flutter_test.dart';
import 'package:online_siribot/core/utils/english_text_normalizer.dart';

void main() {
  group('EnglishTextNormalizer Tests', () {
    test('Normalizes Hindi "कल सरन्या" to "Call Saranya"', () {
      final String input = 'कल सरन्या';
      final String output = EnglishTextNormalizer.normalize(input);
      expect(output, equals('Call Saranya'));
    });

    test('Normalizes Hindi "कॉल सरन्या" to "Call Saranya"', () {
      final String input = 'कॉल सरन्या';
      final String output = EnglishTextNormalizer.normalize(input);
      expect(output, equals('Call Saranya'));
    });

    test('Normalizes Hindi "ओपन व्हाट्सएप" to "Open WhatsApp"', () {
      final String input = 'ओपन व्हाट्सएप';
      final String output = EnglishTextNormalizer.normalize(input);
      expect(output, equals('Open WhatsApp'));
    });

    test('Normalizes Hindi "ओपन रेडबस" to "Open redBus"', () {
      final String input = 'ओपन रेडबस';
      final String output = EnglishTextNormalizer.normalize(input);
      expect(output, equals('Open redBus'));
    });

    test('Normalizes Hindi "अलार्म सेट" to "Alarm Set"', () {
      final String input = 'अलार्म सेट';
      final String output = EnglishTextNormalizer.normalize(input);
      expect(output, equals('Alarm Set'));
    });

    test('Preserves standard English commands unchanged', () {
      expect(EnglishTextNormalizer.normalize('Call Saranya.'), equals('Call Saranya.'));
      expect(EnglishTextNormalizer.normalize('Open WhatsApp.'), equals('Open WhatsApp.'));
      expect(EnglishTextNormalizer.normalize('Open Redbus.'), equals('Open Redbus.'));
      expect(EnglishTextNormalizer.normalize('Set alarm for 5 PM today.'), equals('Set alarm for 5 PM today.'));
    });

    test('Handles punctuation gracefully', () {
      expect(EnglishTextNormalizer.normalize('कल सरन्या.'), equals('Call Saranya.'));
    });

    test('Transliterates non-command Hindi words to Latin Roman script', () {
      final String output = EnglishTextNormalizer.normalize('नमस्ते');
      expect(output.toLowerCase(), contains('namas'));
      // Must not contain any Devanagari characters
      expect(RegExp(r'[\u0900-\u097F]').hasMatch(output), isFalse);
    });

    test('Handles single quotes and double quotes around Hindi words', () {
      expect(EnglishTextNormalizer.normalize("'कल सरन्या'"), equals("'Call Saranya'"));
      expect(EnglishTextNormalizer.normalize('"कल सरन्या"'), equals('"Call Saranya"'));
    });

    test('Never outputs any non-ASCII or foreign characters', () {
      final String output = EnglishTextNormalizer.normalize('你好 कल सरन्या مرحبا');
      expect(RegExp(r'[^\x00-\x7F]').hasMatch(output), isFalse);
      expect(output, contains('Call Saranya'));
    });
  });
}
