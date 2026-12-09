/// Deterministic classifier for deciding whether a user utterance requires
/// live web search versus internal model knowledge.
class SearchIntentDecision {
  final bool requiresSearch;
  final String searchType; // 'general' | 'weather' | 'news'
  final String category;
  final String resolvedQuery;
  final bool isAmbiguous;
  final String? clarificationPrompt;

  const SearchIntentDecision({
    required this.requiresSearch,
    this.searchType = 'general',
    this.category = 'internal_knowledge',
    required this.resolvedQuery,
    this.isAmbiguous = false,
    this.clarificationPrompt,
  });
}

class SearchIntentClassifier {
  static final RegExp _weatherPattern = RegExp(
    r'(\b(?:weather|forecast|temperature|humidity|raining|rainy|how hot|how cold)\b|வானிலை|மழை|வெயில்|\bmazhai\b|\bveyil\b)',
    caseSensitive: false,
  );

  static final RegExp _newsPattern = RegExp(
    r'(\b(?:news|headline|headlines|breaking news|latest update|current events|what happened|recent updates)\b|செய்தி|செய்திகள்|\bseidhi\b|\bnews enna\b)',
    caseSensitive: false,
  );

  static final RegExp _pricesRatesPattern = RegExp(
    r'(\b(?:gold rate|silver rate|petrol price|diesel price|fuel price|stock price|share price|exchange rate|bitcoin|crypto|price of|rate in|rate today|cost of|how much is|market rate)\b|தங்க\s*விலை|தங்கம்\s*விலை|வெள்ளி\s*விலை|விலை\s*என்ன|\bthanga vilai\b|\bvilai enna\b|\brate enna\b)',
    caseSensitive: false,
  );

  static final RegExp _sportsPattern = RegExp(
    r'(\b(?:cricket|ipl|t20|odi|test match|match result|match score|cricket score|who won|won the match|points table|standings|world cup|football|fifa|premier league|nba|f1|formula 1|tennis|badminton|scorecard)\b|கிரிக்கெட்|ஸ்கோர்|மேட்ச்|\bscore enna\b)',
    caseSensitive: false,
  );

  static final RegExp _companyOrgPattern = RegExp(
    r'(\b(?:company|startup|organization|organisation|enterprise|firm|ceo|founder|headquarters|revenue|employees|about\s+\w+\s+(?:company|corp|inc|ltd|pvt)|caldim|zoho|infosys|tcs|wipro)\b|நிறுவனம்|கம்பெனி|\bcompany pathi\b|\bcompany details\b)',
    caseSensitive: false,
  );

  static final RegExp _governmentPattern = RegExp(
    r'(\b(?:government|govt|rbi|sebi|ministry|budget|tax rule|income tax|gst|scheme|yojana|policy|announcement|circular|gazette|election|prime minister|chief minister)\b|அரசு|அறிவிப்பு|\barasu\b)',
    caseSensitive: false,
  );

  static final RegExp _productAvailabilityPattern = RegExp(
    r'(\b(?:available in|availability|in stock|out of stock|release date|launched in|launch date|latest version|new iphone|new samsung|price in india)\b)',
    caseSensitive: false,
  );

  static final RegExp _temporalLiveSignal = RegExp(
    r'(\b(?:today|todays|tonight|yesterday|this week|this month|this year|latest|current|currently|right now|live|recent|recently|2025|2026|2027)\b|இன்று|இன்றைய|இப்போ|தற்போதைய|\binniku\b|\binnaiku\b|\bippo\b)',
    caseSensitive: false,
  );

  static final RegExp _timelessEducationalStarter = RegExp(
    r'^(?:what is|what are|explain|define|how does|how do|describe|difference between|compare)\b',
    caseSensitive: false,
  );

  static final List<String> _timelessConcepts = <String>[
    'jwt',
    'json web token',
    'react',
    'node.js',
    'nodejs',
    'event loop',
    'hash map',
    'hashmap',
    'hash table',
    'binary search',
    'linked list',
    'rest api',
    'graphql',
    'http',
    'https',
    'tcp',
    'dns',
    'sql',
    'nosql',
    'docker',
    'kubernetes',
    'recursion',
    'closure',
    'polymorphism',
    'inheritance',
    'encapsulation',
    'rag',
    'retrieval-augmented generation',
    'machine learning',
    'neural network',
    'big o',
    'oauth',
    'cors',
    'solid principles',
  ];

  static final RegExp _followUpPronounPattern = RegExp(
    r'(\b(?:that company|this company|them|their|they|it|its|what about today|tell me more|more details|where is it located|who is the ceo|what do they do|what does it do)\b|அதை\s*பத்தி|அவங்க|\badhu\b|\bavanga\b)',
    caseSensitive: false,
  );

  static final RegExp _ambiguousBareLiveQuery = RegExp(
    r'^(?:what is the (?:price|rate|score|weather|news)\??|tell me the (?:price|rate|score|news)\??|latest (?:price|rate|score)\??)$',
    caseSensitive: false,
  );

