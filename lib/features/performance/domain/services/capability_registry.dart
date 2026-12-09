import 'dart:async';
import '../../../email/domain/models/email_draft.dart';
import '../../../email/domain/services/date_time_resolver.dart';
import '../../../email/domain/services/universal_email_manager.dart';
import '../../../productivity/domain/models/note_item.dart';
import '../../../productivity/domain/models/reminder_item.dart';
import '../../../productivity/domain/models/task_item.dart';
import '../../../productivity/domain/services/persistent_memory_service.dart';
import '../../../productivity/domain/services/productivity_service.dart';
import '../../data/services/platform_action_service.dart';
import '../../data/services/screen_accessibility_service.dart';
import '../models/execution_tier.dart';
import '../models/tool_definition.dart';

export '../models/execution_tier.dart';

/// Central registry managing all registered capabilities across SiriBot's intelligence domains:
/// 1. Intelligent Conversation
/// 2. Phone and Device Control
/// 3. Internet Intelligence
/// 4. Personal Productivity
class CapabilityRegistry {
  final PlatformActionService _platformService;
  final ScreenAccessibilityService _screenService;
  final ProductivityService _productivityService;
  PersistentMemoryService _persistentMemoryService;
  final UniversalEmailManager emailManager;
  final Future<Map<String, dynamic>> Function(String query, String? searchType)? _webSearchHandler;

  final Map<String, ToolDefinition> _tools = <String, ToolDefinition>{};
  final Map<String, AppIntegration> _appIntegrations = <String, AppIntegration>{};

  CapabilityRegistry({
    PlatformActionService? platformService,
    ScreenAccessibilityService? screenService,
    ProductivityService? productivityService,
    PersistentMemoryService? persistentMemoryService,
    UniversalEmailManager? emailManager,
    Future<Map<String, dynamic>> Function(String query, String? searchType)? webSearchHandler,
  })  : _platformService = platformService ?? MethodChannelPlatformActionService(),
        _screenService = screenService ?? MethodChannelScreenAccessibilityService(),
        _productivityService = productivityService ??
            ProductivityService(
              platformService: platformService ?? MethodChannelPlatformActionService(),
            ),
        _persistentMemoryService = persistentMemoryService ?? PersistentMemoryService(),
        emailManager = emailManager ?? UniversalEmailManager(platformService: platformService ?? MethodChannelPlatformActionService()),
        _webSearchHandler = webSearchHandler {
    _registerAllAppIntegrations();
    _registerAllDefaultCapabilities();
  }

  PersistentMemoryService get persistentMemoryService => _persistentMemoryService;

  set persistentMemoryService(PersistentMemoryService service) {
    _persistentMemoryService = service;
  }

  void _registerAllAppIntegrations() {
    _appIntegrations['gmail'] = const AppIntegration(
      appName: 'Gmail',
      packageName: 'com.google.android.gm',
      defaultTier: ExecutionTier.tier2NativeIntent,
      supportedActions: <String>['compose', 'read_draft'],
      intentAction: 'android.intent.action.SENDTO',
      uriScheme: 'mailto',
    );
    _appIntegrations['whatsapp'] = const AppIntegration(
      appName: 'WhatsApp',
      packageName: 'com.whatsapp',
      defaultTier: ExecutionTier.tier2NativeIntent,
      supportedActions: <String>['send_message'],
      uriScheme: 'https://api.whatsapp.com/send',
    );
    _appIntegrations['youtube'] = const AppIntegration(
      appName: 'YouTube',
      packageName: 'com.google.android.youtube',
      defaultTier: ExecutionTier.tier2NativeIntent,
      supportedActions: <String>['play_media'],
      deepLinkTemplate: 'https://www.youtube.com/results?search_query={query}',
    );
    _appIntegrations['spotify'] = const AppIntegration(
      appName: 'Spotify',
      packageName: 'com.spotify.music',
      defaultTier: ExecutionTier.tier3PlatformService,
      supportedActions: <String>['play_media', 'media_control'],
      requiresNotificationAccess: true,
    );
    _appIntegrations['maps'] = const AppIntegration(
      appName: 'Google Maps',
      packageName: 'com.google.android.apps.maps',
      defaultTier: ExecutionTier.tier2NativeIntent,
      supportedActions: <String>['navigate'],
      uriScheme: 'geo',
    );
    _appIntegrations['redbus'] = const AppIntegration(
      appName: 'RedBus',
      packageName: 'in.redbus.android',
      defaultTier: ExecutionTier.tier4AssistedCoPilot,
      supportedActions: <String>['search_travel_options'],
    );
  }

  /// Resolves the recommended execution tier for a given tool and arguments.
  ExecutionTier resolveExecutionTier(String toolName, Map<String, dynamic> arguments) {
    switch (toolName.trim().toLowerCase()) {
      case 'manage_calendar':
        // Headless cloud API when authenticated, else native intent fallback
        return ExecutionTier.tier1CloudApi;
      case 'manage_email':
      case 'place_phone_call':
      case 'manage_alarm':
      case 'manage_timer':
      case 'send_message':
        return ExecutionTier.tier2NativeIntent;
      case 'control_active_media':
        return ExecutionTier.tier3PlatformService;
      case 'search_travel_options':
        return ExecutionTier.tier4AssistedCoPilot;
      default:
        return ExecutionTier.tier2NativeIntent;
    }
  }

  /// Retrieves an app integration by name.
  AppIntegration? getIntegration(String name) {
    return _appIntegrations[name.trim().toLowerCase()];
  }

  /// Register a tool into the registry.
  void registerTool(ToolDefinition tool) {
    _tools[tool.name] = tool;
  }

  /// Retrieve a tool definition by name.
  ToolDefinition? getTool(String name) {
    final String clean = name.trim();
    final ToolDefinition? exact = _tools[clean];
    if (exact != null) return exact;
    if (clean == 'search_web' || clean == 'get_live_weather') {
      return _tools['web_search'];
    }
    return null;
  }

  /// Get all registered tool names.
  List<String> get registeredToolNames => _tools.keys.toList();

  /// Export all registered capabilities as OpenAI function calling specifications.
  List<Map<String, dynamic>> getOpenAiToolSpecs() {
    return _tools.values.map((ToolDefinition t) => t.toOpenAiToolSpec()).toList();
  }

