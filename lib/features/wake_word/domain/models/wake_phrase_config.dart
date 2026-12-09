/// Configuration for a supported or custom wake phrase in Sherpa-ONNX.
class WakePhraseConfig {
  final String id;
  final String phrase;
  final String tokenizedKeyword;
  final double score;
  final double threshold;
  final bool isCustom;

  /// Centrally managed detection threshold for all wake phrases.
  static const double commonKeywordsThreshold = 0.25;
  static const double COMMON_KEYWORDS_THRESHOLD = 0.25;

  const WakePhraseConfig({
    required this.id,
    required this.phrase,
    required this.tokenizedKeyword,
    required this.score,
    this.threshold = commonKeywordsThreshold,
    this.isCustom = false,
  });

  /// The keyword identifier used in Sherpa-ONNX keyword detection results.
  String get keywordId => phrase.toUpperCase().replaceAll(RegExp(r'\s+'), '_');

  /// Formats this configuration as Sherpa-ONNX keyword line(s).
  /// Format: `<tokens> :score #threshold @KEYWORD_ID`
  /// If tokenizedKeyword contains multiple lines (e.g. phonetic aliases),
  /// each line is formatted with the common threshold and keyword identifier.
  String toKeywordLine() {
    final lines = tokenizedKeyword.split('\n');
    return lines
        .map((tok) =>
            '$tok :${score.toStringAsFixed(1)} #${threshold.toStringAsFixed(4)} @$keywordId')
        .join('\n');
  }

  // Predefined Wake Phrase Choices
  static const WakePhraseConfig three = WakePhraseConfig(
    id: 'three',
    phrase: 'Three',
    tokenizedKeyword: ' ▁THREE',
    score: 1.0,
    threshold: commonKeywordsThreshold,
    isCustom: false,
  );

  static const WakePhraseConfig heySiri = WakePhraseConfig(
    id: 'hey_siri',
    phrase: 'Hey Siri',
    tokenizedKeyword: '▁HE Y ▁S I RI\n▁HE Y ▁S Y RI',
    score: 1.5,
    threshold: commonKeywordsThreshold,
    isCustom: false,
  );

  static const WakePhraseConfig jarvis = WakePhraseConfig(
    id: 'jarvis',
    phrase: 'Jarvis',
    tokenizedKeyword: '▁JA R VI S',
    score: 1.5,
    threshold: commonKeywordsThreshold,
    isCustom: false,
  );

  static const WakePhraseConfig alexa = WakePhraseConfig(
    id: 'alexa',
    phrase: 'Alexa',
    tokenizedKeyword: '▁A LE X A',
    score: 1.5,
    threshold: commonKeywordsThreshold,
    isCustom: false,
  );

  static const WakePhraseConfig computer = WakePhraseConfig(
    id: 'computer',
    phrase: 'Computer',
    tokenizedKeyword: '▁COMP U TER',
    score: 1.5,
    threshold: commonKeywordsThreshold,
    isCustom: false,
  );

  /// The list of standard predefined wake phrases available for selection.
  static const List<WakePhraseConfig> predefinedChoices = [
    three,
    heySiri,
    jarvis,
    alexa,
    computer,
  ];

