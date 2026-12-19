import 'dart:js_interop';
import 'dart:js_interop_unsafe';

@JS('window')
external JSObject get _window;

/// 新しい履歴を作らず、ブラウザが移動した分だけ元の位置へ戻す。
bool restoreBrowserHistoryBy(int delta) {
  if (delta == 0) return true;
  final history = _window.getProperty<JSObject>('history'.toJS);
  history.callMethod<JSAny?>('go'.toJS, delta.toJS);
  return true;
}

/// 現在の履歴stateを保ったまま、復旧用の外側パスをhashルートへ正規化する。
bool replaceBrowserAuthRoute(String routePath) {
  final history = _window.getProperty<JSObject>('history'.toJS);
  final state = history.getProperty<JSAny?>('state'.toJS);
  final normalizedUrl =
      '/#${routePath.startsWith('/') ? routePath : '/$routePath'}';
  history.callMethodVarArgs<JSAny?>(
    'replaceState'.toJS,
    [state, ''.toJS, normalizedUrl.toJS],
  );
  return true;
}

/// URL正規化後に、同じ履歴エントリでアプリを再初期化する。
bool reloadBrowserLocation() {
  final location = _window.getProperty<JSObject>('location'.toJS);
  location.callMethod<JSAny?>('reload'.toJS);
  return true;
}
