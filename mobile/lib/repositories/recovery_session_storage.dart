import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'session_storage_lock_stub.dart'
    if (dart.library.js_interop) 'session_storage_lock_web.dart';

/// トークン自体は保存せず、SDKが発行したセッションの識別子だけを照合する。
String? authSessionId(Session? session) {
  if (session == null) return null;
  try {
    final id = decodeJwt(session.accessToken).payload.claims['session_id'];
    return id is String && id.isNotEmpty ? id : null;
  } catch (_) {
    return null;
  }
}

bool sameAuthSession(Session? left, Session? right) {
  if (left == null || right == null) return left == null && right == null;
  final id = authSessionId(left);
  return id != null &&
      id == authSessionId(right) &&
      left.user.id == right.user.id;
}

/// 復旧マーカーは通常ログインの抑止専用で、更新権限の根拠にはしない。
class RecoverySessionStore {
  final LocalStorage Function(String key) storageForKey;
  final String namespace;

  RecoverySessionStore({
    required this.namespace,
    LocalStorage Function(String key)? storageForKey,
  }) : storageForKey = storageForKey ??
            ((key) => SharedPreferencesLocalStorage(persistSessionKey: key));

  Future<LocalStorage> _storage(Session session) async {
    final id = authSessionId(session);
    if (id == null) throw StateError('Session identity unavailable');
    return _identityStorage(session.user.id, id);
  }

  Future<LocalStorage> _identityStorage(String userId, String sessionId,
      {bool ended = false}) async {
    final storage = storageForKey(
      '$namespace.recovery.${Uri.encodeComponent(userId)}.${Uri.encodeComponent(sessionId)}${ended ? '.ended' : ''}',
    );
    await storage.initialize();
    return storage;
  }

  Future<void> mark(Session session) async {
    final storage = await _storage(session);
    await storage.persistSession('true');
  }

  // 旧タブの遅延保存による復活を防ぐ。終了情報も識別子と真偽値だけを保存する。
  Future<void> markEnded(String userId, String sessionId) async {
    await (await _identityStorage(userId, sessionId, ended: true))
        .persistSession('true');
  }

  Future<bool> isEnded(Session session) async {
    final id = authSessionId(session);
    if (id == null) throw StateError('Session identity unavailable');
    return (await _identityStorage(session.user.id, id, ended: true))
        .hasAccessToken();
  }

  Future<bool> contains(Session? session) async {
    if (session == null) return false;
    try {
      if (await isEnded(session)) return true;
      final methods = decodeJwt(session.accessToken).payload.claims['amr'];
      if (methods is List &&
          methods.any(
              (method) => method is Map && method['method'] == 'recovery')) {
        // 導入前の復旧セッションも抑止する。JWTの参照は権限付与には使用しない。
        await mark(session);
        return true;
      }
      return await (await _storage(session)).hasAccessToken();
    } catch (_) {
      // 保存領域や識別子を確認できなければ通常ログインへ昇格させない。
      return true;
    }
  }
}

/// SDKの保存先を包み、復旧マーカーの保存をセッション保存より先に完了させる。
class RecoveryAwareLocalStorage extends LocalStorage {
  final LocalStorage delegate;
  final RecoverySessionStore recoveryStore;
  final Stream<AuthState> Function() authStates;
  final _states = Queue<AuthState>();
  final _waitingWrites = Queue<Completer<AuthState?>>();
  StreamSubscription<AuthState>? _subscription;
  Future<void> _pendingWrite = Future<void>.value();
  bool _closing = false;
  Future<void>? _draining;
  Session? _lastSession;
  final Duration operationTimeout;
  final Future<bool> Function(String, Future<void> Function()) lockOperation;
  final bool _customLockOperation;

  RecoveryAwareLocalStorage({
    required this.delegate,
    required this.recoveryStore,
    required this.authStates,
    this.operationTimeout = const Duration(seconds: 10),
    Future<bool> Function(String, Future<void> Function())? lockOperation,
  })  : lockOperation = lockOperation ?? withSessionStorageLock,
        _customLockOperation = lockOperation != null;

  @override
  Future<void> initialize() async {
    if (_closing) throw StateError('Session storage disposed');
    // supabase_flutter 2.15.4は各session付きイベントにつき一度保存を呼ぶ。
    // 初期復元・PKCE処理より前に購読し、最新値ではなく同じ順番のイベントを対応付ける。
    _subscription = authStates().listen((state) {
      if (state.session == null) return;
      if (_waitingWrites.isEmpty) {
        _states.add(state);
      } else {
        _waitingWrites.removeFirst().complete(state);
      }
    }, onError: (Object _, StackTrace __) {
      while (_waitingWrites.isNotEmpty) {
        _waitingWrites.removeFirst().complete(null);
      }
    });
    await delegate.initialize();
    // 再起動時にもSDKが復元した保存セッションを削除対象として追跡する。
    final persisted = await delegate.accessToken();
    if (persisted != null) {
      _lastSession =
          Session.fromJson(jsonDecode(persisted) as Map<String, dynamic>);
    }
  }

