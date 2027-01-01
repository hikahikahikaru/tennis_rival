import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/constants/app_strings.dart';
import 'package:mobile/main.dart';
import 'package:mobile/repositories/auth_repository.dart';
import 'package:mobile/screens/login_screen.dart';
import 'package:mobile/screens/forgot_password_screen.dart';
import 'package:mobile/screens/reset_password_screen.dart';
import 'package:mobile/screens/sign_up_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  for (final path in ['/', '/login', '/sign-up', '/reset-password']) {
    testWidgets('保存済み復旧セッションは$pathから起動してもホームとプリロードを禁止する', (tester) async {
      final repository =
          _FakeAuthRepository(hasActiveSession: true, pendingRecovery: true);
      final service = AuthService(repository: repository);
      final blocked = await shouldBlockRestoredSession(service,
          isRecoveryRoute: path == '/reset-password', isFreshRecovery: false);
      var preloadCount = 0;
      if (!blocked) preloadCount++;
      await tester.pumpWidget(MyApp(
        authService: service,
        initialUserId: blocked ? null : repository.activeUserId,
        initialRecoveryUserId: blocked ? repository.activeUserId : null,
        initialRecoverySessionId: repository.activeSessionId,
        initialRecoveryVerified: false,
        initialRoutePath: blocked ? '/reset-password' : path,
        onAuthenticated: (_) => preloadCount++,
        homeBuilder: (_, __) => const Text('protected-home'),
      ));
      await tester.pumpAndSettle();
      expect(blocked, isTrue);
      expect(preloadCount, 0);
      expect(find.text('protected-home'), findsNothing);
      expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
      expect(
          tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
          isNull);
    });
  }

  test('通常セッションの起動は復旧マーカーがなければ許可する', () async {
    expect(
        await shouldBlockRestoredSession(
            AuthService(
                repository: _FakeAuthRepository(hasActiveSession: true)),
            isRecoveryRoute: false,
            isFreshRecovery: false),
        isFalse);
  });

  for (final verified in [true, false]) {
    testWidgets('復旧状態verified=$verifiedではAppBar・Android・履歴変更で離脱しない',
        (tester) async {
      final repository = _FakeAuthRepository(hasActiveSession: true);
      await tester.pumpWidget(MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoveryVerified: verified,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(ResetPasswordScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ResetPasswordScreen), findsOneWidget);
      for (final path in ['/login', '/sign-up', '/', '/forgot-password']) {
        await tester.binding.handlePushRoute(path);
        await tester.pumpAndSettle();
        expect(_currentRoutePath(tester), '/reset-password');
        expect(find.byType(LoginScreen), findsNothing);
      }
      expect(repository.signOutCallCount, 0);
    });
  }

  testWidgets('同じユーザーでもセッションが変われば更新不可にし再申請で新セッションを破棄しない', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    await tester.pumpWidget(MyApp(
      authService: AuthService(repository: repository),
      initialRecoveryUserId: 'recovery-user',
    ));
    repository.emitPasswordRecovery();
    await tester.pumpAndSettle();
    repository.sessionId = 'new-normal-session';
    repository.emitSessionChange(userId: 'recovery-user');
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    expect(repository.signOutCallCount, 0);
    expect(repository.hasActiveSession, isTrue);
  });

  testWidgets('保存済み復旧セッションの通常イベントをホームへ昇格しない', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'recovery-user',
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoverySessionId: repository.activeSessionId,
        initialRecoveryVerified: true,
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    repository.emitSessionChange(
      userId: 'recovery-user',
      isPersistedRecovery: true,
    );
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text('home:recovery-user'), findsNothing);
  });

  testWidgets('パスワード復旧画面中の同一復旧セッションイベントはホームへ遷移しない', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoverySessionId: repository.activeSessionId,
        initialRecoveryVerified: true,
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    repository.emitSessionChange(userId: 'recovery-user');
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text('home:recovery-user'), findsNothing);
  });

  testWidgets('別ユーザーへ切り替わった後の再申請はそのセッションを破棄しない', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    await tester.pumpWidget(MyApp(
      authService: AuthService(repository: repository),
      initialRecoveryUserId: 'recovery-user',
    ));
    repository.emitPasswordRecovery();
    await tester.pumpAndSettle();
    repository.emitSessionChange(userId: 'other-user');
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));
    await tester.pumpAndSettle();
    expect(repository.signOutCallCount, 0);
    expect(repository.activeUserId, 'other-user');
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
  });

  testWidgets('通常セッションで無効リンクを開いても再申請ではログアウトしない', (tester) async {
    final repository = _FakeAuthRepository(
        hasActiveSession: true, activeUserId: 'normal-user');
    await tester.pumpWidget(MyApp(
      authService: AuthService(repository: repository),
      initialRoutePath: '/reset-password',
    ));
    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));
    await tester.pumpAndSettle();
    expect(repository.signOutCallCount, 0);
    expect(repository.hasActiveSession, isTrue);
  });

  testWidgets('通常セッション中の無効な再設定リンクへ認証イベントが届いてもホームへ遷移しない', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'normal-user',
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'normal-user',
        initialRoutePath: '/reset-password',
        homeBuilder: (_, __) => const Text('protected-home'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text('protected-home'), findsNothing);

    repository.emitSessionChange(userId: 'normal-user');
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text('protected-home'), findsNothing);
    expect(_currentRoutePath(tester), '/reset-password');
  });

  testWidgets('別の保存済み復旧セッションへ切り替わった場合も破棄確認まで離脱しない', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    await tester.pumpWidget(MyApp(
      authService: AuthService(repository: repository),
      initialRecoveryUserId: 'recovery-user',
    ));
    repository.sessionId = 'another-recovery';
    repository.emitSessionChange(
        userId: 'other-user', isPersistedRecovery: true);
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));
    await tester.pumpAndSettle();
    expect(repository.signOutCallCount, 1);
    expect(repository.hasActiveSession, isFalse);
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
  });

  testWidgets('ページ削除通知を復旧完了として扱わない', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    await tester.pumpWidget(MyApp(
      authService: AuthService(repository: repository),
      initialRecoveryUserId: 'recovery-user',
    ));
    await tester.pumpAndSettle();
    final navigator = tester.widget<Navigator>(find.byType(Navigator));
    final page = navigator.pages.last;
    navigator.onDidRemovePage!(page);
    await tester.pumpAndSettle();
    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/reset-password');
    expect(repository.hasActiveSession, isTrue);
  });

  testWidgets('パスワード変更後は新しい通常ログインでホームを表示できる', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    var preloadCount = 0;
    await tester.pumpWidget(MyApp(
      authService: AuthService(repository: repository),
      initialRecoveryUserId: 'recovery-user',
      onAuthenticated: (_) => preloadCount++,
      homeBuilder: (userId, _) => Text('home:$userId'),
    ));
    repository.emitPasswordRecovery();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'new-password8');
    await tester.enterText(find.byType(TextField).at(1), 'new-password8');
    await tester.ensureVisible(find.text(AppStrings.resetPasswordSubmit));
    await tester.tap(find.text(AppStrings.resetPasswordSubmit));
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'user@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'new-password8');
    await tester.ensureVisible(find.text(AppStrings.loginSubmit));
    await tester.tap(find.text(AppStrings.loginSubmit));
    await tester.pumpAndSettle();
    expect(find.text('home:user-1'), findsOneWidget);
    expect(preloadCount, 1);
    expect(repository.signInCallCount, 1);
  });

  testWidgets('更新通信中に別セッションへ切り替わってもそのセッションを破棄しない', (tester) async {
    final completion = Completer<void>();
    final repository = _FakeAuthRepository(
        hasActiveSession: true, updatePasswordCompleter: completion);
    await tester.pumpWidget(MyApp(
      authService: AuthService(repository: repository),
      initialRecoveryUserId: 'recovery-user',
    ));
    repository.emitPasswordRecovery();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'new-password8');
    await tester.enterText(find.byType(TextField).at(1), 'new-password8');
    await tester.ensureVisible(find.text(AppStrings.resetPasswordSubmit));
    await tester.tap(find.text(AppStrings.resetPasswordSubmit));
    await tester.pump();
    repository.sessionId = 'normal-session';
    repository.emitSessionChange(userId: 'other-user');
    completion.complete();
    await tester.pumpAndSettle();
    expect(repository.signOutCallCount, 0);
    expect(repository.activeUserId, 'other-user');
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('再申請のセッション破棄待ち中は離脱せず破棄後にだけ遷移する', (tester) async {
    final completion = Completer<void>();
    final repository = _FakeAuthRepository(
        hasActiveSession: true, signOutCompleter: completion);
    await tester.pumpWidget(MyApp(
      authService: AuthService(repository: repository),
      initialRecoveryUserId: 'recovery-user',
      initialRecoveryVerified: false,
    ));
    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.binding.handlePopRoute();
    await tester.binding.handlePushRoute('/login');
    await tester.pump();
    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(repository.signOutCallCount, 1);
    completion.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    expect(repository.hasActiveSession, isFalse);
  });

  test('WebではdefaultRouteNameよりブラウザの復旧パスを優先する', () {
    final result = resolveInitialRouteUri(
      browserUri: Uri.parse(
        'http://localhost:3000/reset-password?error_code=otp_expired#/login',
      ),
      defaultRouteUri: Uri.parse('/'),
      isWeb: true,
    );

    expect(result.path, '/reset-password');
    expect(result.queryParameters['error_code'], 'otp_expired');
    expect(result.fragment, '/login');

    expect(
      resolveInitialRouteUri(
        browserUri: Uri.parse('http://localhost:3000/#/forgot-password'),
        defaultRouteUri: Uri.parse('/forgot-password'),
        isWeb: true,
      ).path,
      '/forgot-password',
    );
    expect(
      resolveInitialRouteUri(
        browserUri: Uri.parse('http://localhost:3000/#/login'),
        defaultRouteUri: Uri.parse('/login'),
        isWeb: true,
      ).path,
      '/login',
    );
  });

  for (final entry in {
    '/login#/sign-up': '/sign-up',
    '/login#/forgot-password': '/forgot-password',
    '/forgot-password#/login': '/login',
    '/reset-password#/login': '/reset-password',
    '/reset-password?error_code=otp_expired': '/reset-password',
    '/#/login': '/login',
    '/#/sign-up': '/sign-up',
    '/login': '/login',
    '/sign-up': '/sign-up',
    '/forgot-password': '/forgot-password',
  }.entries) {
    test('初期URL ${entry.key} は ${entry.value} を表示する', () {
      final uri = resolveInitialRouteUri(
        browserUri: Uri.parse('http://localhost:3000${entry.key}'),
        defaultRouteUri: Uri.parse('/'),
        isWeb: true,
      );
      expect(uri.path, entry.value);
      if (entry.key.contains('otp_expired')) {
        expect(hasPasswordRecoveryError(uri), isTrue);
      }
    });
  }

  test('Web以外ではdefaultRouteNameを初期ルートに使う', () {
    final result = resolveInitialRouteUri(
      browserUri: Uri.parse('http://localhost:3000/reset-password#/login'),
      defaultRouteUri: Uri.parse('/'),
      isWeb: false,
    );

    expect(result.path, '/');
  });

  test('起動時の認証イベント例外を安全に未確認状態へ変換する', () async {
    final result = await readInitialAuthState<String>(
      Future<String>.error(const AuthException('PKCE verification failed')),
    );

    expect(result, isNull);
  });

  test('queryとfragmentの復旧エラーを検出する', () {
    expect(
      hasPasswordRecoveryError(
        Uri.parse(
          'http://localhost:3000/reset-password?error=access_denied&error_code=otp_expired',
        ),
      ),
      isTrue,
    );
    expect(
      hasPasswordRecoveryError(
        Uri.parse(
          'http://localhost:3000/reset-password#error=access_denied&error_code=otp_expired',
        ),
      ),
      isTrue,
    );
    expect(
      hasPasswordRecoveryError(
        Uri.parse('http://localhost:3000/reset-password'),
      ),
      isFalse,
    );
    expect(
      hasPasswordRecoveryError(
        Uri.parse('http://localhost:3000/login?error_code=otp_expired'),
      ),
      isFalse,
    );
  });

  testWidgets('Supabase初期化失敗画面はAuth clientなしで表示できる', (tester) async {
    await tester.pumpWidget(
      const AuthStartupErrorApp(isPasswordRecoveryError: false),
    );

    expect(find.text(AppStrings.authStartupFailed), findsOneWidget);
    expect(find.text(AppStrings.retry), findsOneWidget);
  });

  testWidgets('非Webでは初期化を再試行し、成功後は通常画面へ進む', (tester) async {
    final completed = ValueNotifier(false);
    addTearDown(completed.dispose);
    final initialization = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(ValueListenableBuilder<bool>(
      valueListenable: completed,
      builder: (context, ready, child) => ready
          ? const MaterialApp(home: Text('起動完了'))
          : AuthStartupErrorApp(
              isPasswordRecoveryError: false,
              isWeb: false,
              onRetry: () async {
                calls++;
                await initialization.future;
                completed.value = true;
              },
            ),
    ));
    // 次の描画より前に同じコールバックを呼んでも初期化は一度だけ。
    final retry = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
    retry.onPressed!();
    retry.onPressed!();
    await tester.pump();
    expect(calls, 1);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    initialization.complete();
    await tester.pumpAndSettle();
    expect(find.text('起動完了'), findsOneWidget);
    expect(find.byType(AuthStartupErrorApp), findsNothing);
  });

  testWidgets('非Webの再初期化に失敗しても詳細を表示せず再試行できる', (tester) async {
    var calls = 0;
    await tester.pumpWidget(AuthStartupErrorApp(
      isPasswordRecoveryError: false,
      isWeb: false,
      onRetry: () async {
        calls++;
        throw StateError('非公開のエラー詳細');
      },
    ));
    for (var i = 1; i <= 2; i++) {
      await tester.tap(find.text(AppStrings.retry));
      await tester.pumpAndSettle();
      expect(calls, i);
      expect(find.text(AppStrings.authStartupFailed), findsOneWidget);
      expect(find.textContaining('非公開'), findsNothing);
      expect(
          tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
          isNotNull);
    }
  });

  testWidgets('Webの再試行はSDKの再初期化ではなくブラウザ再読み込みを使う', (tester) async {
    var reloads = 0;
    var initializations = 0;
    await tester.pumpWidget(AuthStartupErrorApp(
      isPasswordRecoveryError: false,
      isWeb: true,
      reloadBrowser: () => reloads++,
      onRetry: () async => initializations++,
    ));
    await tester.tap(find.text(AppStrings.retry));
    expect(reloads, 1);
    expect(initializations, 0);
  });

  testWidgets('復旧URLでの初期化失敗は更新不可の無効リンク画面を表示する', (tester) async {
    await tester.pumpWidget(
      const AuthStartupErrorApp(isPasswordRecoveryError: true),
    );

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    expect(
      tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
      isNull,
    );
  });

  test('再設定Redirect URLからqueryとfragmentを確実に除去する', () {
    expect(
      buildWebPasswordResetRedirectUrl(
        Uri.parse(
          'http://localhost:3000/forgot-password?source=mail#/forgot-password',
        ),
      ),
      'http://localhost:3000/reset-password',
    );
    expect(
      buildWebPasswordResetRedirectUrl(
        Uri.parse('http://127.0.0.1:3000/#/forgot-password'),
      ),
      'http://127.0.0.1:3000/reset-password',
    );
  });

  test('再設定Redirect URLはHTTPSの既定ポートを余分に付与しない', () {
    expect(
      buildWebPasswordResetRedirectUrl(
        Uri.parse('https://app.example.com/forgot-password?from=login'),
      ),
      'https://app.example.com/reset-password',
    );
  });

  testWidgets('未ログイン時はログイン画面を表示しプリロードしない', (tester) async {
    var preloadCallCount = 0;

    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: _FakeAuthRepository()),
        onAuthenticated: (_) => preloadCallCount++,
      ),
    );

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(preloadCallCount, 0);
  });

  testWidgets('ログイン画面と登録画面を相互遷移しても履歴が増えない', (tester) async {
    await tester.pumpWidget(
      MyApp(authService: AuthService(repository: _FakeAuthRepository())),
    );

    for (var index = 0; index < 2; index++) {
      await tester.tap(find.text(AppStrings.loginSignUpPrompt));
      await tester.pumpAndSettle();

      expect(find.byType(SignUpScreen), findsOneWidget);
      expect(
        Navigator.of(tester.element(find.byType(SignUpScreen))).canPop(),
        isTrue,
      );

      await tester.ensureVisible(find.text(AppStrings.signUpLoginPrompt));
      await tester.tap(find.text(AppStrings.signUpLoginPrompt));
      await tester.pumpAndSettle();

      expect(find.byType(LoginScreen), findsOneWidget);
      expect(
        Navigator.of(tester.element(find.byType(LoginScreen))).canPop(),
        isFalse,
      );
    }
  });

  testWidgets('登録リンクを同一フレームで連続実行しても登録画面を重複表示しない', (tester) async {
    await tester.pumpWidget(
      MyApp(authService: AuthService(repository: _FakeAuthRepository())),
    );

    final loginScreen = tester.widget<LoginScreen>(find.byType(LoginScreen));
    loginScreen.onSignUpPressed!.call();
    loginScreen.onSignUpPressed!.call();
    await tester.pumpAndSettle();

    expect(find.byType(SignUpScreen), findsOneWidget);
    await tester.ensureVisible(find.text(AppStrings.signUpLoginPrompt));
    await tester.tap(find.text(AppStrings.signUpLoginPrompt));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(
      Navigator.of(tester.element(find.byType(LoginScreen))).canPop(),
      isFalse,
    );

    tester
        .widget<LoginScreen>(find.byType(LoginScreen))
        .onSignUpPressed!
        .call();
    await tester.pumpAndSettle();

    expect(find.byType(SignUpScreen), findsOneWidget);
  });

  testWidgets('ログイン画面と再設定メール画面を相互遷移する', (tester) async {
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: _FakeAuthRepository()),
        passwordResetRedirectUrl: 'https://app.example.com/reset-password',
      ),
    );

    await tester.tap(find.text(AppStrings.loginForgotPasswordPrompt));
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/forgot-password');

    await tester.tap(find.text(AppStrings.forgotPasswordLoginPrompt));
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(ForgotPasswordScreen), findsNothing);
    expect(_currentRoutePath(tester), '/login');
  });

  testWidgets('ブラウザの戻る・進むでログイン画面と再設定メール画面を復元する', (tester) async {
    await tester.pumpWidget(
      MyApp(authService: AuthService(repository: _FakeAuthRepository())),
    );

    await tester.binding.handlePushRoute('/forgot-password');
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/forgot-password');

    await tester.binding.handlePushRoute('/login');
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/login');

    await tester.binding.handlePushRoute('/forgot-password');
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/forgot-password');
  });

  testWidgets('再設定メール送信をServiceへ接続し正常・異常結果を表示する', (tester) async {
    final repository = _FakeAuthRepository();
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        passwordResetRedirectUrl: 'https://app.example.com/reset-password',
      ),
    );
    await tester.tap(find.text(AppStrings.loginForgotPasswordPrompt));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), ' user@example.com ');
    await tester.tap(find.text(AppStrings.forgotPasswordSubmit));
    await tester.pumpAndSettle();

    expect(repository.resetPasswordCallCount, 1);
    expect(repository.resetPasswordEmail, 'user@example.com');
    expect(
      repository.resetPasswordRedirectTo,
      'https://app.example.com/reset-password',
    );
    expect(find.text(AppStrings.forgotPasswordAccepted), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    final failedRepository = _FakeAuthRepository(
      resetPasswordError: AuthRetryableFetchException(message: 'offline'),
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: failedRepository),
        passwordResetRedirectUrl: 'https://app.example.com/reset-password',
      ),
    );
    await tester.tap(find.text(AppStrings.loginForgotPasswordPrompt));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'user@example.com');
    await tester.tap(find.text(AppStrings.forgotPasswordSubmit));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.forgotPasswordNetworkError), findsOneWidget);
  });

  testWidgets('再設定メール送信中はRouter経由の離脱を拒否する', (tester) async {
    final resetCompleter = Completer<void>();
    final repository = _FakeAuthRepository(
      resetPasswordCompleter: resetCompleter,
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        passwordResetRedirectUrl: 'https://app.example.com/reset-password',
      ),
    );
    await tester.tap(find.text(AppStrings.loginForgotPasswordPrompt));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'user@example.com');
    await tester.tap(find.text(AppStrings.forgotPasswordSubmit));
    await tester.pump();

    await tester.binding.handlePushRoute('/login');
    await tester.pump();
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/forgot-password');

    resetCompleter.complete();
    await tester.pumpAndSettle();
    await tester.binding.handlePushRoute('/login');
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
  });

  testWidgets('復旧イベントを受けるとホームを表示せずパスワード変更画面を開く', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    var preloadCallCount = 0;
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'normal-user',
        onAuthenticated: (_) => preloadCallCount++,
        homeBuilder: (_, __) => const Text('home'),
      ),
    );

    repository.emitPasswordRecovery();
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text('home'), findsNothing);
    expect(preloadCallCount, 0);
    expect(_currentRoutePath(tester), '/reset-password');
  });

  testWidgets('通常セッションとURLだけでは復旧操作を許可しない', (tester) async {
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(
          repository: _FakeAuthRepository(hasActiveSession: true),
        ),
        initialUserId: 'normal-user',
        homeBuilder: (_, __) => const Text('home'),
      ),
    );

    await tester.binding.handlePushRoute('/reset-password');
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOneWidget);
    expect(find.byType(ResetPasswordScreen), findsNothing);
  });

  testWidgets('復旧イベントのない直接アクセスでは入力を禁止する', (tester) async {
    await tester.pumpWidget(
      MyApp(authService: AuthService(repository: _FakeAuthRepository())),
    );

    await tester.binding.handlePushRoute('/reset-password');
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    expect(
      tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
      isNull,
    );
  });

  testWidgets('復旧画面の再読み込みでは保存済みセッションを通常ログイン扱いしない', (tester) async {
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(
          repository: _FakeAuthRepository(
            hasActiveSession: true,
            activeUserId: 'saved-user',
          ),
        ),
        initialUserId: 'saved-user',
        initialRoutePath: '/reset-password',
        homeBuilder: (_, __) => const Text('home'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    expect(find.text('home'), findsNothing);
    expect(
      tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
      isNull,
    );
  });

  testWidgets('無効な復旧画面からブラウザの戻る操作でログインへ戻る', (tester) async {
    final normalizedRoutes = <String>[];
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: _FakeAuthRepository()),
        initialRoutePath: '/reset-password',
        browserRouteNormalizer: normalizedRoutes.add,
      ),
    );

    await tester.binding.handlePushRoute('/');
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(normalizedRoutes, ['/login']);
  });

  testWidgets('無効な復旧画面のAppBar・Android戻る操作もURLをログインへ正規化する', (tester) async {
    final normalizedRoutes = <String>[];
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: _FakeAuthRepository()),
        initialRoutePath: '/reset-password',
        browserRouteNormalizer: normalizedRoutes.add,
      ),
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(normalizedRoutes, ['/login']);
  });

  testWidgets('再設定メール画面のAppBar・Android戻る操作もURLをログインへ正規化する', (tester) async {
    final normalizedRoutes = <String>[];
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: _FakeAuthRepository()),
        browserRouteNormalizer: normalizedRoutes.add,
      ),
    );
    await tester.tap(find.text(AppStrings.loginForgotPasswordPrompt));
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(normalizedRoutes, ['/login']);
  });

  testWidgets('復旧セッションの失効とユーザー切替で更新権限を破棄する', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoveryVerified: true,
      ),
    );

    repository.emitSessionChange(userId: 'other-user');
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);

    repository.emitPasswordRecovery();
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsNothing);

    repository.emitSignedOut();
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
  });

  testWidgets('現在のセッションが復旧ユーザーと異なる場合は更新を実行しない', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'other-user',
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoveryVerified: true,
      ),
    );
    await tester.enterText(find.byType(TextField).at(0), 'new-password8');
    await tester.enterText(find.byType(TextField).at(1), 'new-password8');
    await tester.ensureVisible(find.text(AppStrings.resetPasswordSubmit));
    await tester.tap(find.text(AppStrings.resetPasswordSubmit));
    await tester.pumpAndSettle();

    expect(repository.updatePasswordCallCount, 0);
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
  });

  testWidgets('パスワード更新成功後は復旧セッションを破棄してログインへ戻る', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    final normalizedRoutes = <String>[];
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoveryVerified: true,
        browserRouteNormalizer: normalizedRoutes.add,
      ),
    );

    await tester.enterText(find.byType(TextField).at(0), 'new-password8');
    await tester.enterText(find.byType(TextField).at(1), 'new-password8');
    await tester.ensureVisible(find.text(AppStrings.resetPasswordSubmit));
    await tester.tap(find.text(AppStrings.resetPasswordSubmit));
    await tester.pumpAndSettle();

    expect(repository.updatePasswordCallCount, 1);
    expect(repository.signOutCallCount, 1);
    expect(repository.hasActiveSession, isFalse);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(ResetPasswordScreen), findsNothing);
    expect(_currentRoutePath(tester), '/login');
    expect(normalizedRoutes, ['/login']);

    await tester.binding.handlePushRoute('/reset-password');
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
  });

  testWidgets('パスワード更新中はRouterの戻る要求と二重送信を拒否する', (tester) async {
    final updateCompleter = Completer<void>();
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      updatePasswordCompleter: updateCompleter,
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoveryVerified: true,
      ),
    );
    await tester.enterText(find.byType(TextField).at(0), 'new-password8');
    await tester.enterText(find.byType(TextField).at(1), 'new-password8');
    await tester.ensureVisible(find.text(AppStrings.resetPasswordSubmit));
    await tester.tap(find.text(AppStrings.resetPasswordSubmit));
    await tester.pump();

    await tester.binding.handlePushRoute('/login');
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/reset-password');
    expect(repository.updatePasswordCallCount, 1);

    updateCompleter.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
  });

  testWidgets('更新後も復旧セッションが残る場合は完了扱いにしない', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      preserveSessionOnSuccess: true,
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoveryVerified: true,
      ),
    );
    await tester.enterText(find.byType(TextField).at(0), 'new-password8');
    await tester.enterText(find.byType(TextField).at(1), 'new-password8');
    await tester.ensureVisible(find.text(AppStrings.resetPasswordSubmit));
    await tester.tap(find.text(AppStrings.resetPasswordSubmit));
    await tester.pumpAndSettle();

    expect(repository.hasActiveSession, isTrue);
    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
    expect(find.text(AppStrings.resetPasswordFailed), findsOneWidget);
  });

  testWidgets('再申請前に復旧セッションを破棄し成功時だけメール送信画面へ進む', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'saved-user',
    );
    final normalizedRoutes = <String>[];
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'saved-user',
        initialRecoveryUserId: 'saved-user',
        initialRecoveryVerified: false,
        initialRoutePath: '/reset-password',
        browserRouteNormalizer: normalizedRoutes.add,
      ),
    );

    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));
    await tester.pumpAndSettle();

    expect(repository.signOutCallCount, 1);
    expect(repository.hasActiveSession, isFalse);
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/forgot-password');
    expect(normalizedRoutes, ['/forgot-password']);
  });

  testWidgets('再申請時にセッションを破棄できなければ無効な復旧画面に留まる', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'saved-user',
      preserveSessionOnSuccess: true,
      signOutError: AuthRetryableFetchException(message: 'offline'),
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'saved-user',
        initialRecoveryUserId: 'saved-user',
        initialRecoveryVerified: false,
        initialRoutePath: '/reset-password',
      ),
    );

    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));
    await tester.pumpAndSettle();

    expect(repository.signOutCallCount, 1);
    expect(repository.hasActiveSession, isTrue);
    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.byType(ForgotPasswordScreen), findsNothing);
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
  });

  testWidgets('復旧中の認証ストリーム例外は更新権限を失効させる', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialRecoveryUserId: 'recovery-user',
        initialRecoveryVerified: true,
        homeBuilder: (_, __) => const Text('protected-home'),
      ),
    );

    repository.emitAuthError();
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    expect(find.text('protected-home'), findsNothing);
    expect(_currentRoutePath(tester), '/reset-password');
  });

  testWidgets('通常ログイン中の一時的な認証ストリーム例外はホームを維持する', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'signed-in-user',
        homeBuilder: (_, __) => const Text('protected-home'),
      ),
    );

    repository.emitAuthError();
    await tester.pumpAndSettle();

    expect(find.text('protected-home'), findsOneWidget);
    expect(find.byType(ResetPasswordScreen), findsNothing);
  });

  testWidgets('認証ストリーム例外時にセッションがなければログインへ戻る', (tester) async {
    final repository = _FakeAuthRepository();
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'stale-user',
        homeBuilder: (_, __) => const Text('protected-home'),
      ),
    );

    repository.emitAuthError();
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('protected-home'), findsNothing);
  });

  testWidgets('再申請のセッション破棄中は離脱と二重操作を防止する', (tester) async {
    final signOutCompleter = Completer<void>();
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'saved-user',
      signOutCompleter: signOutCompleter,
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'saved-user',
        initialRecoveryUserId: 'saved-user',
        initialRecoveryVerified: false,
        initialRoutePath: '/reset-password',
      ),
    );

    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));
    await tester.pump();
    await tester.binding.handlePushRoute('/login');
    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(_currentRoutePath(tester), '/reset-password');
    expect(repository.signOutCallCount, 1);
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(
              TextButton,
              AppStrings.resetPasswordRequestAgain,
            ),
          )
          .onPressed,
      isNull,
    );

    signOutCompleter.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
  });

  testWidgets('登録画面からシステム戻る操作でログイン画面へ戻る', (tester) async {
    await tester.pumpWidget(
      MyApp(authService: AuthService(repository: _FakeAuthRepository())),
    );

    await tester.tap(find.text(AppStrings.loginSignUpPrompt));
    await tester.pumpAndSettle();
    expect(find.byType(SignUpScreen), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(SignUpScreen), findsNothing);
    expect(
      Navigator.of(tester.element(find.byType(LoginScreen))).canPop(),
      isFalse,
    );
  });

  testWidgets('ブラウザの戻る・進む操作でログイン画面と登録画面を復元する', (tester) async {
    await tester.pumpWidget(
      MyApp(authService: AuthService(repository: _FakeAuthRepository())),
    );

    await tester.tap(find.text(AppStrings.loginSignUpPrompt));
    await tester.pumpAndSettle();
    expect(find.byType(SignUpScreen), findsOneWidget);

    // Webから届くRouteInformationを、ブラウザの戻る・進む操作として再現する。
    for (var index = 0; index < 2; index++) {
      await tester.binding.handlePushRoute('/login');
      await tester.pumpAndSettle();
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(SignUpScreen), findsNothing);
      expect(_currentRoutePath(tester), '/login');

      await tester.binding.handlePushRoute('/sign-up');
      await tester.pumpAndSettle();
      expect(find.byType(SignUpScreen), findsOneWidget);
      expect(find.byType(LoginScreen), findsNothing);
      expect(_currentRoutePath(tester), '/sign-up');
    }
  });

  testWidgets('登録処理中はブラウザの戻る要求を拒否し完了後は戻れる', (tester) async {
    final signUpCompleter = Completer<AuthSignUpResponse>();
    final repository = _FakeAuthRepository(signUpCompleter: signUpCompleter);
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        onAuthenticated: (_) {},
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    await tester.tap(find.text(AppStrings.loginSignUpPrompt));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'たけし');
    await tester.enterText(fields.at(1), 'takeshi@example.com');
    await tester.enterText(fields.at(2), 'password8');
    await tester.enterText(fields.at(3), 'password8');
    await tester.ensureVisible(find.text(AppStrings.signUpSubmit));
    await tester.tap(find.text(AppStrings.signUpSubmit));
    await tester.pump();

    await tester.binding.handlePushRoute('/login');
    await tester.pump();
    expect(find.byType(SignUpScreen), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
    expect(_currentRoutePath(tester), '/sign-up');

    signUpCompleter.complete(
      const AuthSignUpResponse(userId: 'new-user', hasSession: false),
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePushRoute('/login');
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(SignUpScreen), findsNothing);
    expect(_currentRoutePath(tester), '/login');

    // 登録Futureの完了後にだけログインでき、2つの認証通信は並行しない。
    await _enterLoginInput(tester);
    await tester.tap(find.text('ログインする'));
    await tester.pumpAndSettle();
    expect(find.text('home:user-1'), findsOneWidget);
    expect(repository.signUpCallCount, 1);
    expect(repository.signInCallCount, 1);
  });

  testWidgets('未認証では登録URLを復元し認証済みではホームを優先する', (tester) async {
    await tester.pumpWidget(
      MyApp(authService: AuthService(repository: _FakeAuthRepository())),
    );
    await tester.binding.handlePushRoute('/sign-up');
    await tester.pumpAndSettle();
    expect(find.byType(SignUpScreen), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: _FakeAuthRepository()),
        initialUserId: 'restored-user',
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );
    await tester.binding.handlePushRoute('/sign-up');
    await tester.pumpAndSettle();

    expect(find.text('home:restored-user'), findsOneWidget);
    expect(find.byType(SignUpScreen), findsNothing);
  });

  testWidgets('登録画面は既存AuthServiceへ入力値を渡す', (tester) async {
    final repository = _FakeAuthRepository();
    await tester.pumpWidget(
      MyApp(authService: AuthService(repository: repository)),
    );
    await tester.tap(find.text(AppStrings.loginSignUpPrompt));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '  たけし  ');
    await tester.enterText(fields.at(1), '  takeshi@example.com  ');
    await tester.enterText(fields.at(2), 'password8');
    await tester.enterText(fields.at(3), 'password8');
    await tester.ensureVisible(find.text(AppStrings.signUpSubmit));
    await tester.tap(find.text(AppStrings.signUpSubmit));
    await tester.pumpAndSettle();

    expect(repository.signUpCallCount, 1);
    expect(repository.signUpDisplayName, 'たけし');
    expect(repository.signUpEmail, 'takeshi@example.com');
    expect(find.text(AppStrings.signUpConfirmationPending), findsOneWidget);
  });

  testWidgets('既存セッションのユーザーIDがあればホームを初期表示する', (tester) async {
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: _FakeAuthRepository()),
        initialUserId: 'restored-user',
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    expect(find.text('home:restored-user'), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('ログイン成功でホームへ移りログアウト後はログインへ戻る', (tester) async {
    final repository = _FakeAuthRepository(hasActiveSession: true);
    var preloadCallCount = 0;

    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        onAuthenticated: (_) => preloadCallCount++,
        homeBuilder: (userId, onLogout) => Scaffold(
          body: Column(
            children: [
              Text('home:$userId'),
              ElevatedButton(
                onPressed: onLogout,
                child: const Text('logout'),
              ),
            ],
          ),
        ),
      ),
    );
    await _enterLoginInput(tester);

    await tester.tap(find.text('ログインする'));
    await tester.pumpAndSettle();

    expect(find.text('home:user-1'), findsOneWidget);
    expect(preloadCallCount, 1);
    expect(repository.signInCallCount, 1);
    expect(
        Navigator.of(tester.element(find.text('home:user-1'))).canPop(), false);

    await tester.tap(find.text('logout'));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text(AppStrings.logoutSessionWarning), findsNothing);
    expect(repository.signOutCallCount, 1);
    expect(repository.hasActiveSession, isFalse);
    expect(
        Navigator.of(tester.element(find.byType(LoginScreen))).canPop(), false);
  });

  testWidgets('Auth状態変更でユーザー切替とセッション失効を保護画面へ反映する', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'user-a',
    );
    final preloadedUserIds = <String>[];
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'user-a',
        onAuthenticated: preloadedUserIds.add,
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    repository.emitSessionChange(userId: 'user-b');
    await tester.pumpAndSettle();
    expect(find.text('home:user-b'), findsOneWidget);
    expect(preloadedUserIds, ['user-b']);

    repository.emitSignedOut();
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('home:user-b'), findsNothing);
  });

  testWidgets('メール未確認のAuth状態変更ではホームへ移らない', (tester) async {
    final repository = _FakeAuthRepository();
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    repository.emitSessionChange(
      userId: 'unconfirmed-user',
      isEmailConfirmed: false,
    );
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('home:unconfirmed-user'), findsNothing);
  });

  testWidgets('期限切れイベントは更新完了までホームとプリロードを再開しない', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'expired-user',
    );
    final preloadedUserIds = <String>[];
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'expired-user',
        onAuthenticated: preloadedUserIds.add,
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    repository.emitSessionChange(
      userId: 'expired-user',
      isSessionExpired: true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('home:expired-user'), findsNothing);
    expect(preloadedUserIds, isEmpty);

    repository.emitSessionChange(userId: 'expired-user');
    await tester.pumpAndSettle();
    expect(find.text('home:expired-user'), findsOneWidget);
    expect(preloadedUserIds, ['expired-user']);
  });

  testWidgets('バックグラウンド復帰時の期限切れ更新中はホームを表示しない', (tester) async {
    final refreshCompletion = Completer<bool>();
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'expired-user',
      refreshExpiredSessionCompleter: refreshCompletion,
      activeSessionExpired: true,
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'expired-user',
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await tester.pumpAndSettle();

    expect(find.text('home:expired-user'), findsNothing);
    expect(find.byType(LoginScreen), findsOneWidget);

    refreshCompletion.complete(true);
    await tester.pump();
    repository.emitSessionChange(userId: 'expired-user');
    await tester.pumpAndSettle();

    expect(find.text('home:expired-user'), findsOneWidget);
  });

  testWidgets('復帰中の更新失敗後に別ユーザーへ切り替わっていた結果を無視する', (tester) async {
    final refreshCompletion = Completer<bool>();
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'expired-user',
      refreshExpiredSessionCompleter: refreshCompletion,
      activeSessionExpired: true,
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'expired-user',
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await tester.pumpAndSettle();

    repository.sessionId = 'new-session';
    repository.emitSessionChange(userId: 'new-user');
    await tester.pumpAndSettle();
    expect(find.text('home:new-user'), findsOneWidget);

    refreshCompletion.complete(false);
    await tester.pumpAndSettle();

    expect(find.text('home:new-user'), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('別経路で同じセッション更新済みなら古い更新失敗を無視する', (tester) async {
    final refreshCompletion = Completer<bool>();
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'refreshed-user',
      refreshExpiredSessionCompleter: refreshCompletion,
      activeSessionExpired: true,
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'refreshed-user',
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('home:refreshed-user'), findsNothing);

    repository.emitSessionChange(userId: 'refreshed-user');
    await tester.pumpAndSettle();
    expect(find.text('home:refreshed-user'), findsOneWidget);

    refreshCompletion.complete(false);
    await tester.pumpAndSettle();

    expect(find.text('home:refreshed-user'), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('同一セッション更新済み後の更新例外は有効なホームを維持する', (tester) async {
    final refreshCompletion = Completer<bool>();
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      activeUserId: 'refreshed-user',
      refreshExpiredSessionCompleter: refreshCompletion,
      activeSessionExpired: true,
    );
    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'refreshed-user',
        homeBuilder: (userId, _) => Text('home:$userId'),
      ),
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    repository.emitSessionChange(userId: 'refreshed-user');
    await tester.pumpAndSettle();
    expect(find.text('home:refreshed-user'), findsOneWidget);

    refreshCompletion.completeError(
      AuthRetryableFetchException(message: 'offline'),
    );
    await tester.pumpAndSettle();

    expect(find.text('home:refreshed-user'), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('ログアウト通信が失敗してもセッション消失時はログインへ戻る', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      signOutError: AuthRetryableFetchException(message: 'offline'),
      clearSessionBeforeSignOutError: true,
    );

    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'user-1',
        homeBuilder: (userId, onLogout) => Scaffold(
          body:
              ElevatedButton(onPressed: onLogout, child: const Text('logout')),
        ),
      ),
    );

    await tester.tap(find.text('logout'));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text(AppStrings.logoutSessionWarning), findsOneWidget);
    expect(repository.hasActiveSession, isFalse);
  });

  testWidgets('ログアウト中に別画面へ移動しても完了後はログインだけを表示する', (tester) async {
    final signOutCompleter = Completer<void>();
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      signOutCompleter: signOutCompleter,
    );

    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'user-1',
        homeBuilder: (userId, onLogout) => Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                ElevatedButton(
                  onPressed: onLogout,
                  child: const Text('logout'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: Text('protected')),
                    ),
                  ),
                  child: const Text('open protected'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('logout'));
    await tester.pump();
    await tester.tap(find.text('open protected'));
    await tester.pumpAndSettle();
    expect(find.text('protected'), findsOneWidget);

    signOutCompleter.complete();
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('protected'), findsNothing);
    expect(
        Navigator.of(tester.element(find.byType(LoginScreen))).canPop(), false);
  });

  testWidgets('ログアウト失敗時にセッションが残ればホームでエラーを表示する', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      signOutError: AuthRetryableFetchException(message: 'offline'),
    );

    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'user-1',
      ),
    );

    await tester.tap(find.byTooltip('ログアウト'));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsNothing);
    expect(find.text('Tennis Rival'), findsWidgets);
    expect(
      find.text('通信に失敗しました。通信環境を確認してもう一度お試しください'),
      findsOneWidget,
    );
    expect(repository.hasActiveSession, isTrue);
  });

  testWidgets('ログアウト成功応答でもセッションが残ればホームを維持する', (tester) async {
    final repository = _FakeAuthRepository(
      hasActiveSession: true,
      preserveSessionOnSuccess: true,
    );

    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        initialUserId: 'user-1',
      ),
    );

    await tester.tap(find.byTooltip('ログアウト'));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsNothing);
    expect(find.text('ログアウトできませんでした。もう一度お試しください'), findsOneWidget);
    expect(repository.hasActiveSession, isTrue);
  });

  testWidgets('認証失敗とメール未確認ではホームへ移らない', (tester) async {
    final repository = _FakeAuthRepository(
      signInError: const AuthException(
        'email is not confirmed',
        code: 'email_not_confirmed',
      ),
    );

    await tester.pumpWidget(
      MyApp(
        authService: AuthService(repository: repository),
        onAuthenticated: (_) {},
        homeBuilder: (_, __) => const Text('home'),
      ),
    );
    await _enterLoginInput(tester);

    await tester.tap(find.text('ログインする'));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('home'), findsNothing);
    expect(find.textContaining('メールアドレスの確認が完了していません'), findsOneWidget);
  });
}

