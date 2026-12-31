import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile/main.dart';
import 'package:mobile/repositories/auth_repository.dart';
import 'package:mobile/repositories/recovery_session_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../helpers/recovery_session_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, MemoryAuthStorage> values;
  late RecoverySessionStore store;
  setUp(() {
    values = {};
    store = RecoverySessionStore(
      namespace: 'test',
      storageForKey: (key) => values.putIfAbsent(key, MemoryAuthStorage.new),
    );
  });

  test('disposeは開始済み書込みを待ち、終了後の書込みを拒否する', () async {
    final delegate = _ControlledStorage()..pauseWrite = Completer<void>();
    final session = recoverySessionFixture(sessionId: 'normal');
    final storage = RecoveryAwareLocalStorage(
      delegate: delegate,
      recoveryStore: store,
      authStates: () =>
          Stream.value(AuthState(AuthChangeEvent.signedIn, session)),
    );
    await storage.initialize();
    final saving = storage.persistSession(jsonEncode(session.toJson()));
    await delegate.writeStarted.future;
    var disposed = false;
    final disposing = storage.dispose().then((_) => disposed = true);
    await Future<void>.delayed(Duration.zero);
    expect(disposed, isFalse);
    final disposingAgain = storage.dispose();
    await expectLater(
        storage.persistSession(jsonEncode(session.toJson())), throwsStateError);
    delegate.pauseWrite!.complete();
    await saving;
    await disposing;
    await disposingAgain;
    // 再初期化は旧書込みの終了後だけ開始し、後から旧値に戻らない。
    final replacement = recoverySessionFixture(sessionId: 'replacement');
    await delegate.persistSession(jsonEncode(replacement.toJson()));
    await Future<void>.delayed(Duration.zero);
    expect(delegate.value, jsonEncode(replacement.toJson()));
  });

  test('実SDKの部分初期化失敗後に購読を破棄して再初期化できる', () async {
    var subscriptions = 0;
    var cancellations = 0;
    RecoveryAwareLocalStorage makeStorage(LocalStorage delegate) =>
        RecoveryAwareLocalStorage(
          delegate: delegate,
          recoveryStore: store,
          authStates: () {
            final stream = StreamController<AuthState>();
            StreamSubscription<AuthState>? subscription;
            stream.onListen = () {
              subscriptions++;
              subscription = Supabase.instance.client.auth.onAuthStateChange
                  .listen(stream.add, onError: stream.addError);
            };
            stream.onCancel = () async {
              cancellations++;
              await subscription?.cancel();
            };
            return stream.stream;
          },
        );
    Future<void> initialize(LocalStorage storage) async {
      await Supabase.initialize(
        url: 'http://localhost:54321',
        publishableKey: 'test-key',
        debug: false,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
        authOptions: FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: storage,
          pkceAsyncStorage: _MemoryPkceStorage(),
        ),
      );
    }

    final failedStorage = makeStorage(_FailingInitializationStorage());
    await expectLater(initialize(failedStorage), throwsStateError);
    // SDKのフラグだけでは成功と判定できないことも確認する。
    expect(Supabase.instance.isInitialized, isTrue);
    await disposeFailedAuthStartup(failedStorage);
    expect(cancellations, 1);

    final nextStorage = makeStorage(MemoryAuthStorage());
    addTearDown(() => disposeFailedAuthStartup(nextStorage));
    await initialize(nextStorage);
    expect(Supabase.instance.isInitialized, isTrue);
    expect(await Supabase.instance.client.auth.onAuthStateChange.first,
        isA<AuthState>());
    expect(subscriptions - cancellations, 1);
  });

  test('実SDKのPKCE復旧とセッション再読込みでも復旧マーカーを維持する', () async {
    final session = recoverySessionFixture();
    final persisted = MemoryAuthStorage();
    final pkce = _MemoryPkceStorage();
    RecoveryAwareLocalStorage makeStorage() => RecoveryAwareLocalStorage(
          delegate: persisted,
          recoveryStore: store,
          authStates: () => Supabase.instance.client.auth.onAuthStateChange,
        );
    Future<void> initialize(RecoveryAwareLocalStorage storage) async {
      await Supabase.initialize(
        url: 'http://localhost:54321',
        publishableKey: 'test-key',
        debug: false,
        httpClient: MockClient((request) async => http.Response(
              jsonEncode(
                  request.url.path.endsWith('/token') ? session.toJson() : {}),
              200,
              headers: {'content-type': 'application/json'},
            )),
        authOptions: FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: storage,
          pkceAsyncStorage: pkce,
        ),
      );
    }

    final firstStorage = makeStorage();
    await initialize(firstStorage);
    addTearDown(() async {
      await Supabase.instance.dispose();
      await firstStorage.dispose();
    });
    final auth = Supabase.instance.client.auth;
    await auth.resetPasswordForEmail('test@example.com',
        redirectTo: 'http://localhost/reset-password');
    await auth.exchangeCodeForSession('fixture-code');
    final currentSession = auth.currentSession;
    expect(currentSession, isNotNull);
    // SDKの保存完了そのものを待ち、イベントループの固定待機に依存しない。
    await persisted.persisted.future.timeout(const Duration(seconds: 10));
    expect(persisted.value, isNotNull);
    expect(await store.contains(currentSession), isTrue);
    await Supabase.instance.dispose();
    await firstStorage.dispose();

    final reloadedStorage = makeStorage();
    await initialize(reloadedStorage);
    addTearDown(reloadedStorage.dispose);
    final repository = SupabaseAuthRepository(recoveryStore: store);
    expect(repository.activeSessionId, 'recovery-session');
    expect(await repository.hasPendingPasswordRecovery(), isTrue);
    final event = await Supabase.instance.client.auth.onAuthStateChange.first;
    expect(event.event, isNot(AuthChangeEvent.passwordRecovery));
  });

  test('復旧マーカーはトークンを含まずセッションとユーザーに対応する', () async {
    final session = recoverySessionFixture();
    await store.mark(session);
    expect(await store.contains(session), isTrue);
    expect(await store.contains(recoverySessionFixture(issuedAt: 2)), isTrue);
    expect(await store.contains(recoverySessionFixture(sessionId: 'normal')),
        isFalse);
    expect(
        await store.contains(recoverySessionFixture(userId: 'other')), isFalse);
    expect(values.values.where((value) => value.value != null).single.value,
        'true');
    expect(values.keys.join(), isNot(contains(session.accessToken)));
    expect(values.keys.join(), isNot(contains(session.refreshToken!)));
  });

  test('旧版で保存した復旧セッションも認証方式から抑止用マーカーへ移行する', () async {
    final session = recoverySessionFixture(hasRecoveryMethod: true);
    expect(values, isEmpty);
    expect(await store.contains(session), isTrue);
    expect(await store.contains(recoverySessionFixture()), isTrue);
    expect(await store.contains(recoverySessionFixture(sessionId: 'normal')),
        isFalse);
    expect(values.values.where((value) => value.value != null).single.value,
        'true');
  });

  test('保存済みマーカーは別インスタンスでも読み取れ、権限情報は保存しない', () async {
    final session = recoverySessionFixture();
    await store.mark(session);
    final reloaded = RecoverySessionStore(
      namespace: 'test',
      storageForKey: (key) => values.putIfAbsent(key, MemoryAuthStorage.new),
    );
    expect(await reloaded.contains(session), isTrue);
    expect(await reloaded.contains(null), isFalse);
  });

  test('SDKのセッション保存より先に復旧マーカーを保存する', () async {
    final session = recoverySessionFixture();
    final delegate = MemoryAuthStorage();
    final storage = RecoveryAwareLocalStorage(
      delegate: delegate,
      recoveryStore: store,
      authStates: () =>
          Stream.value(AuthState(AuthChangeEvent.passwordRecovery, session)),
    );
    await storage.initialize();
    addTearDown(storage.dispose);
    await storage.persistSession(jsonEncode(session.toJson()));
    expect(await store.contains(session), isTrue);
    expect(delegate.value, jsonEncode(session.toJson()));
    await storage.removePersistedSession();
    // 古いタブの遅延イベントでも復旧セッションを通常扱いへ戻さないため残す。
    expect(await store.contains(session), isTrue);
    expect(delegate.value, isNull);
  });

  test('マーカーの保存失敗時は復旧セッション本体を保存しない', () async {
    final session = recoverySessionFixture();
    final delegate = MemoryAuthStorage();
    final failingStore = RecoverySessionStore(
      namespace: 'test',
      storageForKey: (_) => MemoryAuthStorage()..failWrites = true,
    );
    final storage = RecoveryAwareLocalStorage(
      delegate: delegate,
      recoveryStore: failingStore,
      authStates: () =>
          Stream.value(AuthState(AuthChangeEvent.passwordRecovery, session)),
    );
    await storage.initialize();
    addTearDown(storage.dispose);
    await expectLater(
        storage.persistSession(jsonEncode(session.toJson())), throwsStateError);
    expect(delegate.value, isNull);
  });

  test('通常ログインのSDK保存に復旧マーカーを追加しない', () async {
    final session = recoverySessionFixture(sessionId: 'normal');
    final storage = RecoveryAwareLocalStorage(
      delegate: MemoryAuthStorage(),
      recoveryStore: store,
      authStates: () =>
          Stream.value(AuthState(AuthChangeEvent.signedIn, session)),
    );
    await storage.initialize();
    addTearDown(storage.dispose);
    await storage.persistSession(jsonEncode(session.toJson()));
    expect(await store.contains(session), isFalse);
  });

  test('復旧保存が保留中にログアウトしても削除後に古いセッションが復活しない', () async {
    final state = Completer<AuthState>();
    final session = recoverySessionFixture();
    final delegate = MemoryAuthStorage();
    final storage = RecoveryAwareLocalStorage(
      delegate: delegate,
      recoveryStore: store,
      authStates: () => Stream.fromFuture(state.future),
    );
    await storage.initialize();
    addTearDown(storage.dispose);
    final saving = storage.persistSession(jsonEncode(session.toJson()));
    final removing = storage.removePersistedSession();
    state.complete(AuthState(AuthChangeEvent.passwordRecovery, session));
    await saving;
    await removing;
    expect(delegate.value, isNull);
    expect(await store.contains(session), isTrue);
  });

  test('復旧直後の別イベントで最新値が変わっても保存イベントを取り違えない', () async {
    final recovery = recoverySessionFixture();
    final normal = recoverySessionFixture(sessionId: 'normal');
    final events = StreamController<AuthState>.broadcast();
    addTearDown(events.close);
    final storage = RecoveryAwareLocalStorage(
      delegate: MemoryAuthStorage(),
      recoveryStore: store,
      authStates: () => events.stream,
    );
    await storage.initialize();
    addTearDown(storage.dispose);
    // SDK側と同様、イベント通知直後に非同期の保存が連続する状態を再現する。
    events.add(AuthState(AuthChangeEvent.passwordRecovery, recovery));
    final first = storage.persistSession(jsonEncode(recovery.toJson()));
    events.add(AuthState(AuthChangeEvent.signedIn, normal));
    final second = storage.persistSession(jsonEncode(normal.toJson()));
    await Future.wait([first, second]);
    expect(await store.contains(recovery), isTrue);
    expect(await store.contains(normal), isFalse);
  });

  test('保存先の確認失敗は通常ログインとして扱わない', () async {
    final failingStore = RecoverySessionStore(
      namespace: 'test',
      storageForKey: (_) => throw StateError('Unavailable'),
    );
    expect(await failingStore.contains(recoverySessionFixture()), isTrue);
  });

  test('Locks非対応でも通常ログインの保存と削除は復旧マーカーなしで完了する', () async {
    final session = recoverySessionFixture(sessionId: 'normal');
    final persisted = MemoryAuthStorage();
    final storage = RecoveryAwareLocalStorage(
      delegate: persisted,
      recoveryStore: store,
      authStates: () =>
          Stream.value(AuthState(AuthChangeEvent.signedIn, session)),
      lockOperation: (_, __) async => false,
    );
    await storage.initialize();
    addTearDown(storage.dispose);
    await storage.persistSession(jsonEncode(session.toJson()));
    expect(persisted.value, isNotNull);
    expect(await store.contains(session), isFalse);
    await storage.removePersistedSession();
    expect(persisted.value, isNull);
    expect(await store.contains(session), isFalse);
  });

  test('Locks非対応では復旧セッションを保存・削除成功にしない', () async {
    final session = recoverySessionFixture();
    final persisted = MemoryAuthStorage();
    final storage = RecoveryAwareLocalStorage(
      delegate: persisted,
      recoveryStore: store,
      authStates: () =>
          Stream.value(AuthState(AuthChangeEvent.passwordRecovery, session)),
      lockOperation: (_, __) async => false,
    );
    await storage.initialize();
    addTearDown(storage.dispose);
    await expectLater(
      storage.persistSession(jsonEncode(session.toJson())),
      throwsStateError,
    );
    expect(persisted.value, isNull);
    expect(
      await storage.removeSession(
          userId: session.user.id, sessionId: 'recovery-session'),
      isFalse,
    );
  });

  for (final status in [204, 503]) {
    test('復旧セッション終了はHTTP$statusでもローカル破棄を確認する', () async {
      final requests = <http.Request>[];
      final client = SupabaseClient(
        'http://localhost:54321',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
              status == 204 ? '' : '{"msg":"unavailable"}', status,
              headers: {'content-type': 'application/json'});
        }),
      );
      addTearDown(client.dispose);
      final session = recoverySessionFixture();
      await client.auth.setInitialSession(jsonEncode(session.toJson()));
      final persisted = MemoryAuthStorage()
        ..value = jsonEncode(session.toJson());
      final storage = RecoveryAwareLocalStorage(
        delegate: persisted,
        recoveryStore: store,
        authStates: () => client.auth.onAuthStateChange,
      );
      await storage.initialize();
      addTearDown(storage.dispose);
      final repository = SupabaseAuthRepository(
          client: client, recoveryStore: store, sessionStorage: storage);
      expect(
          await repository.endPasswordRecovery(
              userId: session.user.id, sessionId: 'recovery-session'),
          isTrue);
      expect(repository.hasActiveSession, isFalse);
      expect(persisted.value, isNull);
      expect(requests.single.url.path, '/auth/v1/logout');
    });
  }

  test('同じユーザーの別セッションや別ユーザーのセッションは破棄しない', () async {
    final requests = <http.Request>[];
    final client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('', 204);
      }),
    );
    addTearDown(client.dispose);
    final persisted = MemoryAuthStorage();
    final storage = RecoveryAwareLocalStorage(
      delegate: persisted,
      recoveryStore: store,
      authStates: () => client.auth.onAuthStateChange,
    );
    await storage.initialize();
    addTearDown(storage.dispose);
    final repository = SupabaseAuthRepository(
        client: client, recoveryStore: store, sessionStorage: storage);
    for (final userId in ['recovery-user', 'other-user']) {
      final saved = jsonEncode(
          recoverySessionFixture(userId: userId, sessionId: 'normal-session')
              .toJson());
      persisted.value = saved;
      await client.auth.setInitialSession(saved);
      expect(
          await repository.endPasswordRecovery(
              userId: 'recovery-user', sessionId: 'recovery-session'),
          isTrue);
      expect(repository.activeSessionId, 'normal-session');
      expect(repository.activeUserId, userId);
      expect(persisted.value, saved);
    }
    expect(requests, isEmpty);
  });

  test('永続領域の削除失敗は復旧終了にせず、メモリ消失後も再試行できる', () async {
    final client = SupabaseClient('http://localhost:54321', 'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((_) async => http.Response('', 204)));
    addTearDown(client.dispose);
    final session = recoverySessionFixture();
    await client.auth.setInitialSession(jsonEncode(session.toJson()));
    final persisted = _ControlledStorage()
      ..value = jsonEncode(session.toJson())
      ..failRemove = true;
    final storage = RecoveryAwareLocalStorage(
        delegate: persisted,
        recoveryStore: store,
        authStates: () => client.auth.onAuthStateChange);
    await storage.initialize();
    addTearDown(storage.dispose);
    final repository = SupabaseAuthRepository(
        client: client, recoveryStore: store, sessionStorage: storage);
    Future<bool> end() => repository.endPasswordRecovery(
        userId: session.user.id, sessionId: 'recovery-session');
    expect(await end(), isFalse);
    expect(client.auth.currentSession, isNull);
    expect(persisted.value, isNotNull);
    expect(await store.contains(Session.fromJson(jsonDecode(persisted.value!))),
        isTrue);
    persisted.failRemove = false;
    expect(await end(), isTrue);
    expect(persisted.value, isNull);
  });

  test('削除待ちの再読み込みは復旧扱いで、別セッションの保存は削除後に維持する', () async {
    final old = recoverySessionFixture();
    final next = recoverySessionFixture(userId: 'other', sessionId: 'normal');
    final persisted = _ControlledStorage()
      ..value = jsonEncode(old.toJson())
      ..pauseRemove = Completer<void>();
    final events = StreamController<AuthState>.broadcast();
    addTearDown(events.close);
    final storage = RecoveryAwareLocalStorage(
        delegate: persisted,
        recoveryStore: store,
        authStates: () => events.stream);
    await storage.initialize();
    addTearDown(storage.dispose);
    var finished = false;
    final removing = storage
        .removeSession(userId: old.user.id, sessionId: 'recovery-session')
        .then((value) {
      finished = true;
      return value;
    });
    await persisted.removeStarted.future;
    expect(finished, isFalse);
    final reloaded = RecoverySessionStore(
        namespace: 'test',
        storageForKey: (key) => values.putIfAbsent(key, MemoryAuthStorage.new));
    expect(
        await reloaded.contains(Session.fromJson(jsonDecode(persisted.value!))),
        isTrue);
    events.add(AuthState(AuthChangeEvent.signedIn, next));
    final saving = storage.persistSession(jsonEncode(next.toJson()));
    persisted.pauseRemove!.complete();
    expect(await removing, isTrue);
    await saving;
    expect(persisted.value, jsonEncode(next.toJson()));
    expect(await store.contains(next), isFalse);
    // 終了した復旧セッションの遅延イベントでも新しい保存値を上書きしない。
    events.add(AuthState(AuthChangeEvent.tokenRefreshed, old));
    await storage.persistSession(jsonEncode(old.toJson()));
    expect(persisted.value, jsonEncode(next.toJson()));
  });

  test('削除未完了はタイムアウトで失敗し、完了後に再試行できる', () async {
    final old = recoverySessionFixture();
    final persisted = _ControlledStorage()
      ..value = jsonEncode(old.toJson())
      ..pauseRemove = Completer<void>();
    final storage = RecoveryAwareLocalStorage(
        delegate: persisted,
        recoveryStore: store,
        authStates: () => const Stream.empty(),
        operationTimeout: const Duration(milliseconds: 20));
    await storage.initialize();
    addTearDown(storage.dispose);
    await expectLater(
        storage.removeSession(
            userId: old.user.id, sessionId: 'recovery-session'),
        throwsA(isA<TimeoutException>()));
    expect(persisted.value, isNotNull);
    persisted.pauseRemove!.complete();
    expect(
        await storage.removeSession(
            userId: old.user.id, sessionId: 'recovery-session'),
        isTrue);
  });

  test('disposeはイベント待ちを解除し、書込み失敗後も重複呼出しで停止しない', () async {
    final storage = RecoveryAwareLocalStorage(
        delegate: MemoryAuthStorage()..failWrites = true,
        recoveryStore: store,
        authStates: () => const Stream.empty());
    await storage.initialize();
    final saving =
        storage.persistSession(jsonEncode(recoverySessionFixture().toJson()));
    await Future.wait([storage.dispose(), storage.dispose()]);
    await saving;
  });

  test('disposeの待機が期限を超えたら再初期化せず、書込み完了後だけ終了する', () async {
    final session = recoverySessionFixture(sessionId: 'normal');
    final persisted = _ControlledStorage()..pauseWrite = Completer<void>();
    final storage = RecoveryAwareLocalStorage(
        delegate: persisted,
        recoveryStore: store,
        authStates: () =>
            Stream.value(AuthState(AuthChangeEvent.signedIn, session)),
        operationTimeout: const Duration(milliseconds: 20));
    await storage.initialize();
    final saving = storage.persistSession(jsonEncode(session.toJson()));
    await persisted.writeStarted.future;
    await expectLater(storage.dispose(), throwsA(isA<TimeoutException>()));
    persisted.pauseWrite!.complete();
    await saving;
    await storage.dispose();
  });
}

class _FailingInitializationStorage extends MemoryAuthStorage {
  @override
  Future<void> initialize() async => throw StateError('初期化失敗');
}

class _ControlledStorage extends MemoryAuthStorage {
  Completer<void>? pauseWrite;
  Completer<void>? pauseRemove;
  bool failRemove = false;
  final writeStarted = Completer<void>();
  final removeStarted = Completer<void>();
  @override
  Future<void> persistSession(String value) async {
    if (!writeStarted.isCompleted) writeStarted.complete();
    await pauseWrite?.future;
    await super.persistSession(value);
  }

  @override
  Future<void> removePersistedSession() async {
    if (!removeStarted.isCompleted) removeStarted.complete();
    await pauseRemove?.future;
    if (failRemove) throw StateError('削除失敗');
    await super.removePersistedSession();
  }
}

class _MemoryPkceStorage extends GotrueAsyncStorage {
  final _values = <String, String>{};
  @override
  Future<String?> getItem({required String key}) async => _values[key];
  @override
  Future<void> setItem({required String key, required String value}) async {
    _values[key] = value;
  }

  @override
  Future<void> removeItem({required String key}) async {
    _values.remove(key);
  }
}
