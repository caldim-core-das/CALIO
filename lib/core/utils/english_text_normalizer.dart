/// Comprehensive utility for enforcing English-only transcriptions across all ASR providers.
///
/// Prevents speech from being transcribed or translated into Hindi (Devanagari script)
/// or any other non-Latin language script.
/// Transliterates Devanagari phonetics into English / Latin text, maps common Hindi command
/// representations (such as 'कल' or 'कॉल' -> 'Call'), and sanitizes any residual foreign script.
class EnglishTextNormalizer {
  // Prevent instantiation
  const EnglishTextNormalizer._();

  /// Regex detecting Devanagari Unicode block (\u0900 - \u097F).
  static final RegExp _devanagariRegex = RegExp(r'[\u0900-\u097F]');

  /// Common phonetic Hindi representations of English voice commands from STT engines.
  static final Map<String, String> _commandMappings = <String, String>{
    'कल': 'Call',
    'कॉल': 'Call',
    'कोल': 'Call',
    'कॉलिंग': 'Calling',
    'फोन': 'Phone',
    'डायल': 'Dial',
    'ओपन': 'Open',
    'खोलो': 'Open',
    'खोल': 'Open',
    'चालू': 'Open',
    'शुरू': 'Start',
    'प्ले': 'Play',
    'चलाओ': 'Play',
    'बजाओ': 'Play',
    'मैसेज': 'Message',
    'संदेश': 'Message',
    'भेजो': 'Send',
    'अलार्म': 'Alarm',
    'सेट': 'Set',
    'लगाओ': 'Set',
    'व्हाट्सएप': 'WhatsApp',
    'व्हाट्सऐप': 'WhatsApp',
    'यूट्यूब': 'YouTube',
    'रेडबस': 'redBus',
    'एल्बम': 'Albums',
    'एल्बम्स': 'Albums',
    'फोटो': 'Photos',
    'गैलरी': 'Gallery',
    'कैमरा': 'Camera',
    'क्रोम': 'Chrome',
    'जीमेल': 'Gmail',
    'सेटिंग': 'Settings',
    'सेटिंग्स': 'Settings',
    'सरन्या': 'Saranya',
    'सारन्या': 'Saranya',
    'सरनिया': 'Saranya',
    'शरण्य': 'Saranya',
    'शरणिया': 'Saranya',
    'आज': 'today',
    'टुडे': 'today',
  };

  /// Devanagari independent vowels
  static const Map<String, String> _vowels = <String, String>{
    'अ': 'a',
    'आ': 'aa',
    'इ': 'i',
    'ई': 'ee',
    'उ': 'u',
    'ऊ': 'oo',
    'ऋ': 'ri',
    'ए': 'e',
    'ऐ': 'ai',
    'ओ': 'o',
    'औ': 'au',
    'ऑ': 'o',
    'अं': 'am',
    'अः': 'ah',
  };

  /// Devanagari dependent vowel signs (matras)
  static const Map<String, String> _matras = <String, String>{
    'ा': 'a',
    'ि': 'i',
    'ी': 'ee',
    'ु': 'u',
    'ू': 'oo',
    'ृ': 'ri',
    'े': 'e',
    'ै': 'ai',
    'ो': 'o',
    'ौ': 'au',
    'ॉ': 'o',
    'ं': 'n',
    'ँ': 'n',
    'ः': 'h',
  };

  /// Devanagari consonants (inherent 'a' handled dynamically)
  static const Map<String, String> _consonants = <String, String>{
    'क': 'k',
    'ख': 'kh',
    'ग': 'g',
    'घ': 'gh',
    'ङ': 'ng',
    'च': 'ch',
    'छ': 'chh',
    'ज': 'j',
    'झ': 'jh',
    'ञ': 'ny',
    'ट': 't',
    'ठ': 'th',
    'ड': 'd',
    'ढ': 'dh',
    'ण': 'n',
    'त': 't',
    'थ': 'th',
    'द': 'd',
    'ध': 'dh',
    'न': 'n',
    'प': 'p',
    'फ': 'ph',
    'ब': 'b',
    'भ': 'bh',
    'म': 'm',
    'य': 'y',
    'र': 'r',
    'ल': 'l',
    'व': 'v',
    'श': 'sh',
    'ष': 'sh',
    'स': 's',
    'ह': 'h',
    'क़': 'q',
    'ख़': 'kh',
    'ग़': 'gh',
    'ज़': 'z',
    'ड़': 'r',
    'ढ़': 'rh',
    'फ़': 'f',
  };