Future<void> _enterLoginInput(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).at(0), 'login@example.com');
  await tester.enterText(find.byType(TextField).at(1), 'password8');
}

String _currentRoutePath(WidgetTester tester) {
  final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
  return app.routeInformationProvider!.value.uri.path;
}

class _FakeAuthRepository implements AuthRepository {
  _FakeAuthRepository({
    this.signInError,
    this.signOutError,
    bool hasActiveSession = false,
    this.clearSessionBeforeSignOutError = false,
    this.preserveSessionOnSuccess = false,
    this.signOutCompleter,
    this.signUpCompleter,
    this.resetPasswordError,
    this.resetPasswordCompleter,
    this.updatePasswordCompleter,
    this.pendingRecovery = false,
    this.refreshExpiredSessionCompleter,
    this.activeSessionExpired = false,
    String? activeUserId,
  })  : _hasActiveSession = hasActiveSession,
        _activeSessionExpired = activeSessionExpired,
        _activeUserId =
            activeUserId ?? (hasActiveSession ? 'recovery-user' : null);

  final Object? signInError;
  final Object? signOutError;
  final bool clearSessionBeforeSignOutError;
  final bool preserveSessionOnSuccess;
  final Completer<void>? signOutCompleter;
  final Completer<AuthSignUpResponse>? signUpCompleter;
  final Object? resetPasswordError;
  final Completer<void>? resetPasswordCompleter;
  final Completer<void>? updatePasswordCompleter;
  bool _hasActiveSession;
  final bool pendingRecovery;
  final Completer<bool>? refreshExpiredSessionCompleter;
  final bool activeSessionExpired;
  bool _activeSessionExpired;
  String sessionId = 'session-1';
  String? _activeUserId;
  int signInCallCount = 0;
  int signOutCallCount = 0;
  int signUpCallCount = 0;
  int resetPasswordCallCount = 0;
  int updatePasswordCallCount = 0;
  String? signUpDisplayName;
  String? signUpEmail;
  String? resetPasswordEmail;
  String? resetPasswordRedirectTo;

