import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/supabase_constants.dart';
import 'recovery_session_storage.dart';

/// Supabase Authへの通信を担当するRepository。
abstract class AuthRepository {
  bool get hasActiveSession;

  bool get isActiveSessionExpired;

  String? get activeUserId;

  String? get activeSessionId;

  Future<bool> hasPendingPasswordRecovery();

  Future<bool> endPasswordRecovery(
      {required String userId, required String sessionId});

  Stream<AuthSessionChange> get authSessionChanges;

  Future<bool> refreshExpiredSession();

  Future<AuthSignUpResponse> signUp({
    required String displayName,
    required String email,
    required String password,
  });

  Future<AuthSignInResponse> signIn({
    required String email,
    required String password,
  });

  Future<void> signOut();

  Future<void> resetPasswordForEmail({
    required String email,
    required String redirectTo,
  });

  Future<void> updatePassword({required String password});
}

enum AuthSessionChangeType { passwordRecovery, signedOut, other }

/// Supabase固有のAuthStateを画面・Routerへ漏らさず通知するための値。
class AuthSessionChange {
  final AuthSessionChangeType type;
  final String? userId;
  final bool hasSession;
  final String? sessionId;
  final bool isPersistedRecovery;
  final bool isEmailConfirmed;
  final bool isSessionExpired;

  const AuthSessionChange({
    required this.type,
    required this.userId,
    required this.hasSession,
    this.sessionId,
    this.isPersistedRecovery = false,
    this.isEmailConfirmed = true,
    this.isSessionExpired = false,
  });

  bool get isPasswordRecovery =>
      type == AuthSessionChangeType.passwordRecovery &&
      hasSession &&
      userId != null;

  bool get isAuthenticated =>
      !isPasswordRecovery &&
      hasSession &&
      isEmailConfirmed &&
      !isSessionExpired &&
      userId != null;
}

/// 登録後のユーザーとセッション発行有無だけを上位層へ公開する。
class AuthSignUpResponse {
  final String userId;
  final bool hasSession;

  const AuthSignUpResponse({
    required this.userId,
    required this.hasSession,
  });
}

/// ログイン後にUIから必要となる識別子とセッション状態だけを上位層へ公開する。
class AuthSignInResponse {
  final String userId;
  final bool hasSession;

  const AuthSignInResponse({
    required this.userId,
    required this.hasSession,
  });
}

class SupabaseAuthRepository implements AuthRepository {
  final SupabaseClient? _client;
  final RecoverySessionStore recoveryStore;
  final RecoveryAwareLocalStorage? sessionStorage;
  Future<bool>? _expiredRefreshInFlight;

  SupabaseAuthRepository(
      {SupabaseClient? client,
      RecoverySessionStore? recoveryStore,
      this.sessionStorage})
      : _client = client,
        recoveryStore = recoveryStore ??
            RecoverySessionStore(namespace: SupabaseConstants.apiUrl);

  SupabaseClient get client => _client ?? Supabase.instance.client;

  @override
  bool get hasActiveSession {
    final session = client.auth.currentSession;
    return session != null && !session.isExpired;
  }

  @override
  bool get isActiveSessionExpired {
    final session = client.auth.currentSession;
    return session != null && session.isExpired;
  }

  @override
  String? get activeUserId => client.auth.currentSession?.user.id;

  @override
  String? get activeSessionId => authSessionId(client.auth.currentSession);

  @override
  Future<bool> hasPendingPasswordRecovery() =>
      recoveryStore.contains(client.auth.currentSession);

  @override
  Future<bool> endPasswordRecovery(
      {required String userId, required String sessionId}) async {
    bool matches() => activeUserId == userId && activeSessionId == sessionId;
    final storage = sessionStorage;
    if (storage == null) return false;
    try {
      // 別セッションに切り替わっていたらSDKのsignOutを呼ばない。
      if (matches()) await signOut();
    } catch (_) {
      // SDKは保存先の削除失敗を伝えないため、下で別途確認する。
    }
    try {
      final removed =
          await storage.removeSession(userId: userId, sessionId: sessionId);
      return removed && !matches();
    } catch (_) {
      // メモリから消えていても、保存先の削除失敗は再試行が必要。
      return false;
    }
  }