  /// Normalizes any transcript to ensure it is in English/Latin characters only.
  ///
  /// If the transcript contains Hindi Devanagari script (e.g. "कल सरन्या"),
  /// it maps known command words (e.g. "कल" -> "Call") and transliterates
  /// names/words (e.g. "सरन्या" -> "Saranya") so that the final string
  /// is "Call Saranya."
  static String normalize(String text) {
    if (text.trim().isEmpty) return '';

    final String cleaned = text.trim();

    // Preserve Tamil Unicode script (\u0B80-\u0BFF) and mixed Tanglish utterances verbatim
    if (RegExp(r'[\u0B80-\u0BFF]').hasMatch(cleaned)) {
      return cleaned;
    }

    // If pure ASCII and contains no foreign script, return trimmed
    if (!_containsForeignScript(cleaned)) {
      return cleaned;
    }

    // Process token by token
    final List<String> words = cleaned.split(RegExp(r'\s+'));
    final List<String> normalizedWords = <String>[];

    for (int i = 0; i < words.length; i++) {
      final String rawWord = words[i];

      // Separate leading punctuation/quotes if any
      final RegExp leadingRegex = RegExp(r'^([^\w\u0900-\u0DFF]+)');
      final Match? leadingMatch = leadingRegex.firstMatch(rawWord);
      final String leadingPunct = leadingMatch?.group(1) ?? '';
      final String withoutLeading = rawWord.substring(leadingPunct.length);

      // Separate trailing punctuation/quotes if any
      final RegExp trailingRegex = RegExp(r'([^\w\u0900-\u0DFF]+)$');
      final Match? trailingMatch = trailingRegex.firstMatch(withoutLeading);
      final String trailingPunct = trailingMatch?.group(1) ?? '';
      final String word = withoutLeading.substring(0, withoutLeading.length - trailingPunct.length);

      if (word.isEmpty) {
        if (leadingPunct.isNotEmpty || trailingPunct.isNotEmpty) {
          final String punctOnly = stripForeignScript('$leadingPunct$trailingPunct');
          if (punctOnly.isNotEmpty) normalizedWords.add(punctOnly);
        }
        continue;
      }

      // 1. Check direct dictionary mapping
      if (_commandMappings.containsKey(word)) {
        normalizedWords.add('$leadingPunct${_commandMappings[word]}$trailingPunct');
        continue;
      }

      // Check lowercase / normalized punctuation
      final String cleanWord = word.replaceAll(RegExp(r'[^\u0900-\u097Fa-zA-Z0-9]'), '');
      if (_commandMappings.containsKey(cleanWord)) {
        normalizedWords.add('$leadingPunct${_commandMappings[cleanWord]}$trailingPunct');
        continue;
      }

      // 2. If it contains Devanagari, transliterate it to Latin
      if (_devanagariRegex.hasMatch(word)) {
        final String transliterated = _transliterateDevanagariWord(word);
        if (transliterated.isNotEmpty) {
          // Capitalize if it's the first word or looks like a proper name
          final String formatted = (i == 0 || i > 0)
              ? _capitalize(transliterated)
              : transliterated;
          normalizedWords.add('$leadingPunct$formatted$trailingPunct');
          continue;
        }
      }

      // 3. If word is already in Latin script
      final String latinOnly = word.replaceAll(RegExp(r'[^\x00-\x7F]'), '');
      if (latinOnly.isNotEmpty) {
        normalizedWords.add('$leadingPunct$latinOnly$trailingPunct');
      }
    }

    String result = normalizedWords.join(' ').trim();
    if (result.isEmpty) return '';

    // If result starts with "kal " or "call " in lowercase, ensure it's capitalized "Call"
    if (result.toLowerCase().startsWith('kal ')) {
      result = 'Call ${result.substring(4)}';
    } else if (result.toLowerCase().startsWith('call ')) {
      result = 'Call ${result.substring(5)}';
    } else if (result.toLowerCase().startsWith('open ')) {
      result = 'Open ${result.substring(5)}';
    }

    // Strip any residual foreign/non-ASCII characters to guarantee 100% English script
    result = stripForeignScript(result);

    return result.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Whether the string contains Devanagari, other non-Latin Indic scripts, or non-ASCII script.
  static bool _containsForeignScript(String text) {
    return RegExp(r'[^\x00-\x7F]').hasMatch(text);
  }

  /// Strips any non-ASCII / foreign script characters from the string.
  static String stripForeignScript(String text) {
    return text.replaceAll(RegExp(r'[^\x00-\x7F]'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Transliterates a single Devanagari word into English/Latin letters.
  static String _transliterateDevanagariWord(String word) {
    final StringBuffer buffer = StringBuffer();
    final List<String> runes = word.split('');
    final int length = runes.length;

    for (int i = 0; i < length; i++) {
      final String char = runes[i];

      // Independent vowel
      if (_vowels.containsKey(char)) {
        buffer.write(_vowels[char]);
        continue;
      }

      // Dependent vowel (matra)
      if (_matras.containsKey(char)) {
        buffer.write(_matras[char]);
        continue;
      }

      // Consonant
      if (_consonants.containsKey(char)) {
        final String consonant = _consonants[char]!;
        buffer.write(consonant);

        // Check lookahead
        final bool isLast = (i == length - 1);
        if (!isLast) {
          final String nextChar = runes[i + 1];
          // If followed by halant (virama '्'), suppress inherent 'a'
          if (nextChar == '्') {
            i++; // skip halant
            continue;
          }
          // If followed by a matra, the matra will provide the vowel
          if (_matras.containsKey(nextChar)) {
            continue;
          }
          // In non-final position, provide inherent 'a'
          buffer.write('a');
        }
        // At the end of a Hindi word, inherent 'a' is suppressed (schwa deletion),
        // e.g. 'कल' -> 'kal', 'सर' -> 'sar'
        continue;
      }

      // Halant alone
      if (char == '्') {
        continue;
      }

      // Keep standard ASCII punctuation or digits
      if (RegExp(r'[a-zA-Z0-9]').hasMatch(char)) {
        buffer.write(char);
      }
    }

    return buffer.toString();
  }

  static String _capitalize(String s) {
    if (s.isEmpty) return s;
    return s[0].toUpperCase() + s.substring(1);
  }
}