  final _authSessionChanges = StreamController<AuthSessionChange>.broadcast();

  @override
  bool get hasActiveSession => _hasActiveSession && !_activeSessionExpired;

  @override
  bool get isActiveSessionExpired => _activeSessionExpired;

  @override
  String? get activeUserId => _activeUserId;

  @override
  String? get activeSessionId => _hasActiveSession ? sessionId : null;

  @override
  Future<bool> hasPendingPasswordRecovery() async =>
      pendingRecovery && hasActiveSession;

  @override
  Future<bool> endPasswordRecovery(
      {required String userId, required String sessionId}) async {
    bool matches() => activeUserId == userId && activeSessionId == sessionId;
    if (!matches()) return true;
    try {
      await signOut();
    } catch (_) {
      // 実Repositoryと同様に、通信結果より対象セッションの残存を優先する。
    }
    return !matches();
  }

  @override
  Future<bool> refreshExpiredSession() async {
    final completed = refreshExpiredSessionCompleter;
    if (completed != null) {
      final result = await completed.future;
      if (result) _activeSessionExpired = false;
      return result && hasActiveSession;
    }
    _activeSessionExpired = false;
    return hasActiveSession;
  }

  @override
  Stream<AuthSessionChange> get authSessionChanges =>
      _authSessionChanges.stream;