  /// Execute a registered tool safely with parameter extraction and exception trapping.
  Future<Map<String, dynamic>> executeTool(
    String toolName,
    Map<String, dynamic> arguments,
  ) async {
    final String trimmedName = toolName.trim();
    if (trimmedName.isEmpty) {
      return const <String, dynamic>{
        'success': false,
        'tool': '',
        'message': 'Cannot execute tool call: tool name is missing or empty.',
      };
    }
    final ToolDefinition? tool = getTool(trimmedName);
    if (tool == null) {
      return <String, dynamic>{
        'success': false,
        'tool': trimmedName,
        'message': 'Tool \'$trimmedName\' is not registered in the capability registry.',
      };
    }
    Map<String, dynamic> effectiveArgs = Map<String, dynamic>.from(arguments);
    if (trimmedName == 'get_live_weather' &&
        effectiveArgs.containsKey('location') &&
        !effectiveArgs.containsKey('query')) {
      effectiveArgs['query'] = effectiveArgs['location'];
      effectiveArgs['search_type'] = 'weather';
    } else if (trimmedName == 'send_message') {
      if (!effectiveArgs.containsKey('target_name') && effectiveArgs['recipient'] != null) {
        effectiveArgs['target_name'] = effectiveArgs['recipient'];
      }
      if (!effectiveArgs.containsKey('app') && effectiveArgs['platform'] != null) {
        effectiveArgs['app'] = effectiveArgs['platform'];
      }
    } else if (trimmedName == 'control_device_setting' &&
        !effectiveArgs.containsKey('setting_name') &&
        effectiveArgs['setting'] != null) {
      effectiveArgs['setting_name'] = effectiveArgs['setting'];
    } else if (trimmedName == 'manage_timer' &&
        !effectiveArgs.containsKey('seconds') &&
        effectiveArgs['duration_seconds'] != null) {
      effectiveArgs['seconds'] = effectiveArgs['duration_seconds'];
    } else if (trimmedName == 'manage_tasks_notes' &&
        !effectiveArgs.containsKey('entity') &&
        effectiveArgs['item_type'] != null) {
      effectiveArgs['entity'] = effectiveArgs['item_type'];
    } else if (trimmedName == 'search_contacts' &&
        !effectiveArgs.containsKey('name')) {
      final dynamic alias = effectiveArgs['name_query'] ?? effectiveArgs['query'] ?? effectiveArgs['contact_name'];
      if (alias != null) effectiveArgs['name'] = alias;
    } else if (trimmedName == 'play_media' &&
        !effectiveArgs.containsKey('media_query')) {
      final dynamic alias = effectiveArgs['query'] ?? effectiveArgs['song'] ?? effectiveArgs['video'] ?? effectiveArgs['title'];
      if (alias != null) effectiveArgs['media_query'] = alias;
    } else if (trimmedName == 'place_phone_call' &&
        !effectiveArgs.containsKey('target_name')) {
      final dynamic alias = effectiveArgs['name'] ?? effectiveArgs['contact'] ?? effectiveArgs['phone_number'] ?? effectiveArgs['number'];
      if (alias != null) effectiveArgs['target_name'] = alias;
    } else if (trimmedName == 'open_app' &&
        !effectiveArgs.containsKey('app_name')) {
      final dynamic alias = effectiveArgs['app'] ?? effectiveArgs['name'];
      if (alias != null) effectiveArgs['app_name'] = alias;
    } else if (trimmedName == 'web_search' &&
        !effectiveArgs.containsKey('query')) {
      final dynamic alias = effectiveArgs['topic'] ?? effectiveArgs['q'];
      if (alias != null) effectiveArgs['query'] = alias;
    }

    // Validate required parameters (except manage_timer 'show'/'cancel' which don't require seconds)
    final bool skipTimerSecondsCheck = trimmedName == 'manage_timer' &&
        <String>{'show', 'cancel'}.contains((effectiveArgs['action'] ?? '').toString().toLowerCase());
    if (!skipTimerSecondsCheck && !tool.validateArguments(effectiveArgs)) {
      final List<String> missing = tool.getMissingParameters(effectiveArgs);
      return <String, dynamic>{
        'success': false,
        'tool': trimmedName,
        'missing_parameters': missing,
        'message': 'Missing or invalid required parameters for \'$trimmedName\': ${missing.join(', ')}.',
      };
    }

    try {
      final Map<String, dynamic> result = await tool.execute(effectiveArgs);
      return <String, dynamic>{
        'tool': trimmedName,
        ...result,
      };
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'tool': trimmedName,
        'message': 'Execution error in tool \'$trimmedName\': $e',
      };
    }
  }

  /// Parses scheduled reminder timestamp from epoch ms, ISO-8601, or natural language strings.
  static int? parseScheduledTime(dynamic raw, {DateTime? referenceNow}) {
    if (raw == null) return null;
    if (raw is num) {
      final int n = raw.toInt();
      if (n > 100000000000) return n;
      if (n > 1000000000) return n * 1000;
      return null;
    }
    if (raw is! String) return null;
    final String s = raw.trim();
    if (s.isEmpty) return null;

    final int? asInt = int.tryParse(s);
    if (asInt != null) {
      if (asInt > 100000000000) return asInt;
      if (asInt > 1000000000) return asInt * 1000;
    }

    final DateTime now = referenceNow ?? DateTime.now();
    final String lower = s.toLowerCase();

    // 1. Relative seconds: "in 15 seconds", "15 seconds", "in 15 secs", "15s"
    final RegExp secsRegex = RegExp(r'\b(?:in\s+)?(\d+)\s*(?:s|secs?|seconds?)\b');
    final Match? secsMatch = secsRegex.firstMatch(lower);
    if (secsMatch != null) {
      final int secs = int.parse(secsMatch.group(1)!);
      return now.add(Duration(seconds: secs)).millisecondsSinceEpoch;
    }

    // 2. Relative minutes: "in 2 minutes", "2 minutes", "in 2 mins", "2m"
    final RegExp minsRegex = RegExp(r'\b(?:in\s+)?(\d+)\s*(?:m|mins?|minutes?)\b');
    final Match? minsMatch = minsRegex.firstMatch(lower);
    if (minsMatch != null) {
      final int mins = int.parse(minsMatch.group(1)!);
      return now.add(Duration(minutes: mins)).millisecondsSinceEpoch;
    }

    // 3. Relative hours: "in 1 hour", "1 hour", "in 2 hrs", "1h"
    final RegExp hoursRegex = RegExp(r'\b(?:in\s+)?(\d+)\s*(?:h|hrs?|hours?)\b');
    final Match? hoursMatch = hoursRegex.firstMatch(lower);
    if (hoursMatch != null) {
      final int hours = int.parse(hoursMatch.group(1)!);
      return now.add(Duration(hours: hours)).millisecondsSinceEpoch;
    }

    // "in half an hour" / "half an hour"
    if (lower.contains('half an hour') || lower.contains('half hour')) {
      return now.add(const Duration(minutes: 30)).millisecondsSinceEpoch;
    }

    // "in a minute" / "in 1 minute"
    if (lower.contains('in a minute') || lower.contains('in 1 minute')) {
      return now.add(const Duration(minutes: 1)).millisecondsSinceEpoch;
    }

    // "in an hour" / "in 1 hour"
    if (lower.contains('in an hour') || lower.contains('in 1 hour')) {
      return now.add(const Duration(hours: 1)).millisecondsSinceEpoch;
    }

    // 4. ISO-8601 parsing (handles offsets like +05:30, -08:00, Z, or local time)
    final DateTime? dt = DateTime.tryParse(s);
    if (dt != null) {
      return dt.millisecondsSinceEpoch;
    }

    // 4.5 Delegate rich natural-language date + time expressions to shared DateTimeResolver
    final DateTime? resolvedDateTime = DateTimeResolver.resolveDateTime(s, referenceNow: now);
    if (resolvedDateTime != null) {
      return resolvedDateTime.millisecondsSinceEpoch;
    }

    final DateTime tomorrow = now.add(const Duration(days: 1));

    // 5. Day parts: "tomorrow morning", "tomorrow afternoon", "tomorrow evening", "tomorrow night"
    if (lower.contains('tomorrow morning')) {
      return DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 9, 0).millisecondsSinceEpoch;
    }
    if (lower.contains('tomorrow afternoon')) {
      return DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 14, 0).millisecondsSinceEpoch;
    }
    if (lower.contains('tomorrow evening') || lower.contains('tomorrow night')) {
      return DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 18, 0).millisecondsSinceEpoch;
    }

    // "tonight"
    if (lower.contains('tonight')) {
      DateTime target = DateTime(now.year, now.month, now.day, 20, 0);
      if (target.isBefore(now)) {
        target = target.add(const Duration(days: 1));
      }
      return target.millisecondsSinceEpoch;
    }

    // 6. Clock times: "at 6 PM", "6:30 PM", "6 PM", "tomorrow at 10 AM", "10:00 AM"
    final RegExp timeRegex = RegExp(r'(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?');
    final Match? timeMatch = timeRegex.firstMatch(lower);
    if (timeMatch != null && (timeMatch.group(3) != null || lower.contains(':'))) {
      int hour = int.parse(timeMatch.group(1)!);
      final int minutes = timeMatch.group(2) != null ? int.parse(timeMatch.group(2)!) : 0;
      final String? period = timeMatch.group(3);

      if (period == 'pm' && hour < 12) {
        hour += 12;
      } else if (period == 'am' && hour == 12) {
        hour = 0;
      }

      final bool isTomorrow = lower.contains('tomorrow');
      DateTime target;
      if (isTomorrow) {
        target = DateTime(tomorrow.year, tomorrow.month, tomorrow.day, hour, minutes);
      } else {
        target = DateTime(now.year, now.month, now.day, hour, minutes);
        if (target.isBefore(now)) {
          target = target.add(const Duration(days: 1));
        }
      }
      return target.millisecondsSinceEpoch;
    }

    // Bare "tomorrow"
    if (lower.contains('tomorrow')) {
      return DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 9, 0).millisecondsSinceEpoch;
    }

    return null;
  }

  void _registerAllDefaultCapabilities() {
    // -------------------------------------------------------------------------
    // 1. Internet Intelligence: web_search
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'web_search',
        description:
            'Search the live web for real-time information, weather forecasts, current news, or encyclopedic knowledge. Use whenever queries require live or factual information beyond your internal model weights.',
        domain: 'internet',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'query': <String, dynamic>{
              'type': 'string',
              'description': 'The search query or location to search for.',
            },
            'search_type': <String, dynamic>{
              'type': 'string',
              'enum': <String>['general', 'weather', 'news', 'factual'],
              'description': 'Optional search category hint.',
            },
          },
          'required': <String>['query'],
        },
        execute: (Map<String, dynamic> args) async {
          final String query = (args['query'] as String? ?? '').trim();
          final String? searchType = args['search_type'] as String?;
          if (query.isEmpty) {
            return <String, dynamic>{'success': false, 'message': 'Search query cannot be empty.'};
          }
          final Future<Map<String, dynamic>> Function(String, String?)? handler = _webSearchHandler;
          if (handler != null) {
            return await handler(query, searchType);
          }
          return <String, dynamic>{
            'success': false,
            'query': query,
            'message': 'Web search service is not configured.',
          };
        },
      ),
    );


    // -------------------------------------------------------------------------
    // 2. Device Control: open_app
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'open_app',
        description:
            'Launch an installed application on the user\'s Android device by name. DO NOT use this tool if the user request involves sending an email, writing a message, or playing media (e.g. "Open Gmail and send an update"). Use manage_email, send_message, or play_media instead.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'app_name': <String, dynamic>{
              'type': 'string',
              'description': 'Common name of the app to launch (e.g. YouTube, Chrome, WhatsApp, Camera).',
            },
            'package_name': <String, dynamic>{
              'type': 'string',
              'description': 'Optional exact package name if known.',
            },
          },
          'required': <String>['app_name'],
        },
        execute: (Map<String, dynamic> args) async {
          final String appName = (args['app_name'] as String? ?? args['app'] as String? ?? '').trim();
          final String? packageName = args['package_name'] as String?;
          return await _platformService.openApp(appName: appName, packageName: packageName);
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 3. Device Control: control_device_setting
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'control_device_setting',
        description: 'Control Android hardware or system settings such as flashlight, volume, Wi-Fi, Bluetooth, or screen display.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'setting_name': <String, dynamic>{
              'type': 'string',
              'enum': <String>['wifi', 'bluetooth', 'flashlight', 'volume', 'display', 'camera', 'settings'],
              'description': 'The device setting or hardware component to control.',
            },
            'state': <String, dynamic>{
              'type': 'boolean',
              'description': 'Target state (true for on, false for off). Used for flashlight, etc.',
            },
            'value': <String, dynamic>{
              'type': 'integer',
              'description': 'Target numeric value (0-100 for volume percent).',
            },
          },
          'required': <String>['setting_name'],
        },
        execute: (Map<String, dynamic> args) async {
          final String setting = (args['setting_name'] as String? ?? args['setting'] as String? ?? '').toLowerCase().trim();
          if (setting == 'flashlight' || setting == 'torch') {
            final dynamic rawState = args['state'];
            final bool? state = (rawState is bool)
                ? rawState
                : (rawState is String
                    ? (rawState.toLowerCase() == 'toggle'
                        ? null
                        : (rawState.toLowerCase() == 'on' || rawState.toLowerCase() == 'true'))
                    : null);
            return await _platformService.toggleFlashlight(state: state);
          } else if (setting == 'volume' || setting == 'sound') {
            final dynamic rawVal = args['value'] ?? args['volume'] ?? args['level'];
            final int? val = (rawVal is num)
                ? rawVal.toInt()
                : (rawVal is String ? int.tryParse(rawVal.replaceAll('%', '').trim()) : null);
            return await _platformService.setVolume(volumePercent: val);
          } else {
            return await _platformService.controlDevice(settingName: setting);
          }
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 4. Device Control: get_device_status
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'get_device_status',
        description: 'Retrieve real-time hardware status of the device: battery percentage, charging state, Wi-Fi status, volume level, and flashlight state.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        execute: (Map<String, dynamic> args) async {
          return await _platformService.getDeviceStatus();
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 5. Communication: search_contacts
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'search_contacts',
        description: 'Search device contacts by name to find phone numbers.',
        domain: 'device_control',
        requiredPermissions: const <String>['READ_CONTACTS'],
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'name': <String, dynamic>{
              'type': 'string',
              'description': 'The contact name or partial query to search for.',
            },
          },
          'required': <String>['name'],
        },
        execute: (Map<String, dynamic> args) async {
          final String name = (args['name'] as String? ?? args['name_query'] as String? ?? '').trim();
          return await _platformService.searchContacts(name: name);
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 6. Communication: place_phone_call
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'place_phone_call',
        description: 'Open the phone dialer to place a call to a contact or phone number.',
        domain: 'device_control',
        requiredPermissions: <String>['READ_CONTACTS'],
        isConfirmationRequired: true,
        confirmationPromptBuilder: (Map<String, dynamic> args) {
          final String target = (args['target_name'] as String? ?? args['target'] as String? ?? args['name'] as String? ?? 'the contact').trim();
          final String? number = args['phone_number'] as String?;
          return number != null && number.isNotEmpty
              ? 'I found $target with phone number $number. Would you like me to place the call?'
              : 'Would you like me to call $target?';
        },
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'target_name': <String, dynamic>{
              'type': 'string',
              'description': 'Name of the person or entity to call.',
            },
            'phone_number': <String, dynamic>{
              'type': 'string',
              'description': 'Optional phone number to dial directly.',
            },
            'confirmation': <String, dynamic>{
              'type': 'boolean',
              'description': 'True only after user explicitly confirms placing the call.',
            },
          },
          'required': <String>['target_name'],
        },
        execute: (Map<String, dynamic> args) async {
          final String target = (args['target_name'] as String? ?? args['target'] as String? ?? args['name'] as String? ?? '').trim();
          String? number = (args['phone_number'] as String?)?.trim();
          if ((number == null || number.isEmpty) && target.isNotEmpty) {
            final String digits = target.replaceAll(RegExp(r'[^0-9+]'), '');
            if (digits.length >= 7) {
              number = digits;
            } else {
              final Map<String, dynamic> contactRes = await _platformService.searchContacts(name: target);
              if (contactRes['permissionRequired'] != null) {
                return contactRes;
              }
              final List<dynamic> matches = (contactRes['contacts'] as List<dynamic>?) ?? <dynamic>[];
              if (matches.isEmpty) {
                return <String, dynamic>{
                  'success': false,
                  'target': target,
                  'message': 'No contact or phone number found for "$target".',
                };
              }
              Map<dynamic, dynamic>? selected;
              if (matches.length == 1) {
                selected = matches.first as Map<dynamic, dynamic>;
              } else {
                // Prefer exact case-insensitive name match or identical phone numbers
                final String targetLower = target.toLowerCase();
                final List<Map<dynamic, dynamic>> exactMatches = matches
                    .whereType<Map<dynamic, dynamic>>()
                    .where((Map<dynamic, dynamic> c) =>
                        (c['name'] ?? '').toString().trim().toLowerCase() == targetLower)
                    .toList();
                final Set<String> distinctPhones = matches
                    .whereType<Map<dynamic, dynamic>>()
                    .map((Map<dynamic, dynamic> c) {
                      final String d = (c['phone'] ?? c['phoneNumber'] ?? '')
                          .toString()
                          .replaceAll(RegExp(r'[^0-9]'), '');
                      return d.length > 10 ? d.substring(d.length - 10) : d;
                    })
                    .where((String d) => d.isNotEmpty)
                    .toSet();
                if (exactMatches.length == 1) {
                  selected = exactMatches.first;
                } else if (distinctPhones.length == 1) {
                  selected = matches.first as Map<dynamic, dynamic>;
                } else {
                  final String options = matches
                      .take(3)
                      .map((dynamic c) => '${c['name']} (${c['phone'] ?? c['phoneNumber'] ?? ''})')
                      .join(', ');
                  return <String, dynamic>{
                    'success': false,
                    'ambiguous': true,
                    'matches': matches.take(3).toList(),
                    'message': 'Multiple contacts match "$target": $options. Which one should I call?',
                  };
                }
              }
              number = (selected['phone'] ?? selected['phoneNumber'] ?? '').toString().trim();
            }
          }
          return await _platformService.callContact(targetName: target, phoneNumber: number);
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 7. Communication: send_message
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'send_message',
        description: 'Prepare and send an SMS or WhatsApp message to a recipient.',
        domain: 'device_control',
        requiredPermissions: <String>['READ_CONTACTS'],
        isConfirmationRequired: true,
        confirmationPromptBuilder: (Map<String, dynamic> args) {
          final String target = (args['target_name'] as String? ??
                  args['recipient'] as String? ??
                  args['target'] as String? ??
                  args['name'] as String? ??
                  'the contact')
              .trim();
          final String msg = (args['message'] as String? ?? args['text'] as String? ?? '').trim();
          return 'I have prepared your message to $target: "$msg". Would you like me to send it?';
        },
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'target_name': <String, dynamic>{
              'type': 'string',
              'description': 'Recipient name or phone number.',
            },
            'message': <String, dynamic>{
              'type': 'string',
              'description': 'Content of the message to send.',
            },
            'app': <String, dynamic>{
              'type': 'string',
              'enum': <String>['sms', 'whatsapp'],
              'description': 'Messaging application to use.',
            },
            'confirmation': <String, dynamic>{
              'type': 'boolean',
              'description': 'True only after user explicitly confirms sending this message.',
            },
          },
          'required': <String>['target_name', 'message'],
        },
        execute: (Map<String, dynamic> args) async {
          final String target = (args['target_name'] as String? ??
                  args['recipient'] as String? ??
                  args['target'] as String? ??
                  args['name'] as String? ??
                  '')
              .trim();
          final String message = (args['message'] as String? ?? args['text'] as String? ?? args['body'] as String? ?? '').trim();
          final String? app = (args['app'] as String?) ?? (args['platform'] as String?);
          if (target.isEmpty || message.isEmpty) {
            return <String, dynamic>{
              'success': false,
              'message': 'Recipient and message text are required to send a message.',
            };
          }
          String? phoneNumber = (args['phone_number'] as String?)?.trim();
          if (phoneNumber == null || phoneNumber.isEmpty) {
            final String digits = target.replaceAll(RegExp(r'[^0-9+]'), '');
            if (digits.length >= 7) {
              phoneNumber = digits;
            } else {
              final Map<String, dynamic> contactRes = await _platformService.searchContacts(name: target);
              if (contactRes['permissionRequired'] != null) {
                return contactRes;
              }
              final List<dynamic> matches = (contactRes['contacts'] as List<dynamic>?) ?? <dynamic>[];
              if (matches.isEmpty) {
                return <String, dynamic>{
                  'success': false,
                  'target': target,
                  'message': 'No contact or phone number found for "$target". Please provide their phone number.',
                };
              }
              if (matches.length > 1) {
                final String options = matches
                    .take(3)
                    .map((dynamic c) => '${c['name']} (${c['phone'] ?? c['phoneNumber'] ?? ''})')
                    .join(', ');
                return <String, dynamic>{
                  'success': false,
                  'ambiguous': true,
                  'matches': matches.take(3).toList(),
                  'message': 'Multiple contacts match "$target": $options. Which contact should I message?',
                };
              }
              final Map<dynamic, dynamic> first = matches.first as Map<dynamic, dynamic>;
              phoneNumber = (first['phone'] ?? first['phoneNumber'] ?? '').toString().trim();
            }
          }
          final PlatformActionService ps = _platformService;
          if (ps is MethodChannelPlatformActionService) {
            return await ps.sendMessageWithRecipient(
              targetName: target,
              message: message,
              app: app,
              phoneNumber: phoneNumber,
            );
          }
          return await ps.sendMessage(
            targetName: phoneNumber.isNotEmpty ? phoneNumber : target,
            message: message,
            app: app,
          );
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 8. Time: manage_alarm
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'manage_alarm',
        description: 'Set or inspect alarms on the device.',
        domain: 'device_control',
        isConfirmationRequired: true,
        confirmationPromptBuilder: (Map<String, dynamic> args) {
          final String action = (args['action'] as String? ?? 'set').toLowerCase().trim();
          final dynamic rawHour = args['hour'];
          final int? hour = (rawHour is num) ? rawHour.toInt() : (rawHour is String ? int.tryParse(rawHour) : null);
          final dynamic rawMin = args['minutes'] ?? args['minute'];
          final int minutes = (rawMin is num) ? rawMin.toInt() : (rawMin is String ? (int.tryParse(rawMin) ?? 0) : 0);
          if (action == 'cancel') {
            if (hour != null && hour >= 0 && hour <= 23) {
              final String period = hour >= 12 ? 'PM' : 'AM';
              final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
              final String displayMinutes = minutes.clamp(0, 59).toString().padLeft(2, '0');
              return 'Would you like me to cancel your $displayHour:$displayMinutes $period alarm?';
            }
            final String label = (args['label'] as String? ?? '').trim();
            return label.isNotEmpty
                ? 'Would you like me to cancel your "$label" alarm?'
                : 'Would you like me to cancel your next alarm?';
          }
          if (hour == null || hour < 0 || hour > 23) {
            return 'What time would you like me to set the alarm for?';
          }
          final String period = hour >= 12 ? 'PM' : 'AM';
          final int displayHour = (hour == 0 || hour == 12) ? 12 : (hour % 12);
          final String displayMinutes = minutes.clamp(0, 59).toString().padLeft(2, '0');
          final String formattedTime = '$displayHour:$displayMinutes $period';
          return action == 'update'
              ? 'Would you like me to update the alarm to $formattedTime?'
              : 'Would you like me to set an alarm for $formattedTime today?';
        },
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'action': <String, dynamic>{
              'type': 'string',
              'enum': <String>['set', 'show', 'cancel', 'update'],
              'description': 'The alarm action to perform.',
            },
            'hour': <String, dynamic>{
              'type': 'integer',
              'description': 'Alarm hour in 24-hour format (0-23).',
            },
            'minutes': <String, dynamic>{
              'type': 'integer',
              'description': 'Alarm minute (0-59).',
            },
            'label': <String, dynamic>{
              'type': 'string',
              'description': 'Optional label for the alarm.',
            },
            'confirmation': <String, dynamic>{
              'type': 'boolean',
              'description': 'True only after user explicitly confirms the alarm action.',
            },
          },
          'required': <String>['action'],
        },
        execute: (Map<String, dynamic> args) async {
          final String action = (args['action'] as String? ?? 'set').toLowerCase().trim();
          final dynamic rawHour = args['hour'];
          final int? hour = (rawHour is num) ? rawHour.toInt() : (rawHour is String ? int.tryParse(rawHour) : null);
          final dynamic rawMin = args['minutes'] ?? args['minute'];
          final int? parsedMin = (rawMin is num) ? rawMin.toInt() : (rawMin is String ? int.tryParse(rawMin) : null);
          final int minutes = parsedMin ?? 0;
          final String? label = (args['label'] as String?)?.trim();
          if (action == 'show') {
            return await _platformService.showAlarms();
          }
          if (action == 'cancel') {
            if (hour != null && (hour < 0 || hour > 23)) {
              return <String, dynamic>{
                'success': false,
                'message': 'Invalid alarm hour: $hour. Must be between 0 and 23.',
              };
            }
            if (minutes < 0 || minutes > 59) {
              return <String, dynamic>{
                'success': false,
                'message': 'Invalid alarm minutes: $minutes. Must be between 0 and 59.',
              };
            }
            final PlatformActionService ps = _platformService;
            if (ps is MethodChannelPlatformActionService) {
              return await ps.cancelAlarm(hour: hour, minutes: parsedMin, label: label);
            }
            return <String, dynamic>{
              'success': false,
              'message': 'Direct alarm cancellation is not supported on this platform service.',
            };
          }
          if (action == 'update') {
            if (hour == null || hour < 0 || hour > 23 || minutes < 0 || minutes > 59) {
              return <String, dynamic>{
                'success': false,
                'message': 'Please specify a valid updated alarm time (hour 0-23, minutes 0-59).',
              };
            }
            final PlatformActionService ps = _platformService;
            if (ps is MethodChannelPlatformActionService) {
              await ps.cancelAlarm(hour: null, minutes: null, label: label);
            }
            return await _platformService.setAlarm(hour: hour, minutes: minutes, label: label, skipUi: false);
          }
          if (hour == null || hour < 0 || hour > 23 || minutes < 0 || minutes > 59) {
            return <String, dynamic>{
              'success': false,
              'message': 'Please specify a valid alarm time (hour 0-23, minutes 0-59).',
            };
          }
          return await _platformService.setAlarm(hour: hour, minutes: minutes, label: label, skipUi: false);
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 9. Time: manage_timer
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'manage_timer',
        description: 'Start or configure a countdown timer on the device.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'action': <String, dynamic>{
              'type': 'string',
              'enum': <String>['set', 'cancel'],
              'description': 'Timer action.',
            },
            'seconds': <String, dynamic>{
              'type': 'integer',
              'description': 'Duration of timer in seconds.',
            },
            'label': <String, dynamic>{
              'type': 'string',
              'description': 'Optional label for the countdown.',
            },
          },
          'required': <String>['action', 'seconds'],
        },
        execute: (Map<String, dynamic> args) async {
          final String action = (args['action'] as String? ?? 'set').toLowerCase().trim();
          if (action == 'show') {
            return await _platformService.openApp(appName: 'clock');
          }
          if (action == 'cancel') {
            return <String, dynamic>{
              'success': false,
              'unsupported': true,
              'message': 'Android does not allow apps to cancel active Clock timers automatically. Please cancel the timer directly in the Clock app.',
            };
          }
          final dynamic rawSecs = args['duration_seconds'] ?? args['seconds'] ?? args['duration'];
          final int? seconds = (rawSecs is num)
              ? rawSecs.toInt()
              : (rawSecs is String ? int.tryParse(rawSecs.trim()) : null);
          if (seconds == null || seconds <= 0) {
            return <String, dynamic>{
              'success': false,
              'message': 'Please specify a valid positive timer duration in seconds.',
            };
          }
          final String? label = args['label'] as String?;
          return await _platformService.setTimer(seconds: seconds, message: label);
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 10. Scheduling: manage_calendar
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'manage_calendar',
        description: 'Create, query, or view calendar schedule and appointments.',
        domain: 'device_control',
        isConfirmationRequired: true,
        confirmationPromptBuilder: (Map<String, dynamic> args) {
          final String title = (args['title'] as String? ?? args['event'] as String? ?? 'this event').trim();
          return 'Would you like me to add "$title" to your calendar?';
        },
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'action': <String, dynamic>{
              'type': 'string',
              'enum': <String>['create', 'query', 'open'],
              'description': 'Calendar operation.',
            },
            'title': <String, dynamic>{
              'type': 'string',
              'description': 'Event title or meeting subject.',
            },
            'start_time_epoch_ms': <String, dynamic>{
              'type': 'integer',
              'description': 'Epoch timestamp in milliseconds for event start.',
            },
            'end_time_epoch_ms': <String, dynamic>{
              'type': 'integer',
              'description': 'Epoch timestamp in milliseconds for event end.',
            },
          },
          'required': <String>['action'],
        },
        execute: (Map<String, dynamic> args) async {
          String action = (args['action'] as String? ?? 'open').toLowerCase().trim();
          if (action == 'list') action = 'query';
          final String? title = args['title'] as String? ?? args['event'] as String?;
          final dynamic rawStart = args['start_time_epoch_ms'] ?? args['start_time'] ?? args['start_iso'];
          final int? startTime = parseScheduledTime(rawStart);
          final dynamic rawEnd = args['end_time_epoch_ms'] ?? args['end_time'] ?? args['end_iso'];
          final int? endTime = parseScheduledTime(rawEnd);
          return await _platformService.manageCalendar(
            action: action,
            title: title,
            startTimeEpochMs: startTime,
            endTimeEpochMs: endTime,
          );
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 11. Productivity: manage_tasks_notes
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'manage_tasks_notes',
        description: 'Create, list, complete, or delete personal to-dos, reminders, notes, and briefings.',
        domain: 'productivity',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'entity': <String, dynamic>{
              'type': 'string',
              'enum': <String>['task', 'reminder', 'note', 'summary'],
              'description': 'Productivity entity type.',
            },
            'action': <String, dynamic>{
              'type': 'string',
              'enum': <String>['create', 'list', 'complete', 'delete', 'get', 'update'],
              'description': 'Operation to execute.',
            },
            'title': <String, dynamic>{
              'type': 'string',
              'description': 'Title of the task, reminder, or note.',
            },
            'content': <String, dynamic>{
              'type': 'string',
              'description': 'Body text for notes.',
            },
            'scheduled_time': <String, dynamic>{
              'type': 'string',
              'description':
                  'Target time, date, or relative duration for reminders (e.g. "in 15 seconds", "in 2 minutes", "in 1 hour", "tomorrow at 10 AM", or ISO-8601 string).',
            },
            'priority': <String, dynamic>{
              'type': 'string',
              'enum': <String>['low', 'medium', 'high'],
              'description': 'Priority level for tasks.',
            },
          },
          'required': <String>['entity', 'action'],
        },
        execute: (Map<String, dynamic> args) async {
          final String entity = (args['entity'] as String? ?? args['item_type'] as String? ?? 'task').toLowerCase();
          String action = (args['action'] as String? ?? 'create').toLowerCase();
          if (action == 'add') action = 'create';
          final String title = (args['title'] as String? ?? args['item_text'] as String? ?? args['text'] as String? ?? '').trim();
          final String content = (args['content'] as String? ?? args['item_text'] as String? ?? args['text'] as String? ?? '').trim();

          if (entity == 'summary') {
            final Map<String, dynamic> summary = await _productivityService.getDailySummary();
            return <String, dynamic>{
              'success': true,
              'entity': 'summary',
              'summary': summary,
              'message': summary['briefing'] as String? ?? 'No active tasks or reminders.',
            };
          } else if (entity == 'reminder') {
            switch (action) {
              case 'create':
                final dynamic rawScheduled = args['scheduled_time'] ??
                    args['scheduledTime'] ??
                    args['time'] ??
                    args['date_time'] ??
                    args['due_time_epoch_ms'] ??
                    args['due_time'];
                int? due = parseScheduledTime(rawScheduled);

                String finalTitle = title;
                if (due == null && title.isNotEmpty) {
                  final RegExp relTitleRegex = RegExp(
                    r'\b(?:in\s+\d+\s*(?:mins?|minutes?|hrs?|hours?|secs?|seconds?)|in\s+(?:a\s+minute|1\s+minute|an\s+hour|1\s+hour|half\s+an\s+hour)|half\s+an\s+hour)\b',
                    caseSensitive: false,
                  );
                  final Match? relMatch = relTitleRegex.firstMatch(title);
                  if (relMatch != null) {
                    due = parseScheduledTime(relMatch.group(0)!);
                    final String stripped = title
                        .replaceFirst(relMatch.group(0)!, '')
                        .replaceAll(RegExp(r'\s+'), ' ')
                        .trim();
                    if (stripped.isNotEmpty) {
                      finalTitle = stripped;
                    }
                  }
                }

                final Map<String, dynamic> creationRes =
                    await _productivityService.createAndScheduleReminder(
                  title: finalTitle.isNotEmpty ? finalTitle : (title.isNotEmpty ? title : 'Reminder'),
                  dueTimeEpochMs: due,
                );

                final ReminderItem r = creationRes['reminder'] as ReminderItem;
                final bool isScheduled = creationRes['isAlarmScheduled'] == true;

                if (due != null) {
                  if (isScheduled) {
                    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(due);
                    final String timeStr =
                        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
                    return <String, dynamic>{
                      'success': true,
                      'action': 'create',
                      'reminder': r.toJson(),
                      'isAlarmScheduled': true,
                      'message': 'Reminder created: "${r.title}". Scheduled notification for $timeStr.',
                    };
                  } else {
                    return <String, dynamic>{
                      'success': false,
                      'action': 'create',
                      'reminder': r.toJson(),
                      'isAlarmScheduled': false,
                      'message':
                          'Reminder saved: "${r.title}", but failed to schedule system alarm: ${creationRes['scheduleMessage']}.',
                    };
                  }
                }

                return <String, dynamic>{
                  'success': true,
                  'action': 'create',
                  'reminder': r.toJson(),
                  'isAlarmScheduled': false,
                  'message': 'Reminder created: "${r.title}".',
                };
              case 'complete':
                final String lookup = (args['item_id'] as String? ?? title).trim();
                final bool ok = await _productivityService.completeReminder(lookup);
                return <String, dynamic>{
                  'success': ok,
                  'message': ok ? 'Reminder marked as completed.' : 'Reminder not found: "$lookup".',
                };
              case 'delete':
                final String lookup = (args['item_id'] as String? ?? title).trim();
                final bool ok = await _productivityService.deleteReminder(lookup);
                return <String, dynamic>{
                  'success': ok,
                  'message': ok ? 'Reminder deleted.' : 'Reminder not found: "$lookup".',
                };
              case 'update':
                final int? due = (args['due_time_epoch_ms'] as num?)?.toInt();
                final ReminderItem? updated = await _productivityService.updateReminder(
                  idOrTitle: title,
                  title: args['new_title'] as String?,
                  dueTimeEpochMs: due,
                );
                return <String, dynamic>{
                  'success': updated != null,
                  'action': 'update',
                  'reminder': updated?.toJson(),
                  'message': updated != null
                      ? 'Reminder updated: "${updated.title}".'
                      : 'Reminder not found: "$title".',
                };
              case 'list':
              default:
                final List<ReminderItem> list = await _productivityService.listReminders();
                return <String, dynamic>{
                  'success': true,
                  'count': list.length,
                  'reminders': list.map((ReminderItem r) => r.toJson()).toList(),
                  'message': list.isEmpty
                      ? 'You have no active reminders.'
                      : 'You have ${list.length} active reminders: ${list.map((r) => r.title).join(', ')}.',
                };
            }
          } else if (entity == 'task') {
            switch (action) {
              case 'create':
                final String prio = args['priority'] as String? ?? 'medium';
                final TaskItem t = await _productivityService.createTask(title: title, priority: prio);
                return <String, dynamic>{
                  'success': true,
                  'action': 'create',
                  'task': t.toJson(),
                  'message': 'Task added: "${t.title}".',
                };
              case 'complete':
                final String lookup = (args['item_id'] as String? ?? title).trim();
                final bool ok = await _productivityService.completeTask(lookup);
                return <String, dynamic>{
                  'success': ok,
                  'message': ok ? 'Task marked as completed.' : 'Task not found: "$lookup".',
                };
              case 'delete':
                final String lookup = (args['item_id'] as String? ?? title).trim();
                final bool ok = await _productivityService.deleteTask(lookup);
                return <String, dynamic>{
                  'success': ok,
                  'message': ok ? 'Task deleted.' : 'Task not found: "$lookup".',
                };
              case 'update':
              case 'get':
                return <String, dynamic>{
                  'success': false,
                  'unsupported': true,
                  'message': 'Task action "$action" is not supported directly; try creating or listing tasks.',
                };
              case 'list':
              default:
                final List<TaskItem> list = await _productivityService.listTasks();
                return <String, dynamic>{
                  'success': true,
                  'count': list.length,
                  'tasks': list.map((TaskItem t) => t.toJson()).toList(),
                  'message': list.isEmpty
                      ? 'You have no active tasks.'
                      : 'You have ${list.length} tasks: ${list.map((t) => t.title).join(', ')}.',
                };
            }
          } else if (entity == 'note') {
            switch (action) {
              case 'create':
                final NoteItem n = await _productivityService.createNote(
                  title: title.isEmpty ? 'Note' : title,
                  content: content.isNotEmpty ? content : title,
                );
                return <String, dynamic>{
                  'success': true,
                  'action': 'create',
                  'note': n.toJson(),
                  'message': 'Note saved: "${n.title}".',
                };
              case 'get':
                final NoteItem? n = await _productivityService.getNote(title);
                return <String, dynamic>{
                  'success': n != null,
                  'note': n?.toJson(),
                  'message': n != null ? 'Note "${n.title}": ${n.content}' : 'Note not found: "$title".',
                };
              case 'delete':
                final String lookup = (args['item_id'] as String? ?? title).trim();
                final bool ok = await _productivityService.deleteNote(lookup);
                return <String, dynamic>{
                  'success': ok,
                  'message': ok ? 'Note deleted.' : 'Note not found: "$lookup".',
                };
              case 'update':
              case 'complete':
                return <String, dynamic>{
                  'success': false,
                  'unsupported': true,
                  'message': 'Note action "$action" is not supported.',
                };
              case 'list':
              default:
                final List<NoteItem> list = await _productivityService.listNotes();
                return <String, dynamic>{
                  'success': true,
                  'count': list.length,
                  'notes': list.map((NoteItem n) => n.toJson()).toList(),
                  'message': list.isEmpty
                      ? 'You have no saved notes.'
                      : 'You have ${list.length} notes: ${list.map((n) => n.title).join(', ')}.',
                };
            }
          }
          return <String, dynamic>{'success': false, 'message': 'Unknown entity: $entity'};
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 12. Media: play_media
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'play_media',
        description: 'Play music, videos, podcasts, or search media on YouTube.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'media_query': <String, dynamic>{
              'type': 'string',
              'description': 'Song title, artist, podcast name, or video search query.',
            },
            'app': <String, dynamic>{
              'type': 'string',
              'description': 'Preferred media app (e.g. YouTube, Spotify).',
            },
          },
          'required': <String>['media_query'],
        },
        execute: (Map<String, dynamic> args) async {
          final String query = (args['media_query'] as String? ?? args['query'] as String? ?? args['q'] as String? ?? '').trim();
          final String? app = args['app'] as String?;
          return await _platformService.playMedia(mediaQuery: query, app: app);
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 12b. Media: control_active_media
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'control_active_media',
        description: 'Control active media sessions (pause, resume/play, next, previous, stop) without launching applications.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'action': <String, dynamic>{
              'type': 'string',
              'enum': <String>['play', 'pause', 'next', 'previous', 'stop'],
              'description': 'Media transport command.',
            },
          },
          'required': <String>['action'],
        },
        execute: (Map<String, dynamic> args) async {
          final String action = (args['action'] as String? ?? 'play').trim();
          return await _platformService.controlActiveMedia(action: action);
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 13. Communication: manage_email
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'manage_email',
        description:
            'Compose, draft, review, or prepare an email on the user\'s device. In natural conversation, collect the recipient, subject, and body across multiple turns. If the user asks Jarvis to write the body, generate a professional body from context. Action "read_draft" reads the completed draft aloud and asks for confirmation. Action "compose" or "send" launches the email application (e.g. Gmail) with recipient, subject, and body populated for the user to review and send.',
        domain: 'communication',
        isConfirmationRequired: true,
        confirmationPromptBuilder: (Map<String, dynamic> args) {
          final String recipient = (args['recipient'] as String? ?? 'the recipient').trim();
          final String subject = (args['subject'] as String? ?? 'No Subject').trim();
          final String body = (args['body'] as String? ?? '').trim();
          return 'Here is your draft email to $recipient. Subject: $subject. Body: $body. Would you like me to send it?';
        },
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'action': <String, dynamic>{
              'type': 'string',
              'enum': <String>['compose', 'read_draft', 'send', 'update', 'undo', 'delete'],
              'description': 'The email action to perform.',
            },
            'recipient': <String, dynamic>{
              'type': 'string',
              'description': 'Recipient email address (e.g. manager@example.com).',
            },
            'subject': <String, dynamic>{
              'type': 'string',
              'description': 'Subject line of the email.',
            },
            'body': <String, dynamic>{
              'type': 'string',
              'description': 'Full text body of the email.',
            },
            'app': <String, dynamic>{
              'type': 'string',
              'description': 'Target email application (e.g. "gmail").',
            },
          },
          'required': <String>['action'],
        },
        execute: (Map<String, dynamic> args) async {
          final String action = (args['action'] as String? ?? 'compose').toLowerCase();
          final String recipient = (args['recipient'] as String? ?? '').trim();
          final String subject = (args['subject'] as String? ?? 'No Subject').trim();
          final String body = (args['body'] as String? ?? '').trim();
          final String? app = args['app'] as String? ?? args['preferred_app'] as String?;
          final String userId = args['user_id'] as String? ?? 'default_user';
          final String? draftId = args['draft_id'] as String?;

          if (action == 'read_draft') {
            final EmailOperationResult res = await emailManager.getDraft(userId: userId, draftId: draftId);
            final String draftSummary = res.draft != null
                ? 'Here is your draft email to ${res.draft!.recipient}. Subject: ${res.draft!.subject}. Body: ${res.draft!.body}. Would you like me to send it?'
                : 'Here is your draft email to $recipient. Subject: $subject. Body: $body. Would you like me to send it?';
            return <String, dynamic>{
              'success': true,
              'action': 'read_draft',
              'recipient': res.draft?.recipient ?? recipient,
              'subject': res.draft?.subject ?? subject,
              'body': res.draft?.body ?? body,
              'draft_id': res.draft?.id ?? draftId,
              'provider': res.draft?.provider,
              'is_api_managed': res.draft?.provider != null && res.draft!.provider != 'intent_fallback',
              if (app != null) 'app': app,
              'message': draftSummary,
            };
          } else if (action == 'update') {
            final EmailOperationResult res = await emailManager.updateDraft(
              userId: userId,
              draftId: draftId,
              newRecipient: recipient.isNotEmpty ? recipient : null,
              newSubject: subject != 'No Subject' ? subject : null,
              newBody: body.isNotEmpty ? body : null,
            );
            return <String, dynamic>{
              'success': res.isSuccess,
              'action': 'update',
              'draft_id': res.providerDraftId ?? res.draft?.id,
              'recipient': res.draft?.recipient ?? recipient,
              'subject': res.draft?.subject ?? subject,
              'body': res.draft?.body ?? body,
              'provider': res.draft?.provider,
              'is_api_managed': res.draft?.provider != null && res.draft!.provider != 'intent_fallback',
              'message': res.message,
            };
          } else if (action == 'send') {
            final EmailOperationResult res = await emailManager.sendDraft(
              userId: userId,
              draftId: draftId,
              explicitConfirmationGranted: true,
              recipient: recipient.isNotEmpty ? recipient : null,
              subject: subject != 'No Subject' ? subject : null,
              body: body.isNotEmpty ? body : null,
            );
            return <String, dynamic>{
              'success': res.isSuccess,
              'action': 'send',
              'draft_id': res.providerDraftId,
              'provider': res.draft?.provider ?? 'gmail',
              'is_api_managed': res.isSuccess && res.draft?.provider != 'intent_fallback',
              'requiresUserAction': res.requiresUserAction,
              'message': res.message,
            };
          } else if (action == 'delete') {
            final EmailOperationResult res = await emailManager.deleteDraft(
              userId: userId,
              draftId: draftId,
            );
            return <String, dynamic>{
              'success': res.isSuccess,
              'action': 'delete',
              'message': res.message,
            };
          } else if (action == 'undo') {
            final EmailOperationResult res = await emailManager.undoLastModification(userId: userId);
            return <String, dynamic>{
              'success': res.isSuccess,
              'action': 'undo',
              'draft_id': res.draft?.id ?? draftId,
              'recipient': res.draft?.recipient ?? recipient,
              'subject': res.draft?.subject ?? subject,
              'body': res.draft?.body ?? body,
              'provider': res.draft?.provider,
              'is_api_managed': res.draft?.provider != null && res.draft!.provider != 'intent_fallback',
              'message': res.message,
            };
          } else {
            // 'compose' or 'create'
            if (recipient.isEmpty) {
              return <String, dynamic>{
                'success': false,
                'action': action,
                'message': 'Cannot prepare email without a recipient address.',
              };
            }
            final EmailOperationResult res = await emailManager.createDraft(
              userId: userId,
              recipient: recipient,
              subject: subject,
              body: body,
              preferredProvider: app,
            );
            return <String, dynamic>{
              'success': res.isSuccess,
              'action': action,
              'draft_id': res.providerDraftId ?? res.draft?.id,
              'recipient': recipient,
              'subject': subject,
              'body': body,
              'provider': res.draft?.provider,
              'is_api_managed': res.draft?.provider != null && res.draft!.provider != 'intent_fallback',
              'requiresUserAction': res.requiresUserAction,
              if (app != null) 'app': app,
              'message': res.message,
            };
          }
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 14. Travel: search_travel_options
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'search_travel_options',
        description: 'Search bus or travel options between cities (e.g. for RedBus travel assistance). Retrieves real schedules, operators, and fare ranges, and can launch the RedBus application.',
        domain: 'travel',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'source': <String, dynamic>{
              'type': 'string',
              'description': 'Origin city or location (e.g. Hosur).',
            },
            'destination': <String, dynamic>{
              'type': 'string',
              'description': 'Destination city (e.g. Madurai).',
            },
            'date': <String, dynamic>{
              'type': 'string',
              'description': 'Travel date or relative date (e.g. tomorrow, today).',
            },
            'mode': <String, dynamic>{
              'type': 'string',
              'enum': <String>['bus', 'train', 'flight'],
              'description': 'Mode of transportation (default: bus).',
            },
          },
          'required': <String>['source', 'destination'],
        },
        execute: (Map<String, dynamic> args) async {
          final String source = (args['source'] as String? ?? '').trim();
          final String dest = (args['destination'] as String? ?? '').trim();
          final String date = (args['date'] as String? ?? 'tomorrow').trim();
          final String mode = (args['mode'] as String? ?? 'bus').toLowerCase().trim();
          if (source.isEmpty || dest.isEmpty) {
            return <String, dynamic>{
              'success': false,
              'message': 'Both origin and destination cities are required to search travel options.',
            };
          }
          final String query = mode == 'bus'
              ? 'buses from $source to $dest $date redbus fare'
              : '$mode from $source to $dest $date schedule fare';

          Map<String, dynamic>? searchResult;
          final Future<Map<String, dynamic>> Function(String, String?)? handler = _webSearchHandler;
          if (handler != null) {
            try {
              searchResult = await handler(query, 'general');
            } catch (_) {}
          }

          String? retrievedInfo;
          final String rawAnswer = (searchResult?['answer'] as String? ?? '').trim();
          if (rawAnswer.isNotEmpty) {
            retrievedInfo = rawAnswer;
          } else if (searchResult?['results'] is List &&
              (searchResult!['results'] as List<dynamic>).isNotEmpty) {
            final List<dynamic> list = searchResult['results'] as List<dynamic>;
            final List<String> snippets = list
                .whereType<Map<dynamic, dynamic>>()
                .take(3)
                .map((Map<dynamic, dynamic> r) =>
                    '${r['title'] ?? ''}: ${r['snippet'] ?? ''}'.trim())
                .where((String s) => s.length > 2)
                .toList();
            if (snippets.isNotEmpty) {
              retrievedInfo = snippets.join(' | ');
            }
          }

          bool appLaunched = false;
          if (mode == 'bus') {
            final Map<String, dynamic> appLaunch = await _platformService.openApp(
              appName: 'RedBus',
              packageName: 'in.redbus.android',
            );
            appLaunched = appLaunch['success'] == true;
          }

          if (retrievedInfo == null && !appLaunched) {
            return <String, dynamic>{
              'success': false,
              'source': source,
              'destination': dest,
              'date': date,
              'mode': mode,
              'appLaunched': false,
              'message': 'Live $mode schedules between $source and $dest are currently unavailable.',
            };
          }

          final String summary = retrievedInfo ??
              'Live $mode fares could not be retrieved right now.';
          final String appSuffix = mode == 'bus'
              ? (appLaunched
                  ? ' I have opened RedBus so you can check seats and complete your booking.'
                  : ' RedBus could not be launched on this device.')
              : '';

          return <String, dynamic>{
            'success': true,
            'source': source,
            'destination': dest,
            'date': date,
            'mode': mode,
            'fareInfo': summary,
            'sources': searchResult?['sources'] ?? const <dynamic>[],
            'appLaunched': appLaunched,
            'requiresUserAction': true,
            'message': '$summary$appSuffix'.trim(),
          };
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 14. Long-Term Memory: save_user_memory
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'save_user_memory',
        description:
            'Save a persistent fact, preference, habit, or detail about the user for future conversations (e.g. "User prefers short answers", "Preferred programming language is Python", "User favorite airline is IndiGo").',
        domain: 'productivity',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'fact': <String, dynamic>{
              'type': 'string',
              'description': 'The exact user preference, fact, or detail to remember permanently.',
            },
            'category': <String, dynamic>{
              'type': 'string',
              'description': 'Optional category tag (e.g. preference, identity, habit, work).',
            },
          },
          'required': <String>['fact'],
        },
        execute: (Map<String, dynamic> args) async {
          final String fact = (args['fact'] as String? ?? '').trim();
          if (fact.isEmpty) {
            return <String, dynamic>{'success': false, 'message': 'Memory fact cannot be empty.'};
          }
          if (PersistentMemoryService.isSensitiveSecret(fact)) {
            return <String, dynamic>{
              'success': false,
              'message': 'Refused to save memory: sensitive credentials, passwords, or tokens cannot be stored.',
            };
          }
          final bool added = await _persistentMemoryService.addMemory(fact);
          if (added) {
            return <String, dynamic>{
              'success': true,
              'fact': fact,
              'message': 'I will remember that: $fact.',
            };
          } else {
            return <String, dynamic>{
              'success': false,
              'message': 'Could not save memory.',
            };
          }
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 15. Long-Term Memory: search_user_memories
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'search_user_memories',
        description:
            'Retrieve, search, or list saved user memories, preferences, and personal details. If query is provided, searches for memories matching the query; if query is omitted or empty, lists all saved memories.',
        domain: 'productivity',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'query': <String, dynamic>{
              'type': 'string',
              'description': 'Optional search keyword or topic (e.g. "programming language", "answer style", "coffee"). Leave empty to list all memories.',
            },
          },
        },
        execute: (Map<String, dynamic> args) async {
          final String? query = args['query'] as String?;
          final List<String> results = await _persistentMemoryService.searchMemories(query);
          if (results.isEmpty) {
            final String msg = query != null && query.trim().isNotEmpty
                ? 'I do not have any saved memories matching "$query".'
                : 'I do not have any saved memories about you yet.';
            return <String, dynamic>{
              'success': true,
              'count': 0,
              'memories': <String>[],
              'message': msg,
            };
          }
          final String summary = results.map((m) => '- $m').join('\n');
          return <String, dynamic>{
            'success': true,
            'count': results.length,
            'memories': results,
            'message': 'Here is what I remember:\n$summary',
          };
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 16. Long-Term Memory: update_user_memory
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'update_user_memory',
        description:
            'Update or replace an existing saved user memory or preference with new information (e.g. updating answer style preference from short answers to detailed explanations).',
        domain: 'productivity',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'target_query': <String, dynamic>{
              'type': 'string',
              'description': 'The keyword, topic, or previous fact identifying the memory to update.',
            },
            'new_fact': <String, dynamic>{
              'type': 'string',
              'description': 'The new updated preference or fact to store.',
            },
          },
          'required': <String>['target_query', 'new_fact'],
        },
        execute: (Map<String, dynamic> args) async {
          final String target = (args['target_query'] as String? ?? args['old_fact'] as String? ?? '').trim();
          final String newFact = (args['new_fact'] as String? ?? args['fact'] as String? ?? '').trim();
          if (target.isEmpty || newFact.isEmpty) {
            return <String, dynamic>{'success': false, 'message': 'Target query and new fact must be provided.'};
          }
          final res = await _persistentMemoryService.updateMemory(targetQuery: target, newFact: newFact);
          return <String, dynamic>{
            'success': res.success,
            'old_fact': res.oldFact,
            'new_fact': newFact,
            'is_ambiguous': res.isAmbiguous,
            'matches': res.matches,
            'message': res.message,
          };
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 17. Long-Term Memory: delete_user_memory
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'delete_user_memory',
        description:
            'Delete or forget a specific saved user memory or preference matching the target query (e.g. "Forget that I prefer short answers", "Remove my previous airline preference").',
        domain: 'productivity',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'target_query': <String, dynamic>{
              'type': 'string',
              'description': 'The keyword, topic, or specific fact identifying the memory to forget.',
            },
          },
          'required': <String>['target_query'],
        },
        execute: (Map<String, dynamic> args) async {
          final String target = (args['target_query'] as String? ?? args['fact'] as String? ?? '').trim();
          if (target.isEmpty) {
            return <String, dynamic>{'success': false, 'message': 'Target query cannot be empty.'};
          }
          final res = await _persistentMemoryService.deleteMemory(target);
          return <String, dynamic>{
            'success': res.success,
            'deleted_fact': res.deletedFact,
            'is_ambiguous': res.isAmbiguous,
            'matches': res.matches,
            'message': res.message,
          };
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 18. Long-Term Memory: clear_user_memories
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'clear_user_memories',
        description:
            'Permanently erase and forget all saved user memories and preferences. THIS ACTION REQUIRES EXPLICIT USER CONFIRMATION BEFORE EXECUTION.',
        domain: 'productivity',
        isConfirmationRequired: true,
        confirmationPromptBuilder: (Map<String, dynamic> args) =>
            'Are you sure you want to forget all saved memories? This action cannot be undone.',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'confirmation': <String, dynamic>{
              'type': 'boolean',
              'description': 'Whether user has confirmed clearing all memories.',
            },
          },
        },
        execute: (Map<String, dynamic> args) async {
          final bool cleared = await _persistentMemoryService.clearAllMemories();
          return <String, dynamic>{
            'success': cleared,
            'message': cleared
                ? 'I have cleared all your saved memories.'
                : 'Failed to clear saved memories from storage.',
          };
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 19. Long-Term Memory: manage_user_memory
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'manage_user_memory',
        description:
            'Manage user persistent memory: save, search, update, delete, or clear personal facts and preferences.',
        domain: 'productivity',
        confirmationPromptBuilder: (Map<String, dynamic> args) {
          final String act = (args['action'] as String? ?? '').toLowerCase();
          if (act == 'clear' || act == 'clear_all') {
            return 'Are you sure you want to forget all saved memories? This action cannot be undone.';
          }
          return 'Would you like me to proceed with memory management?';
        },
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'action': <String, dynamic>{
              'type': 'string',
              'enum': <String>['save', 'search', 'list', 'update', 'delete', 'clear'],
              'description': 'The memory operation to execute.',
            },
            'fact': <String, dynamic>{
              'type': 'string',
              'description': 'The fact or preference to save, or the new fact for update.',
            },
            'target_query': <String, dynamic>{
              'type': 'string',
              'description': 'The search or identification query for search, update, or delete.',
            },
            'new_fact': <String, dynamic>{
              'type': 'string',
              'description': 'The replacement fact for update action.',
            },
            'confirmation': <String, dynamic>{
              'type': 'boolean',
              'description': 'True only after user explicitly confirms clearing all memories.',
            },
          },
          'required': <String>['action'],
        },
        execute: (Map<String, dynamic> args) async {
          final String action = (args['action'] as String? ?? '').toLowerCase();
          switch (action) {
            case 'save':
              final String fact = (args['fact'] as String? ?? '').trim();
              if (fact.isEmpty) {
                return <String, dynamic>{'success': false, 'message': 'Memory fact cannot be empty.'};
              }
              if (PersistentMemoryService.isSensitiveSecret(fact)) {
                return <String, dynamic>{'success': false, 'message': 'Refused to save memory: sensitive credentials or secrets cannot be stored.'};
              }
              final bool added = await _persistentMemoryService.addMemory(fact);
              return <String, dynamic>{'success': added, 'fact': fact, 'message': added ? 'I will remember that: $fact.' : 'Memory already saved.'};
            case 'search':
            case 'list':
              final String? q = args['target_query'] as String? ?? args['fact'] as String?;
              final List<String> list = await _persistentMemoryService.searchMemories(q);
              if (list.isEmpty) {
                return <String, dynamic>{'success': true, 'count': 0, 'memories': <String>[], 'message': 'No saved memories found.'};
              }
              return <String, dynamic>{'success': true, 'count': list.length, 'memories': list, 'message': 'Found ${list.length} memories:\n${list.map((m) => "- $m").join("\n")}'};
            case 'update':
              final String target = (args['target_query'] as String? ?? '').trim();
              final String newF = (args['new_fact'] as String? ?? args['fact'] as String? ?? '').trim();
              if (target.isEmpty) {
                return <String, dynamic>{
                  'success': false,
                  'message': 'Please specify which memory you want to update.',
                };
              }
              final res = await _persistentMemoryService.updateMemory(targetQuery: target, newFact: newF);
              return <String, dynamic>{'success': res.success, 'old_fact': res.oldFact, 'new_fact': newF, 'is_ambiguous': res.isAmbiguous, 'matches': res.matches, 'message': res.message};
            case 'delete':
              final String target = (args['target_query'] as String? ?? args['fact'] as String? ?? '').trim();
              if (target.isEmpty) {
                return <String, dynamic>{
                  'success': false,
                  'message': 'Please specify which memory you want to delete.',
                };
              }
              final res = await _persistentMemoryService.deleteMemory(target);
              return <String, dynamic>{'success': res.success, 'deleted_fact': res.deletedFact, 'is_ambiguous': res.isAmbiguous, 'matches': res.matches, 'message': res.message};
            case 'clear':
            case 'clear_all':
              final bool cleared = await _persistentMemoryService.clearAllMemories();
              return <String, dynamic>{
                'success': cleared,
                'message': cleared
                    ? 'I have cleared all your saved memories.'
                    : 'Failed to clear saved memories from storage.',
              };
            default:
              return <String, dynamic>{'success': false, 'message': 'Unsupported memory action: $action'};
          }
        },
      ),
    );

    // 16. Date/Time Intelligence: resolve_datetime
    registerTool(
      ToolDefinition(
        name: 'resolve_datetime',
        domain: 'internet',
        description:
            'Deterministically resolve relative dates, calendar arithmetic, day-count differences, weekday lookups, and timezone conversions.',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'expression': <String, dynamic>{
              'type': 'string',
              'description': 'Date/time expression to resolve (e.g. tomorrow, next Monday, in 2 hours).',
            },
            'operation': <String, dynamic>{
              'type': 'string',
              'enum': <String>['resolve', 'days_between', 'convert_timezone'],
            },
            'target_timezone': <String, dynamic>{
              'type': 'string',
            },
          },
          'required': <String>['expression'],
        },
        execute: (Map<String, dynamic> args) async {
          final String expr = (args['expression'] as String? ?? '').trim();
          final String op = (args['operation'] as String? ?? 'resolve').toLowerCase().trim();
          final String? targetTz = (args['target_timezone'] as String?)?.trim();
          final DateTime now = DateTime.now();

          if (op == 'days_between') {
            final int? targetMs = parseScheduledTime(expr, referenceNow: now);
            if (targetMs == null) {
              return <String, dynamic>{
                'success': false,
                'operation': op,
                'expression': expr,
                'message': 'Could not parse target date for days_between: "$expr".',
              };
            }
            final DateTime targetDate = DateTime.fromMillisecondsSinceEpoch(targetMs);
            final DateTime startDay = DateTime(now.year, now.month, now.day);
            final DateTime endDay = DateTime(targetDate.year, targetDate.month, targetDate.day);
            final int days = endDay.difference(startDay).inDays;
            return <String, dynamic>{
              'success': true,
              'operation': op,
              'expression': expr,
              'days_difference': days,
              'target_iso': targetDate.toIso8601String(),
            };
          }

          if (op == 'convert_timezone') {
            if (targetTz == null || targetTz.isEmpty) {
              return <String, dynamic>{
                'success': false,
                'operation': op,
                'message': 'target_timezone is required for convert_timezone.',
              };
            }
            const Map<String, int> tzOffsetsMinutes = <String, int>{
              'utc': 0,
              'gmt': 0,
              'ist': 330,
              'asia/kolkata': 330,
              'pst': -480,
              'pdt': -420,
              'est': -300,
              'edt': -240,
              'jst': 540,
              'sgt': 480,
              'gst': 240,
            };
            final int? offsetMin = tzOffsetsMinutes[targetTz.toLowerCase()];
            if (offsetMin == null) {
              return <String, dynamic>{
                'success': false,
                'operation': op,
                'target_timezone': targetTz,
                'message': 'Unsupported target timezone: "$targetTz".',
              };
            }
            final int? parsedMs = parseScheduledTime(expr, referenceNow: now);
            final DateTime baseUtc = (parsedMs != null
                    ? DateTime.fromMillisecondsSinceEpoch(parsedMs)
                    : now)
                .toUtc();
            final DateTime converted = baseUtc.add(Duration(minutes: offsetMin));
            return <String, dynamic>{
              'success': true,
              'operation': op,
              'target_timezone': targetTz,
              'converted_iso': converted.toIso8601String(),
            };
          }

          if (op != 'resolve') {
            return <String, dynamic>{
              'success': false,
              'operation': op,
              'message': 'Unsupported resolve_datetime operation: "$op".',
            };
          }

          final int? epochMs = parseScheduledTime(expr, referenceNow: now);
          if (epochMs != null) {
            final DateTime resolved = DateTime.fromMillisecondsSinceEpoch(epochMs);
            return <String, dynamic>{
              'success': true,
              'operation': op,
              'expression': expr,
              'resolved_iso': resolved.toIso8601String(),
              'current_local_iso': now.toIso8601String(),
            };
          }
          return <String, dynamic>{
            'success': true,
            'operation': op,
            'expression': expr,
            'current_local_iso': now.toIso8601String(),
            'timezone_offset': now.timeZoneOffset.toString(),
          };
        },
      ),
    );

    // -------------------------------------------------------------------------
    // 18. Screen Reading & UI Interaction (AccessibilityService)
    // -------------------------------------------------------------------------
    registerTool(
      ToolDefinition(
        name: 'read_screen',
        description:
            'Read visible text, titles, and numbered clickable items on the current mobile screen (e.g. YouTube search results, app screens, lists). Call this when the user asks what is on screen or wants to select/play a specific item on display.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        execute: (Map<String, dynamic> args) async {
          return await _screenService.readScreen();
        },
      ),
    );

    registerTool(
      ToolDefinition(
        name: 'tap_screen_item',
        description:
            'Tap an item on the current mobile screen by 1-based index from read_screen (e.g. 2 for the second video/song) or by matching visible text/title.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'index': <String, dynamic>{
              'type': 'integer',
              'description': '1-based index of the item from read_screen.',
            },
            'query': <String, dynamic>{
              'type': 'string',
              'description': 'Visible text or title substring to match and tap.',
            },
            'x': <String, dynamic>{
              'type': 'integer',
              'description': 'Optional X screen coordinate to tap.',
            },
            'y': <String, dynamic>{
              'type': 'integer',
              'description': 'Optional Y screen coordinate to tap.',
            },
          },
        },
        execute: (Map<String, dynamic> args) async {
          final int? index = args['index'] is num ? (args['index'] as num).toInt() : int.tryParse('${args['index'] ?? ''}');
          final String? query = args['query'] as String?;
          final int? x = args['x'] is num ? (args['x'] as num).toInt() : null;
          final int? y = args['y'] is num ? (args['y'] as num).toInt() : null;
          return await _screenService.tapScreenItem(
            index: index,
            query: query,
            x: x,
            y: y,
          );
        },
      ),
    );

    registerTool(
      ToolDefinition(
        name: 'scroll_screen',
        description: 'Scroll the current mobile screen down, up, left, or right.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'direction': <String, dynamic>{
              'type': 'string',
              'enum': <String>['down', 'up', 'left', 'right'],
              'description': 'Direction to scroll.',
            },
          },
        },
        execute: (Map<String, dynamic> args) async {
          final String dir = (args['direction'] as String? ?? 'down').trim();
          return await _screenService.scrollScreen(direction: dir);
        },
      ),
    );

    registerTool(
      ToolDefinition(
        name: 'open_accessibility_settings',
        description:
            'Open Android Accessibility settings so the user can enable SiriBot Screen Assistant when read_screen or tap_screen_item reports needs_permission=true.',
        domain: 'device_control',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        execute: (Map<String, dynamic> args) async {
          return await _screenService.openAccessibilitySettings();
        },
      ),
    );
  }

  /// Returns a structured list of all registered capabilities and their metadata.
  List<Map<String, dynamic>> getCapabilityDescriptions() {
    return _tools.values.map((ToolDefinition t) => <String, dynamic>{
      'name': t.name,
      'domain': t.domain,
      'description': t.description,
      'requiredPermissions': t.requiredPermissions,
      'isConfirmationRequired': t.isConfirmationRequired,
      'requiredParameters': t.requiredParameters,
    }).toList();
  }

  /// Spoken capability summary explaining what Jarvis supports dynamically.
  String summarizeCapabilities() {
    return 'I can search the web, control device settings and status, make calls, send messages and emails, manage alarms and timers, schedule calendar events, track tasks and reminders, control media playback, and find travel options.';
  }
}