  @override
  Stream<AuthSessionChange> get authSessionChanges =>
      client.auth.onAuthStateChange.asyncExpand((state) async* {
        var session = state.session;
        final isRecovery = state.event == AuthChangeEvent.passwordRecovery;
        if (!isRecovery && session?.isExpired == true) {
          yield AuthSessionChange(
            type: AuthSessionChangeType.other,
            userId: session?.user.id,
            hasSession: true,
            sessionId: authSessionId(session),
            isPersistedRecovery: await recoveryStore.contains(session),
            isEmailConfirmed: session?.user.emailConfirmedAt != null,
            isSessionExpired: true,
          );
          try {
            if (await refreshExpiredSession()) {
              session = client.auth.currentSession;
            }
          } on AuthException {
            // 更新失敗時はSDKのsignedOutイベントへ認証境界の復旧を委ねる。
          }
        }
        var verified = isRecovery;
        if (isRecovery && session != null) {
          try {
            await recoveryStore.mark(session);
          } catch (_) {
            // 保存失敗を通常の通信エラーとして扱わず、更新不可の復旧状態を通知する。
            verified = false;
          }
        }
        yield AuthSessionChange(
          type: switch (state.event) {
            AuthChangeEvent.passwordRecovery => verified
                ? AuthSessionChangeType.passwordRecovery
                : AuthSessionChangeType.other,
            AuthChangeEvent.signedOut => AuthSessionChangeType.signedOut,
            _ => AuthSessionChangeType.other,
          },
          userId: session?.user.id,
          hasSession: session != null,
          sessionId: authSessionId(session),
          isPersistedRecovery: session != null &&
              (isRecovery || await recoveryStore.contains(session)),
          isEmailConfirmed: session?.user.emailConfirmedAt != null,
          isSessionExpired: session?.isExpired == true,
        );
      });

  @override
  Future<bool> refreshExpiredSession() {
    final session = client.auth.currentSession;
    if (session == null) return Future.value(false);
    if (!session.isExpired) return Future.value(true);
    final inFlight = _expiredRefreshInFlight;
    if (inFlight != null) return inFlight;

    late final Future<bool> refresh;
    refresh = _refreshExpiredSession().whenComplete(() {
      if (identical(_expiredRefreshInFlight, refresh)) {
        _expiredRefreshInFlight = null;
      }
    });
    _expiredRefreshInFlight = refresh;
    return refresh;
  }

  Future<bool> _refreshExpiredSession() async {
    final refreshed = await client.auth.refreshSession();
    return refreshed.session != null && !refreshed.session!.isExpired;
  }

  @override
  Future<AuthSignUpResponse> signUp({
    required String displayName,
    required String email,
    required String password,
  }) async {
    final response = await client.auth.signUp(
      email: email,
      password: password,
      data: {'user_name': displayName},
    );
    final user = response.user;
    if (user == null) {
      throw const AuthException('Sign up completed without a user.');
    }

    return AuthSignUpResponse(
      userId: user.id,
      hasSession: response.session != null,
    );
  }

  @override
  Future<AuthSignInResponse> signIn({
    required String email,
    required String password,
  }) async {
    late final AuthResponse response;
    try {
      response = await client.auth.signInWithPassword(
        email: email,
        password: password,
      );
    } on AuthException {
      rethrow;
    } catch (_) {
      // SDKが解釈できない応答でも、途中で保存されたセッションを残さない。
      if (hasActiveSession) {
        await _discardRejectedSession();
      }
      throw const AuthException(
        'Sign in returned an invalid response.',
        code: 'invalid_auth_response',
      );
    }
    final user = response.user;
    final session = response.session;
    // セッションだけが保存された異常応答では、認証失敗後に状態を残さない。
    if (user == null || session == null) {
      if (session != null || hasActiveSession) {
        await _discardRejectedSession();
      }
      throw const AuthException(
        'Sign in completed without a user or session.',
        code: 'invalid_auth_response',
      );
    }
    if (user.emailConfirmedAt == null) {
      // API設定差異で発行された未確認セッションを端末に残さず、ログインを拒否する。
      await _discardRejectedSession();
      throw const AuthException(
        'Email is not confirmed.',
        code: 'email_not_confirmed',
      );
    }

    return AuthSignInResponse(userId: user.id, hasSession: true);
  }

  @override
  Future<void> signOut() {
    // gotrue 2.25.0の既定値を明示し、この端末のセッションだけを破棄する。
    return client.auth.signOut(scope: SignOutScope.local);
  }

  @override
  Future<void> resetPasswordForEmail({
    required String email,
    required String redirectTo,
  }) {
    return client.auth.resetPasswordForEmail(
      email,
      redirectTo: redirectTo,
    );
  }

  @override
  Future<void> updatePassword({required String password}) async {
    // 復旧リンクで作成されたセッションを使い、Authのユーザー情報だけを更新する。
    await client.auth.updateUser(UserAttributes(password: password));
  }

  Future<void> _discardRejectedSession() async {
    try {
      await client.auth.signOut(scope: SignOutScope.local);
    } catch (_) {
      // SDKは通信前にローカルセッションを消すため、通信失敗時も実状態を確認する。
    }
    if (client.auth.currentSession != null) {
      // 破棄を確認できない場合はメール未確認より重い異常とし、必ず成功経路を止める。
      throw const AuthException(
        'Failed to clear a rejected authentication session.',
        code: 'session_cleanup_failed',
      );
    }
  }
}