  void emitPasswordRecovery({String userId = 'recovery-user'}) {
    _hasActiveSession = true;
    _activeUserId = userId;
    _authSessionChanges.add(
      AuthSessionChange(
        type: AuthSessionChangeType.passwordRecovery,
        userId: userId,
        hasSession: true,
        sessionId: sessionId,
      ),
    );
  }

  void emitSignedOut() {
    _hasActiveSession = false;
    _activeUserId = null;
    _authSessionChanges.add(
      const AuthSessionChange(
        type: AuthSessionChangeType.signedOut,
        userId: null,
        hasSession: false,
      ),
    );
  }

  void emitSessionChange(
      {required String userId,
      bool isPersistedRecovery = false,
      bool isEmailConfirmed = true,
      bool isSessionExpired = false}) {
    _hasActiveSession = true;
    _activeUserId = userId;
    _activeSessionExpired = isSessionExpired;
    _authSessionChanges.add(
      AuthSessionChange(
        type: AuthSessionChangeType.other,
        userId: userId,
        hasSession: true,
        sessionId: sessionId,
        isPersistedRecovery: isPersistedRecovery,
        isEmailConfirmed: isEmailConfirmed,
        isSessionExpired: isSessionExpired,
      ),
    );
  }

  void emitAuthError() {
    _authSessionChanges
        .addError(const AuthException('PKCE verification failed'));
  }

