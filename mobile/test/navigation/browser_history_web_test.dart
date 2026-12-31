@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/navigation/browser_history_web.dart';

@JS('window')
external JSObject get _window;

void main() {
  test('URL正規化は履歴を追加せずhistory.stateを維持する', () {
    final history = _window.getProperty<JSObject>('history'.toJS);
    final location = _window.getProperty<JSObject>('location'.toJS);
    final originalState = history.getProperty<JSAny?>('state'.toJS);
    final originalUrl = location.getProperty<JSString>('href'.toJS).toDart;
    final originalLength =
        history.getProperty<JSNumber>('length'.toJS).toDartInt;
    final state = <String, String>{'authHistoryIndex': '7'}.jsify()!;
    history.callMethodVarArgs<JSAny?>(
      'replaceState'.toJS,
      [state, ''.toJS, '/reset-password#/reset-password'.toJS],
    );
    addTearDown(() {
      history.callMethodVarArgs<JSAny?>(
        'replaceState'.toJS,
        [originalState, ''.toJS, originalUrl.toJS],
      );
    });

    expect(replaceBrowserAuthRoute('/login'), isTrue);

    final currentState = history.getProperty<JSObject>('state'.toJS);
    expect(
      currentState.getProperty<JSString>('authHistoryIndex'.toJS).toDart,
      '7',
    );
    expect(location.getProperty<JSString>('pathname'.toJS).toDart, '/');
    expect(location.getProperty<JSString>('hash'.toJS).toDart, '#/login');
    expect(
        history.getProperty<JSNumber>('length'.toJS).toDartInt, originalLength);
  });
}
