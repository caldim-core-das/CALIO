import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../oauth/oauth_token_manager.dart';

/// Execution result from Google Calendar Cloud API.
class CalendarApiResult {
  final bool isSuccess;
  final bool isVerified;
  final String? eventId;
  final String? title;
  final DateTime? startTime;
  final DateTime? endTime;
  final String message;
  final String? htmlLink;

  const CalendarApiResult({
    required this.isSuccess,
    this.isVerified = false,
    this.eventId,
    this.title,
    this.startTime,
    this.endTime,
    required this.message,
    this.htmlLink,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'success': isSuccess,
        'verified': isVerified,
        'event_id': eventId,
        'title': title,
        'start_time': startTime?.toIso8601String(),
        'end_time': endTime?.toIso8601String(),
        'message': message,
        'html_link': htmlLink,
      };
}

/// Headless Google Calendar REST API Service for Jarvis (Tier 1 Integration).
/// Scoped strictly to the approved sensitive scope: `calendar.events`.
class GoogleCalendarService {
  final OAuthTokenManager tokenManager;
  final HttpClient _httpClient;
  static const String calendarScope = 'https://www.googleapis.com/auth/calendar.events';
  static const String baseUrl = 'https://www.googleapis.com/calendar/v3';

  GoogleCalendarService({
    required this.tokenManager,
    HttpClient? httpClient,
  }) : _httpClient = httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));

  /// Dispatches an HTTP request with exponential backoff and full jitter on rate limits (HTTP 429/503).
  Future<HttpClientResponse> _requestWithRetry(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
    required String accessToken,
    int maxRetries = 3,
  }) async {
    int attempts = 0;
    final Random random = Random();

    while (true) {
      attempts++;
      try {
        final HttpClientRequest request = await _httpClient.openUrl(method, uri);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
        request.headers.contentType = ContentType.json;
        if (body != null) {
          request.write(jsonEncode(body));
        }
        final HttpClientResponse response = await request.close();

        if (response.statusCode == 429 || response.statusCode == 503) {
          if (attempts < maxRetries) {
            // Full jitter exponential backoff: sleep between 0 and min(maxSleep, base * 2^attempt)
            final int maxBackoffMs = min(4000, (500 * pow(2, attempts)).toInt());
            final int jitterMs = random.nextInt(maxBackoffMs);
            debugPrint('[GoogleCalendarService] HTTP ${response.statusCode} rate limit. Retrying in ${jitterMs}ms (attempt $attempts/$maxRetries)...');
            await Future<void>.delayed(Duration(milliseconds: jitterMs));
            continue;
          }
        }
        return response;
      } catch (e) {
        if (attempts >= maxRetries) rethrow;
        final int jitterMs = random.nextInt(1000);
        await Future<void>.delayed(Duration(milliseconds: jitterMs));
      }
    }
  }

  /// Creates a calendar event headlessly and verifies postcondition with a read-after-write assertion.
  Future<CalendarApiResult> createEvent({
    required String title,
    required DateTime startTime,
    required DateTime endTime,
    String? description,
    String? location,
  }) async {
    final OAuthTokenBundle? token =
        await tokenManager.vault.getToken('google') ??
        await tokenManager.vault.getToken('gmail:default_user');
    if (token == null) {
      return CalendarApiResult(
        isSuccess: false,
        isVerified: false,
        message: 'Google Calendar is not connected. Please connect Google Calendar in settings.',
      );
    }
    if (token.isExpired) {
      return CalendarApiResult(
        isSuccess: false,
        isVerified: false,
        message: 'Google Calendar session has expired. Please reconnect your Google account.',
      );
    }

    try {
      final Uri createUri = Uri.parse('$baseUrl/calendars/primary/events');
      final Map<String, dynamic> eventPayload = <String, dynamic>{
        'summary': title,
        if (description != null) 'description': description,
        if (location != null) 'location': location,
        'start': <String, dynamic>{
          'dateTime': startTime.toUtc().toIso8601String(),
        },
        'end': <String, dynamic>{
          'dateTime': endTime.toUtc().toIso8601String(),
        },
      };

      final HttpClientResponse response = await _requestWithRetry(
        'POST',
        createUri,
        body: eventPayload,
        accessToken: token.accessToken,
      );

      final String responseBody = await response.transform(utf8.decoder).join();
      if (response.statusCode == 200 || response.statusCode == 201) {
        final Map<String, dynamic> data = jsonDecode(responseBody) as Map<String, dynamic>;
        final String? eventId = data['id'] as String?;
        final String? htmlLink = data['htmlLink'] as String?;

        // ---------------------------------------------------------------------
        // Evidence-Based Postcondition Assertion (Read-After-Write Verification)
        // ---------------------------------------------------------------------
        bool verified = false;
        if (eventId != null) {
          verified = await _verifyEventExists(eventId, token.accessToken);
        }

        return CalendarApiResult(
          isSuccess: true,
          isVerified: verified,
          eventId: eventId,
          title: title,
          startTime: startTime,
          endTime: endTime,
          htmlLink: htmlLink,
          message: verified
              ? 'I have scheduled and verified "$title" on your Google Calendar.'
              : 'I have scheduled "$title" on your Google Calendar.',
        );
      } else if (response.statusCode == 401) {
        return CalendarApiResult(
          isSuccess: false,
          isVerified: false,
          message: 'Your Google Calendar authentication expired. Please reconnect your account.',
        );
      } else {
        return CalendarApiResult(
          isSuccess: false,
          isVerified: false,
          message: 'Google Calendar API error (HTTP ${response.statusCode}): $responseBody',
        );
      }
    } catch (e) {
      return CalendarApiResult(
        isSuccess: false,
        isVerified: false,
        message: 'Failed to create calendar event: $e',
      );
    }
  }

  /// Queries an event by ID to assert empirical evidence of creation.
  Future<bool> _verifyEventExists(String eventId, String accessToken) async {
    try {
      final Uri getUri = Uri.parse('$baseUrl/calendars/primary/events/$eventId');
      final HttpClientResponse response = await _requestWithRetry(
        'GET',
        getUri,
        accessToken: accessToken,
      );
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Lists upcoming calendar events.
  Future<Map<String, dynamic>> listEvents({
    DateTime? timeMin,
    DateTime? timeMax,
    int maxResults = 10,
  }) async {
    final OAuthTokenBundle? token = await tokenManager.vault.getToken('google');
    if (token == null) {
      return <String, dynamic>{
        'success': false,
        'message': 'Google Calendar is not connected.',
      };
    }

    try {
      final DateTime minTime = timeMin ?? DateTime.now();
      final Uri listUri = Uri.parse('$baseUrl/calendars/primary/events').replace(
        queryParameters: <String, String>{
          'timeMin': minTime.toUtc().toIso8601String(),
          if (timeMax != null) 'timeMax': timeMax.toUtc().toIso8601String(),
          'maxResults': maxResults.toString(),
          'singleEvents': 'true',
          'orderBy': 'startTime',
        },
      );

      final HttpClientResponse response = await _requestWithRetry(
        'GET',
        listUri,
        accessToken: accessTokenOrEmpty(token),
      );

      final String responseBody = await response.transform(utf8.decoder).join();
      if (response.statusCode == 200) {
        final Map<String, dynamic> data = jsonDecode(responseBody) as Map<String, dynamic>;
        final List<dynamic> items = data['items'] as List<dynamic>? ?? <dynamic>[];
        return <String, dynamic>{
          'success': true,
          'count': items.length,
          'events': items,
          'message': items.isEmpty
              ? 'You have no upcoming events on your Google Calendar.'
              : 'Found ${items.length} upcoming events on your calendar.',
        };
      } else {
        return <String, dynamic>{
          'success': false,
          'message': 'Failed to retrieve calendar events (HTTP ${response.statusCode}).',
        };
      }
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Calendar query error: $e',
      };
    }
  }

  static String accessTokenOrEmpty(OAuthTokenBundle token) => token.accessToken;
}
