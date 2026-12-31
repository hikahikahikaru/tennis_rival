import 'dart:js_interop';
import 'dart:js_interop_unsafe';

@JS('navigator')
external JSObject get _navigator;

bool get sessionStorageLockAvailable =>
    _navigator.getProperty<JSObject?>('locks'.toJS) != null;

/// 読み取りと条件付き削除の間に別タブのSDK保存を割り込ませない。
Future<bool> withSessionStorageLock(
    String key, Future<void> Function() operation) async {
  final locks = _navigator.getProperty<JSObject?>('locks'.toJS);
  if (locks == null) {
    // 復旧処理側が安全に中止できるよう、Locks未対応を明示する。
    return false;
  }
  // Future.toJSのPromiseをそのまま返し、処理完了までLockを保持する。
  // thenで別のFutureを挟むとDart/JS境界で完了が早く通知される実装がある。
  final callback = ((JSAny? _) => operation().toJS).toJS;
  await locks
      .callMethod<JSPromise<JSAny?>>(
        'request'.toJS,
        'tennis-rival:$key'.toJS,
        callback,
      )
      .toDart;
  return true;
}