  /// Creates a validated custom wake phrase configuration.
  /// If [tokenizedKeyword] is provided (e.g. from 5-sample acoustic calibration),
  /// it is used directly; otherwise falls back to dynamic BPE tokenization.
  /// Always uses the centrally managed [commonKeywordsThreshold].
  factory WakePhraseConfig.custom({
    required String phrase,
    String? tokenizedKeyword,
    double score = 1.5,
  }) {
    final validationError = BpeTokenizer.validatePhrase(phrase);
    if (validationError != null) {
      throw ArgumentError(validationError);
    }

    final trimmed = phrase.trim();
    final tokens = tokenizedKeyword ?? BpeTokenizer.tokenize(trimmed);
    final id = 'custom_${trimmed.toLowerCase().replaceAll(RegExp(r'\s+'), '_')}';

    return WakePhraseConfig(
      id: id,
      phrase: trimmed,
      tokenizedKeyword: tokens,
      score: score,
      threshold: commonKeywordsThreshold,
      isCustom: true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'phrase': phrase,
        'tokenizedKeyword': tokenizedKeyword,
        'score': score,
        'threshold': threshold,
        'isCustom': isCustom,
      };

  factory WakePhraseConfig.fromJson(Map<String, dynamic> json) {
    final String id = json['id'] as String? ?? 'three';
    for (final choice in predefinedChoices) {
      if (choice.id == id) {
        return choice;
      }
    }
    return WakePhraseConfig(
      id: id,
      phrase: json['phrase'] as String? ?? 'Three',
      tokenizedKeyword: json['tokenizedKeyword'] as String? ?? ' ▁THREE',
      score: (json['score'] as num?)?.toDouble() ?? 1.0,
      threshold: commonKeywordsThreshold,
      isCustom: json['isCustom'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WakePhraseConfig &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          phrase == other.phrase &&
          tokenizedKeyword == other.tokenizedKeyword &&
          score == other.score &&
          threshold == other.threshold &&
          isCustom == other.isCustom;

  @override
  int get hashCode =>
      id.hashCode ^
      phrase.hashCode ^
      tokenizedKeyword.hashCode ^
      score.hashCode ^
      threshold.hashCode ^
      isCustom.hashCode;

  @override
  String toString() =>
      'WakePhraseConfig(id: $id, phrase: "$phrase", tokenized: "$tokenizedKeyword", score: $score, threshold: $threshold, isCustom: $isCustom)';
}

/// Dynamic pronunciation-aware tokenizer that maps English phrases into
/// the BPE vocabulary of the Zipformer KWS model.
class BpeTokenizer {
  static final Set<String> _vocabSet = Set<String>.unmodifiable(_kwsVocab);
  static const String _wordPrefix = '\u2581';

  /// Checks whether a specific token exists in the model's vocabulary.
  static bool isTokenInVocab(String token) => _vocabSet.contains(token);

  /// Atomic consonant digraphs in English phonetics that must not be split.
  static const List<String> _consonantDigraphs = [
    'SH', 'CH', 'TH', 'PH', 'CK', 'NG', 'QU'
  ];

  /// Validates whether a phrase can be used as a custom wake word.
  /// Returns null if valid, or a descriptive error message if invalid.
  static String? validatePhrase(String? phrase) {
    if (phrase == null || phrase.trim().isEmpty) {
      return 'Wake phrase cannot be empty.';
    }
    final trimmed = phrase.trim();
    if (trimmed.length < 3) {
      return 'Wake phrase must be at least 3 characters.';
    }
    if (trimmed.length > 30) {
      return 'Wake phrase must not exceed 30 characters.';
    }
    if (!RegExp(r'^[a-zA-Z\s]+$').hasMatch(trimmed)) {
      return 'Wake phrase may only contain English letters and spaces.';
    }
    final words = trimmed.split(RegExp(r'\s+'));
    if (words.length > 4) {
      return 'Wake phrase must not contain more than 4 words.';
    }
    try {
      final candidates = generateCandidates(trimmed);
      if (candidates.isEmpty) {
        return 'Wake phrase could not be mapped to phonetic tokens.';
      }
      for (final line in candidates) {
        final tokens = line.split(RegExp(r'\s+'));
        for (final t in tokens) {
          if (!_vocabSet.contains(t)) {
            return 'Wake phrase contains phonemes unsupported by model: "$t"';
          }
        }
      }
    } catch (e) {
      return 'Unsupported wake phrase: $e';
    }
    return null;
  }

  /// Generates plausible pronunciation candidate paths in the model vocabulary.
  /// Generates up to 3 alternative candidate token lines.
  static List<String> generateCandidates(String phrase) {
    final clean = phrase.toUpperCase().trim();
    final variants = _generatePhoneticVariants(clean);
    final List<String> candidateLines = [];

    // 1. Prefix-oriented tokenization of base spelling
    final basePrefix = _tokenizePhrase(variants[0], _tokenizePrefix);
    if (basePrefix != null && !candidateLines.contains(basePrefix)) {
      candidateLines.add(basePrefix);
    }

    // 2. Prefix-oriented tokenization of phonetic variant v2 (if any)
    if (variants.length > 1) {
      final v2Tokens = _tokenizePhrase(variants[1], _tokenizePrefix);
      if (v2Tokens != null && !candidateLines.contains(v2Tokens)) {
        candidateLines.add(v2Tokens);
      }
    }

    // 3. Suffix-oriented tokenization of base spelling (discovers suffix subwords like -ON, -OR, -AL)
    final baseSuffix = _tokenizePhrase(variants[0], _tokenizeSuffix);
    if (baseSuffix != null && !candidateLines.contains(baseSuffix)) {
      candidateLines.add(baseSuffix);
    }

    // 4. Variant 3 if space remains and max 3 not reached
    if (candidateLines.length < 3 && variants.length > 2) {
      final v3Tokens = _tokenizePhrase(variants[2], _tokenizePrefix);
      if (v3Tokens != null && !candidateLines.contains(v3Tokens)) {
        candidateLines.add(v3Tokens);
      }
    }

    if (candidateLines.isEmpty) {
      throw ArgumentError(
          'Phrase "$phrase" cannot be tokenized with model vocabulary.');
    }

    return candidateLines.take(3).toList();
  }

  /// Generates phonetic pronunciation variants dynamically based on English phonology.
  static List<String> _generatePhoneticVariants(String phrase) {
    final clean = phrase.toUpperCase().trim();
    final words = clean.split(RegExp(r'\s+'));
    final List<String> variants = [clean];

    // Variant 2: Open-syllable / medial vocalic nucleus E -> A (face vowel [eI])
    // and velar stop K before open vowels A, O -> C
    final List<String> v2Words = [];
    for (final w in words) {
      var sub = w.replaceAllMapped(
        RegExp(r'E(SH|CH|TH|CK|ST|[BDGKLMNPRSTVZ])$'),
        (m) => 'A${m.group(1)}',
      );
      sub = sub.replaceAll(RegExp(r'K(?=[AO])'), 'C');
      v2Words.add(sub);
    }
    final v2 = v2Words.join(' ');
    if (v2 != clean && !variants.contains(v2)) {
      variants.add(v2);
    }

    // Variant 3: High-front vowel I <-> Y and digraph PH -> F
    final List<String> v3Words = [];
    for (final w in words) {
      var sub = w.replaceAll('PH', 'F');
      if (sub.endsWith('I')) {
        sub = '${sub.substring(0, sub.length - 1)}Y';
      } else if (sub.endsWith('Y')) {
        sub = '${sub.substring(0, sub.length - 1)}I';
      }
      v3Words.add(sub);
    }
    final v3 = v3Words.join(' ');
    if (v3 != clean && !variants.contains(v3)) {
      variants.add(v3);
    }

    return variants;
  }

  /// Tokenizes a phrase using a specific word-level tokenizer.
  static String? _tokenizePhrase(
    String phrase,
    List<String>? Function(String word) wordTokenizer,
  ) {
    final words = phrase.toUpperCase().trim().split(RegExp(r'\s+'));
    final List<String> allTokens = [];
    for (final w in words) {
      if (w.isEmpty) continue;
      final tokens = wordTokenizer(w);
      if (tokens == null) return null;
      for (final t in tokens) {
        if (!_vocabSet.contains(t)) return null;
      }
      allTokens.addAll(tokens);
    }
    return allTokens.join(' ');
  }

  /// Left-to-right greedy prefix tokenization with consonant digraph protection.
  static List<String>? _tokenizePrefix(String word) {
    final wordBpe = '$_wordPrefix$word';
    final List<String> resultTokens = [];
    int i = 0;
    final int n = wordBpe.length;
    while (i < n) {
      String? matched;
      for (int len = n - i; len > 0; len--) {
        final sub = wordBpe.substring(i, i + len);
        final rem = wordBpe.substring(i + len);

        bool tearsDigraph = false;
        for (final dg in _consonantDigraphs) {
          if (sub.isNotEmpty && rem.isNotEmpty) {
            if (sub[sub.length - 1] + rem[0] == dg) {
              tearsDigraph = true;
              break;
            }
          }
        }
        if (tearsDigraph) continue;

        if (_vocabSet.contains(sub)) {
          matched = sub;
          i += len;
          break;
        }
      }

      if (matched != null) {
        resultTokens.add(matched);
      } else {
        final char = wordBpe[i];
        if (_vocabSet.contains(char)) {
          resultTokens.add(char);
          i++;
        } else {
          return null;
        }
      }
    }
    return resultTokens;
  }

  /// Right-to-left suffix tokenization with consonant digraph protection.
  static List<String>? _tokenizeSuffix(String word) {
    final wordBpe = '$_wordPrefix$word';
    final List<String> resultTokens = [];
    int i = wordBpe.length;
    while (i > 0) {
      String? matched;
      for (int len = i; len > 0; len--) {
        final sub = wordBpe.substring(i - len, i);
        final remLeft = wordBpe.substring(0, i - len);

        bool tearsDigraph = false;
        for (final dg in _consonantDigraphs) {
          if (remLeft.isNotEmpty && sub.isNotEmpty) {
            if (remLeft[remLeft.length - 1] + sub[0] == dg) {
              tearsDigraph = true;
              break;
            }
          }
        }
        if (tearsDigraph) continue;

        if (_vocabSet.contains(sub)) {
          matched = sub;
          i -= len;
          break;
        }
      }

      if (matched != null) {
        resultTokens.add(matched);
      } else {
        final char = wordBpe[i - 1];
        if (_vocabSet.contains(char)) {
          resultTokens.add(char);
          i--;
        } else {
          return null;
        }
      }
    }
    return resultTokens.reversed.toList();
  }

  /// Tokenizes an English string into a list of BPE subword tokens matching the model vocabulary.
  static List<String> tokenizeToTokens(String phrase) {
    final candidates = generateCandidates(phrase);
    return candidates.first.split(RegExp(r'\s+'));
  }

  /// Tokenizes an English string into BPE subwords matching the model's vocabulary.
  /// If multiple pronunciation paths are generated, they are joined with newlines.
  static String tokenize(String phrase) {
    final candidates = generateCandidates(phrase);
    return candidates.join('\n');
  }

  static const List<String> _kwsVocab = [
    '<blk>', '<sos/eos>', '<unk>', 'S', 'T', '▁THE', '▁A', '▁TO', '▁AND', 'N',
    'E', 'D', 'ING', "'", '▁OF', '▁I', '▁IN', 'Y', 'ED', 'M',
    '▁', '▁THAT', 'O', 'C', 'R', 'A', 'P', '▁YOU', 'U', 'RE',
    '▁IT', '▁S', 'G', 'L', 'B', '▁IS', 'I', 'AL', 'ER', '▁RE',
    '▁C', '▁WE', '▁SO', '▁BE', 'OR', 'AR', 'IN', '▁FOR', 'F', '▁HE',
    'LE', 'LY', '▁E', '▁WAS', 'K', '▁F', 'W', 'VE', 'RI', 'CH',
    'LL', '▁THIS', '▁T', 'EN', '▁ON', 'IT', 'CE', '▁WITH', '▁B', '▁W',
    '▁ME', '▁DO', '▁DE', '▁HAVE', '▁BUT', 'ENT', '▁P', 'UR', 'ON', '▁AS',
    'IC', 'TER', 'TE', '▁THEY', 'ES', 'RA', '▁NOT', 'TH', '▁ARE', 'RO',
    'IL', 'ATION', 'AN', '▁ST', '▁WHAT', 'SE', 'LI', 'V', '▁CAN', '▁G',
    '▁OR', '▁ALL', 'NE', '▁AT', '▁CON', 'H', '▁LIKE', '▁MO', '▁HIS', '▁AN',
    '▁MA', '▁THERE', '▁SU', '▁MY', 'NG', '-', '▁ABOUT', '▁SE', 'LA', '▁ONE',
    'LO', '▁SHE', 'CK', '▁HAD', 'AD', 'MENT', 'VER', '▁CA', 'IR', '▁IF',
    '▁NO', 'EL', '▁O', '▁FROM', '▁PA', '▁YOUR', '▁KNOW', 'RY', 'ION', 'UN',
    '▁JUST', '▁UP', '▁US', '▁WHO', '▁GO', 'ME', '▁EX', '▁OUT', 'ND', 'CI',
    '▁PO', '▁HER', '▁FA', '▁PRO', '▁WHEN', 'ATE', 'AT', '▁BY', 'PE', 'AS',
    '▁LA', 'GE', '▁CO', '▁PEOPLE', '▁K', '▁SOME', 'IGHT', '▁THINK', 'VI', 'DE',
    '▁LE', '▁WERE', '▁LI', 'OM', '▁WOULD', '▁SEE', 'CO', '▁BO', '▁OUR', '▁HOW',
    'ET', 'Z', 'UL', '▁HO', 'IG', '▁GET', '▁DON', 'IS', 'URE', '▁WHICH',
    '▁MI', 'IES', 'US', 'X', '▁MORE', '▁NOW', '▁TIME', '▁UN', '▁FI', 'TY',
    '▁WILL', 'RU', 'IVE', '▁THEIR', '▁SAY', 'ITY', '▁HA', 'LU', '▁RO', 'HO',
    'OL', 'IST', 'AGE', 'MA', 'KE', '▁RA', 'ID', 'ERS', '▁LO', '▁SP',
    '▁DA', '▁SAID', 'TION', 'THER', '▁EN', '▁BECAUSE', '▁HAS', 'EST', 'TI', 'ACT',
    '▁BA', '▁VERY', '▁THEM', '▁BEEN', '▁WA', 'ABLE', '▁SA', '▁DID', '▁HIM', '▁DIS',
    '▁WANT', '▁OTHER', 'IM', '▁PRE', '▁LOOK', '▁GOING', '▁VI', '▁WORK', '▁DR', 'ENCE',
    '▁DI', 'FF', 'TA', '▁REALLY', '▁RIGHT', 'MO', 'ALLY', '▁INTO', 'OW', '▁WAY',
    '▁FE', '▁COULD', '▁THEN', 'TED', '▁HERE', '▁THESE', '▁OVER', '▁WELL', '▁NA', '▁ANY',
    'HE', '▁COMP', '▁COM', '▁TH', '▁EVEN', '▁TWO', '▁JO', '▁MAKE', '▁BACK', '▁WHERE',
    'SH', '▁QU', 'MAN', '▁YEAR', '▁TRA', '▁CHA', 'QU', 'CA', '▁ALSO', 'CTION',
    'ANCE', 'UM', 'PER', 'DI', '▁HU', '▁MU', 'FUL', '▁NEW', 'ARD', 'J',
    'ICAL', 'ANT', 'END', '▁MAR', '▁NE', 'IF', 'DER', 'ONE', '▁THOSE', 'PP',
    '▁MAN', '▁GOOD', '▁TAKE', 'SIDE', 'PO', 'HA', '▁LITTLE', '▁APP', '▁BI', 'UGH',
    '▁COME', 'ISH', 'TIC', '▁PER', '▁THINGS', '▁MUCH', '▁FIRST', '▁THAN', 'IA', '▁AGAIN',
    '▁STA', '▁PART', '▁GA', '▁MEAN', '▁LET', '▁DOWN', '▁NEED', '▁GU', 'LES', '▁RU',
    'ATED', '▁SHA', 'VO', '▁TALK', '▁DAY', '▁CHI', '▁SOMETHING', '▁AFTER', '▁THOUGH', '▁CALL',
    '▁GRA', '▁EVERY', '▁KIND', 'ROW', 'AIN', '▁BU', '▁THROUGH', '▁SHOULD', '▁ONLY', '▁TA',
    '▁MIN', '▁GOT', 'IAN', '▁GREAT', '▁RI', '▁DOES', '▁THING', 'DAY', 'OUS', '▁START',
    '▁MOST', '▁COL', 'PH', '▁LOT', 'IZE', 'BER', 'IOUS', '▁LIFE', '▁MANY', '▁FEEL',
    'ITION', '▁VA', 'NESS', '▁BEFORE', '▁THREE', '▁WORLD', '▁GIVE', '▁WHY', '▁PI', '▁LONG',
    'PORT', '▁SHOW', '▁ACTUALLY', '▁NEVER', 'IV', 'FORM', '▁THANK', '▁HI', '▁PUT', '▁LOVE',
    '▁QUESTION', '▁HELP', '▁HAPPEN', '▁MR', '▁OWN', 'WARD', '▁MADE', '▁HAND', '▁STATE', 'IBLE',
    '▁TELL', '▁PH', '▁CAME', '▁TEA', '▁STILL', '▁DIFFERENT', '▁PLACE', '▁MIGHT', '▁FIND', '▁DU',
    '▁IMP', '▁OLD', '▁PERSON', '▁COUNT', '▁JA', '▁POINT', '▁HIGH', 'SHIP', '▁LAST', '▁SAME',
    '▁FOUR', '▁AROUND', '▁OH', '▁CHANGE', '▁UNDER', '▁HOME', '▁ANOTHER', '▁FOUND', 'ATIVE', '▁TURN',
    '▁YES', 'LAND', '▁ALWAYS', '▁YEAH', '▁SCHOOL', '▁JE', '▁NEXT', '▁WORD', '▁JU', 'LINE',
    '▁SIX', '▁LEARN', '▁BOOK', '▁PLAY', '▁AWAY', '▁HOUSE', '▁PLAN', '▁WHILE', '▁COMMUNI', '▁FRIEND',
    '▁AMERICA', '▁INTEREST', '▁KEEP', '▁BETTER', '▁IDEA', '▁HARD', '▁TWENTY', '▁THOUSAND', '▁HUNDRED', '▁WEEK',
    '▁NUMBER', '▁COURSE', '▁OKAY', 'PRESS', '▁SYSTEM', '▁NINE', '▁UNDERSTAND', '▁WITHOUT', '▁BELIEVE', '▁POWER',
    '▁MAYBE', '▁BUILD', '▁MONEY', '▁BETWEEN', '▁GONNA', '▁IMPORTANT', '▁ANYTHING', '▁LEFT', '▁HAVING', '▁WHITE',
    '▁PROBLEM', '▁SECOND', '▁SPEAK', '▁TOGETHER', '▁BLACK', '▁PUBLIC', '▁HEALTH', '▁NOTHING', '▁EVERYTHING', 'Q',
  ];
}