  /// Classifies whether [utterance] requires live web search and resolves
  /// follow-up references using [previousUserTurn] / [previousSearchQuery].
  static SearchIntentDecision classify(
    String utterance, {
    String? previousUserTurn,
    String? previousSearchQuery,
  }) {
    final String trimmed = utterance.trim();
    if (trimmed.isEmpty) {
      return const SearchIntentDecision(
        requiresSearch: false,
        category: 'empty',
        resolvedQuery: '',
      );
    }

    final String lower = trimmed.toLowerCase();

    // 1. Timeless educational concepts never force search unless a live signal is present.
    final bool hasLiveSignal = _temporalLiveSignal.hasMatch(trimmed) ||
        _pricesRatesPattern.hasMatch(trimmed) ||
        _newsPattern.hasMatch(trimmed) ||
        _weatherPattern.hasMatch(trimmed) ||
        _sportsPattern.hasMatch(trimmed) ||
        _governmentPattern.hasMatch(trimmed);

    if (!hasLiveSignal && _timelessEducationalStarter.hasMatch(lower)) {
      final bool isKnownTimelessConcept = _timelessConcepts.any(
        (String concept) => RegExp(
          '\\b${RegExp.escape(concept)}\\b',
          caseSensitive: false,
        ).hasMatch(lower),
      );
      if (isKnownTimelessConcept) {
        return SearchIntentDecision(
          requiresSearch: false,
          category: 'internal_knowledge',
          resolvedQuery: trimmed,
        );
      }
    }

    // 2. Follow-up resolution preserving original entity.
    String resolvedQuery = trimmed;
    final String? priorEntity = _extractPriorSubject(
      previousSearchQuery: previousSearchQuery,
      previousUserTurn: previousUserTurn,
    );
    if (_followUpPronounPattern.hasMatch(trimmed) && priorEntity != null) {
      resolvedQuery = '$priorEntity $trimmed';
    }

    // 3. Ambiguous bare live queries without any prior context ask for clarification.
    if (_ambiguousBareLiveQuery.hasMatch(trimmed) && priorEntity == null) {
      return SearchIntentDecision(
        requiresSearch: false,
        category: 'ambiguous_live_query',
        resolvedQuery: trimmed,
        isAmbiguous: true,
        clarificationPrompt:
            'Could you specify which item, match, or location you would like me to check?',
      );
    }

    // 4. Explicit live-information categories
    if (_weatherPattern.hasMatch(resolvedQuery)) {
      return SearchIntentDecision(
        requiresSearch: true,
        searchType: 'weather',
        category: 'weather',
        resolvedQuery: resolvedQuery,
      );
    }
    if (_newsPattern.hasMatch(resolvedQuery)) {
      return SearchIntentDecision(
        requiresSearch: true,
        searchType: 'news',
        category: 'news',
        resolvedQuery: resolvedQuery,
      );
    }
    if (_pricesRatesPattern.hasMatch(resolvedQuery)) {
      return SearchIntentDecision(
        requiresSearch: true,
        searchType: 'general',
        category: 'prices_rates',
        resolvedQuery: resolvedQuery,
      );
    }
    if (_sportsPattern.hasMatch(resolvedQuery)) {
      return SearchIntentDecision(
        requiresSearch: true,
        searchType: 'general',
        category: 'sports',
        resolvedQuery: resolvedQuery,
      );
    }
    if (_companyOrgPattern.hasMatch(resolvedQuery)) {
      return SearchIntentDecision(
        requiresSearch: true,
        searchType: 'general',
        category: 'company_org',
        resolvedQuery: resolvedQuery,
      );
    }
    if (_governmentPattern.hasMatch(resolvedQuery)) {
      return SearchIntentDecision(
        requiresSearch: true,
        searchType: 'general',
        category: 'government_updates',
        resolvedQuery: resolvedQuery,
      );
    }
    if (_productAvailabilityPattern.hasMatch(resolvedQuery)) {
      return SearchIntentDecision(
        requiresSearch: true,
        searchType: 'general',
        category: 'product_availability',
        resolvedQuery: resolvedQuery,
      );
    }
    if (hasLiveSignal) {
      return SearchIntentDecision(
        requiresSearch: true,
        searchType: 'general',
        category: 'current_general',
        resolvedQuery: resolvedQuery,
      );
    }

    return SearchIntentDecision(
      requiresSearch: false,
      category: 'internal_knowledge',
      resolvedQuery: resolvedQuery,
    );
  }

  static String? _extractPriorSubject({
    String? previousSearchQuery,
    String? previousUserTurn,
  }) {
    final String candidate = (previousSearchQuery?.trim().isNotEmpty == true)
        ? previousSearchQuery!.trim()
        : (previousUserTurn?.trim() ?? '');
    if (candidate.isEmpty) return null;

    // Extract key entity/topic tokens without filler words.
    const Set<String> stop = <String>{
      'what', 'where', 'when', 'who', 'how', 'why', 'is', 'are', 'the', 'in',
      'of', 'for', 'on', 'at', 'to', 'a', 'an', 'and', 'or', 'tell', 'me',
      'about', 'today', 'latest', 'current', 'enna', 'sollu', 'pathi',
    };
    final List<String> tokens = RegExp(r'[A-Za-z0-9\u0B80-\u0BFF]+')
        .allMatches(candidate)
        .map((Match m) => m.group(0)!)
        .where((String t) => t.length >= 2 && !stop.contains(t.toLowerCase()))
        .toList();
    if (tokens.isEmpty) return null;
    return tokens.take(4).join(' ');
  }
}