  @override
  Future<AuthSignInResponse> signIn({
    required String email,
    required String password,
  }) async {
    signInCallCount++;
    final failure = signInError;
    if (failure != null) throw failure;
    return const AuthSignInResponse(userId: 'user-1', hasSession: true);
  }

  @override
  Future<void> signOut() async {
    signOutCallCount++;
    await signOutCompleter?.future;
    if (clearSessionBeforeSignOutError) {
      _hasActiveSession = false;
      _activeUserId = null;
    }
    final failure = signOutError;
    if (failure != null) throw failure;
    if (!preserveSessionOnSuccess) {
      _hasActiveSession = false;
      _activeUserId = null;
    }
  }

  @override
  Future<void> resetPasswordForEmail({
    required String email,
    required String redirectTo,
  }) async {
    resetPasswordCallCount++;
    resetPasswordEmail = email;
    resetPasswordRedirectTo = redirectTo;
    await resetPasswordCompleter?.future;
    final failure = resetPasswordError;
    if (failure != null) throw failure;
  }

  @override
  Future<void> updatePassword({required String password}) async {
    updatePasswordCallCount++;
    await updatePasswordCompleter?.future;
  }

  @override
  Future<AuthSignUpResponse> signUp({
    required String displayName,
    required String email,
    required String password,
  }) async {
    signUpCallCount++;
    signUpDisplayName = displayName;
    signUpEmail = email;
    final completer = signUpCompleter;
    if (completer != null) return completer.future;
    return const AuthSignUpResponse(userId: 'new-user', hasSession: false);
  }
}
