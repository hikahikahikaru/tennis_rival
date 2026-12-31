@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/repositories/recovery_session_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../helpers/recovery_session_fixture.dart';

@JS('window')
external JSObject get _window;

void main() {
  test('Chromeの共有保存先で削除と別タブ相当の新規保存を直列化する', () async {
    final namespace =
        'recovery-lock-test-${DateTime.now().microsecondsSinceEpoch}';
    final keys = <String>{namespace};
    final store = RecoverySessionStore(
        namespace: namespace,
        storageForKey: (key) {
          keys.add(key);
          return SharedPreferencesLocalStorage(persistSessionKey: key);
        });
    final old = recoverySessionFixture();
    final next = recoverySessionFixture(userId: 'other', sessionId: 'normal');
    final firstEvents = StreamController<AuthState>.broadcast();
    final secondEvents = StreamController<AuthState>.broadcast();
    final firstDelegate = _PausedRemovalStorage(persistSessionKey: namespace);
    final secondDelegate =
        SharedPreferencesLocalStorage(persistSessionKey: namespace);
    final first = RecoveryAwareLocalStorage(
        delegate: firstDelegate,
        recoveryStore: store,
        authStates: () => firstEvents.stream);
    final second = RecoveryAwareLocalStorage(
        delegate: secondDelegate,
        recoveryStore: store,
        authStates: () => secondEvents.stream);
    await first.initialize();
    await second.initialize();
    addTearDown(() async {
      await first.dispose();
      await second.dispose();
      await firstEvents.close();
      await secondEvents.close();
      for (final key in keys) {
        final storage = SharedPreferencesLocalStorage(persistSessionKey: key);
        await storage.initialize();
        await storage.removePersistedSession();
      }
    });
    firstEvents.add(AuthState(AuthChangeEvent.passwordRecovery, old));
    await first.persistSession(jsonEncode(old.toJson()));
    final removing =
        first.removeSession(userId: old.user.id, sessionId: 'recovery-session');
    await firstDelegate.started.future;
    var saved = false;
    secondEvents.add(AuthState(AuthChangeEvent.signedIn, next));
    final saving = second
        .persistSession(jsonEncode(next.toJson()))
        .then((_) => saved = true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(saved, isFalse);
    firstDelegate.release.complete();
    expect(await removing, isTrue);
    await saving;
    expect(await secondDelegate.accessToken(), jsonEncode(next.toJson()));
    firstEvents.add(AuthState(AuthChangeEvent.tokenRefreshed, old));
    await first.persistSession(jsonEncode(old.toJson()));
    expect(await secondDelegate.accessToken(), jsonEncode(next.toJson()));
    // 既に別セッションなら削除せず、正常ログイン情報を維持する。
    expect(
        await first.removeSession(
            userId: old.user.id, sessionId: 'recovery-session'),
        isTrue);
    expect(await secondDelegate.accessToken(), jsonEncode(next.toJson()));
  });

  test('Chromeの永続領域で復旧識別子を共有し新しいインスタンスでも検出する', () async {
    final namespace = 'recovery-test-${DateTime.now().microsecondsSinceEpoch}';
    final keys = <String>{};
    LocalStorage storageForKey(String key) {
      keys.add(key);
      return SharedPreferencesLocalStorage(persistSessionKey: key);
    }

    addTearDown(() async {
      for (final key in keys) {
        final storage = storageForKey(key);
        await storage.initialize();
        await storage.removePersistedSession();
      }
    });
    final session = recoverySessionFixture();
    final store = RecoverySessionStore(
        namespace: namespace, storageForKey: storageForKey);
    await store.mark(session);

    // 再読み込み・別URL起動と同じく、メモリ状態を共有しない読取側を作る。
    final reloaded = RecoverySessionStore(
        namespace: namespace, storageForKey: storageForKey);
    expect(await reloaded.contains(session), isTrue);
    expect(
        await reloaded
            .contains(recoverySessionFixture(sessionId: 'normal-session')),
        isFalse);

    // 別の同一オリジン閲覧コンテキストからも同じマーカーが見える。
    final document = _window.getProperty<JSObject>('document'.toJS);
    final frame =
        document.callMethod<JSObject>('createElement'.toJS, 'iframe'.toJS);
    document
        .getProperty<JSObject>('body'.toJS)
        .callMethod<JSAny?>('appendChild'.toJS, frame);
    addTearDown(() => frame.callMethod<JSAny?>('remove'.toJS));
    final otherWindow = frame.getProperty<JSObject>('contentWindow'.toJS);
    final storage = otherWindow.getProperty<JSObject>('localStorage'.toJS);
    final value =
        storage.callMethod<JSString?>('getItem'.toJS, keys.first.toJS)?.toDart;
    expect(value, 'true');
    expect(value, isNot(contains(session.accessToken)));
  });
}

class _PausedRemovalStorage extends SharedPreferencesLocalStorage {
  _PausedRemovalStorage({required super.persistSessionKey});
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> removePersistedSession() async {
    if (!started.isCompleted) started.complete();
    await release.future;
    await super.removePersistedSession();
  }
}
