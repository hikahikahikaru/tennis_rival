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
    String? activeUserId,
  })  : _hasActiveSession = hasActiveSession,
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
  bool get hasActiveSession => _hasActiveSession;

  @override
  String? get activeUserId => _activeUserId;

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

  void emitSessionChange({required String userId}) {
    _hasActiveSession = true;
    _activeUserId = userId;
    _authSessionChanges.add(
      AuthSessionChange(
        type: AuthSessionChangeType.other,
        userId: userId,
        hasSession: true,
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