  Future<void> dispose() {
    _closing = true;
    _draining ??= _drain();
    // 完了しない保存を成功扱いせず、タイムアウト時はSDK再初期化を止める。
    return _draining!.timeout(operationTimeout);
  }

  Future<void> _drain() async {
    while (_waitingWrites.isNotEmpty) {
      _waitingWrites.removeFirst().complete(null);
    }
    await _subscription?.cancel();
    _states.clear();
    await _pendingWrite;
  }

  @override
  Future<bool> hasAccessToken() => delegate.hasAccessToken();

  @override
  Future<String?> accessToken() => delegate.accessToken();

  @override
  Future<void> removePersistedSession() async {
    final session = _lastSession;
    if (session == null) {
      // セッション情報が既にメモリから失われても、SDKの通常ログアウト削除を止めない。
      await _enqueue(delegate.removePersistedSession);
      return;
    }
    final id = authSessionId(session);
    if (id == null) throw StateError('Session identity unavailable');
    if (await recoveryStore.contains(session)) {
      await removeSession(userId: session.user.id, sessionId: id);
      return;
    }
    await _enqueue(() => _removeMatchingSession(session.user.id, id));
  }

  Future<bool> _locked(Future<void> Function() operation) {
    // SDKの保存キー表現はインスタンスやSDK版で変わり得るため、
    // 同一オリジンのセッション保存全体で共有する名前を使う。
    return lockOperation('session-storage', operation);
  }

  Future<void> _removeMatchingSession(String userId, String sessionId) async {
    bool matches(String? value) {
      if (value == null) return false;
      final session =
          Session.fromJson(jsonDecode(value) as Map<String, dynamic>);
      return session?.user.id == userId && authSessionId(session) == sessionId;
    }

    if (matches(await delegate.accessToken())) {
      await delegate.removePersistedSession();
    }
    if (matches(await delegate.accessToken())) {
      throw StateError('Session storage removal failed');
    }
  }

  /// SDKのメモリ状態に依存せず、保存済みの対象セッションだけを削除・確認する。
  Future<bool> removeSession(
      {required String userId, required String sessionId}) async {
    var removed = false;
    var lockAcquired = false;
    final queued = _enqueue(() async {
      lockAcquired = await _locked(() async {
        await recoveryStore.markEnded(userId, sessionId);
        await _removeMatchingSession(userId, sessionId);
      });
    });
    await queued.timeout(operationTimeout);
    if (!lockAcquired) return false;
    final remaining = await delegate.accessToken();
    if (remaining == null) return true;
    final session =
        Session.fromJson(jsonDecode(remaining) as Map<String, dynamic>);
    removed = session?.user.id != userId || authSessionId(session) != sessionId;
    return removed;
  }

  @override
  Future<void> persistSession(String persistSessionString) {
    if (_closing) return Future.error(StateError('Session storage disposed'));
    _lastSession = Session.fromJson(
        jsonDecode(persistSessionString) as Map<String, dynamic>);
    // SDKの非同期保存とログアウトが競合しても、古い書込みでセッションを復活させない。
    final Future<AuthState?> state;
    if (_states.isNotEmpty) {
      state = Future.value(_states.removeFirst());
    } else {
      final waiting = Completer<AuthState?>();
      _waitingWrites.add(waiting);
      state = waiting.future;
    }
    return _enqueue(() => _persistSession(persistSessionString, state));
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    if (_closing) return Future.error(StateError('Session storage disposed'));
    final result = _pendingWrite.then((_) => operation());
    _pendingWrite =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<void> _persistSession(
      String persistSessionString, Future<AuthState?> authState) async {
    final session = Session.fromJson(
      jsonDecode(persistSessionString) as Map<String, dynamic>,
    );
    if (session == null) return;
    final state = await authState;
    if (_closing) return;
    // 終了済みセッションの遅延イベントは、新しい保存値を上書きさせない。
    if (await recoveryStore.isEnded(session)) return;
    // イベントとの対応が不明な競合時も、安全側の復旧扱いで保存する。
    if (state == null ||
        state.event == AuthChangeEvent.passwordRecovery ||
        authSessionId(state.session) != authSessionId(session) ||
        state.session?.user.id != session.user.id) {
      await recoveryStore.mark(session);
    }
    if (_closing) return;
    final recoverySave = state == null ||
        state.event == AuthChangeEvent.passwordRecovery ||
        authSessionId(state.session) != authSessionId(session) ||
        state.session?.user.id != session.user.id;
    if (recoverySave) {
      final lockAcquired = await _locked(() async {
        await recoveryStore.mark(session);
        if (_closing || await recoveryStore.isEnded(session)) return;
        await delegate.persistSession(persistSessionString);
      });
      if (!lockAcquired) {
        throw StateError('Recovery session locking unavailable');
      }
      return;
    }
    // Locks非対応環境では通常ログインを維持し、対応環境では同じ排他制御を使う。
    if (!sessionStorageLockAvailable || _customLockOperation) {
      await delegate.persistSession(persistSessionString);
      return;
    }
    final lockAcquired =
        await _locked(() => delegate.persistSession(persistSessionString));
    if (!lockAcquired) throw StateError('Session storage locking failed');
  }
}
