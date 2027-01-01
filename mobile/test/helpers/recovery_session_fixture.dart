import 'dart:async';
import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

/// ネットワークへ送信しない、セッション照合専用のテストデータ。
Session recoverySessionFixture({
  String userId = 'recovery-user',
  String sessionId = 'recovery-session',
  int issuedAt = 1,
  int expiresAt = 4102444800,
  bool hasRecoveryMethod = false,
}) {
  String encode(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return Session.fromJson({
    'access_token': '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({
          'sub': userId,
          'session_id': sessionId,
          'iat': issuedAt,
          'exp': expiresAt,
          if (hasRecoveryMethod)
            'amr': [
              {'method': 'recovery', 'timestamp': issuedAt}
            ],
        })}.AA',
    'refresh_token': 'fixture-refresh',
    'token_type': 'bearer',
    'user': {
      'id': userId,
      'aud': 'authenticated',
      'app_metadata': <String, dynamic>{},
      'user_metadata': <String, dynamic>{},
      'created_at': '2026-01-01T00:00:00Z',
      'email_confirmed_at': '2026-01-01T00:00:00Z',
    },
  })!;
}

class MemoryAuthStorage extends LocalStorage {
  String? value;
  bool failWrites = false;
  final persisted = Completer<void>();

  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() async => value != null;
  @override
  Future<String?> accessToken() async => value;
  @override
  Future<void> removePersistedSession() async => value = null;
  @override
  Future<void> persistSession(String persistSessionString) async {
    if (failWrites) throw StateError('Storage unavailable');
    value = persistSessionString;
    if (!persisted.isCompleted) persisted.complete();
  }
}
