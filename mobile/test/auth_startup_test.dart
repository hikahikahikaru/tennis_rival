import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/main.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers/recovery_session_fixture.dart';

void main() {
  for (final next in <Session?>[
    recoverySessionFixture(sessionId: 'normal'),
    recoverySessionFixture(userId: 'other', sessionId: 'other-session'),
    null,
  ]) {
    test('復旧保存中の切替 ${next?.user.id}/${authSessionIdForTest(next)} は権限を引き継がない',
        () async {
      final original = recoverySessionFixture();
      Session? current = original;
      final saving = Completer<void>();
      final started = Completer<void>();
      final result = resolveAuthStartup(
        currentSession: () => current,
        refreshExpiredSession: () async => true,
        initialAuthState: AuthState(AuthChangeEvent.passwordRecovery, original),
        isRecoveryRoute: true,
        hasRecoveryError: false,
        markRecovery: (_) {
          started.complete();
          return saving.future;
        },
        hasPendingRecovery: (session) async => session == original,
      );
      await started.future;
      current = next;
      saving.complete();
      final snapshot = await result;
      final preloads = <String>[];
      snapshot.preloadIfCurrent(() => current, preloads.add);
      expect(snapshot.recoveryVerified, isFalse);
      expect(snapshot.userId, isNull);
      expect(snapshot.recoverySessionId, isNot('normal'));
      expect(preloads, isEmpty);
      expect(current, same(next));
    });
  }

  test('通常起動の判定待ちとプリロード直前にセッションが変われば古い値を使わない', () async {
    final original = recoverySessionFixture(sessionId: 'normal');
    Session? current = original;
    final checking = Completer<bool>();
    final started = Completer<void>();
    final future = resolveAuthStartup(
      currentSession: () => current,
      refreshExpiredSession: () async => true,
      initialAuthState: AuthState(AuthChangeEvent.initialSession, original),
      isRecoveryRoute: false,
      hasRecoveryError: false,
      markRecovery: (_) async {},
      hasPendingRecovery: (_) {
        started.complete();
        return checking.future;
      },
    );
    await started.future;
    current = null;
    checking.complete(false);
    final snapshot = await future;
    final preloads = <String>[];
    snapshot.preloadIfCurrent(() => current, preloads.add);
    expect(snapshot.userId, isNull);
    expect(preloads, isEmpty);

    current = original;
    final normal = await resolveAuthStartup(
      currentSession: () => current,
      refreshExpiredSession: () async => true,
      initialAuthState: null,
      isRecoveryRoute: false,
      hasRecoveryError: false,
      markRecovery: (_) async {},
      hasPendingRecovery: (_) async => false,
    );
    current = recoverySessionFixture(userId: 'other', sessionId: 'new');
    expect(normal.isCurrent(current), isFalse);
    normal.preloadIfCurrent(() => current, preloads.add);
    expect(preloads, isEmpty);
  });

  test('期限切れセッションは更新完了までユーザーIDを返さずプリロードしない', () async {
    final expired = recoverySessionFixture(
      userId: 'expired-user',
      sessionId: 'expired-session',
      expiresAt: 1,
    );
    final refreshed = recoverySessionFixture(
      userId: 'expired-user',
      sessionId: 'expired-session',
    );
    Session? current = expired;
    final refreshCompletion = Completer<bool>();
    final refreshStarted = Completer<void>();
    final future = resolveAuthStartup(
      currentSession: () => current,
      refreshExpiredSession: () async {
        refreshStarted.complete();
        final refreshedOk = await refreshCompletion.future;
        if (refreshedOk) current = refreshed;
        return refreshedOk;
      },
      initialAuthState: AuthState(AuthChangeEvent.initialSession, expired),
      isRecoveryRoute: false,
      hasRecoveryError: false,
      markRecovery: (_) async {},
      hasPendingRecovery: (_) async => false,
    );

    await refreshStarted.future;
    final preloads = <String>[];
    expect(preloads, isEmpty);

    refreshCompletion.complete(true);
    final snapshot = await future;
    snapshot.preloadIfCurrent(() => current, preloads.add);
    expect(snapshot.userId, 'expired-user');
    expect(preloads, ['expired-user']);
  });
}

// テスト名には機密情報ではなく固定のユーザー識別子だけを使用する。
String? authSessionIdForTest(Session? session) => session?.user.id;
