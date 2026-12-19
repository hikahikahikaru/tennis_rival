import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'constants/app_strings.dart';
import 'constants/app_sizes.dart';
import 'constants/app_theme.dart';
import 'constants/supabase_constants.dart';
import 'navigation/browser_history.dart';
import 'repositories/auth_repository.dart';
import 'screens/forgot_password_screen.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'screens/reset_password_screen.dart';
import 'screens/sign_up_screen.dart';
import 'services/auth_service.dart';
import 'services/match_history_service.dart';
import 'services/opponent_service.dart';

Future<void> main() async {
  // Flutterの初期化処理を確実に行う
  WidgetsFlutterBinding.ensureInitialized();

  final initialRouteUri = resolveInitialRouteUri(
    browserUri: Uri.base,
    defaultRouteUri: Uri.parse(
      WidgetsBinding.instance.platformDispatcher.defaultRouteName,
    ),
    isWeb: kIsWeb,
  );
  var authInitializationFailed = false;
  try {
    // PKCE復旧URLの解析もこの初期化中に行われる。
    await Supabase.initialize(
      url: SupabaseConstants.apiUrl,
      anonKey: SupabaseConstants.anonKey,
    );
  } catch (_) {
    // 部分初期化されたclientを使わず、専用画面で安全に停止する。
    authInitializationFailed = true;
  }

  final initialRoutePath = initialRouteUri.path;
  final hasRecoveryError = hasPasswordRecoveryError(initialRouteUri);
  final isPasswordRecoveryRequest = initialRoutePath == '/reset-password';

  if (authInitializationFailed) {
    runApp(
      AuthStartupErrorApp(
        isPasswordRecoveryError: isPasswordRecoveryRequest || hasRecoveryError,
      ),
    );
    return;
  }

  // PKCE検証失敗で初期イベントが例外になっても、白画面にせず無効リンクとして起動する。
  final initialAuthState = await readInitialAuthState(
    Supabase.instance.client.auth.onAuthStateChange.first,
  );
  final isResetPasswordReload =
      initialRoutePath == '/reset-password' || hasRecoveryError;
  final isPasswordRecovery = !hasRecoveryError &&
      initialAuthState?.event == AuthChangeEvent.passwordRecovery &&
      initialAuthState?.session != null;
  final currentSession = Supabase.instance.client.auth.currentSession;
  final isEmailConfirmed = currentSession?.user.emailConfirmedAt != null;
  final currentUserId =
      isEmailConfirmed && !isPasswordRecovery && !isResetPasswordReload
          ? currentSession!.user.id
          : null;
  if (currentSession != null && !isEmailConfirmed && !isPasswordRecovery) {
    try {
      // 復元された未確認セッションを破棄し、起動時もログイン画面から開始する。
      await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
    } catch (_) {
      // 破棄通信に失敗してもホームへは進めず、安全側の未ログイン表示を維持する。
    }
  }
  if (currentUserId != null) {
    // 未認証時にはRLSで失敗するユーザー依存通信を開始しない。
    _preloadAuthenticatedData(currentUserId);
  }

  if (isResetPasswordReload) {
    // SDKがPKCEパラメータを処理し終えた後にのみ、復旧URLを正規化する。
    replaceBrowserAuthRoute('/reset-password');
  }

  runApp(
    MyApp(
      initialUserId: currentUserId,
      initialRecoveryUserId:
          isPasswordRecovery ? initialAuthState!.session!.user.id : null,
      initialRoutePath:
          isResetPasswordReload ? '/reset-password' : initialRoutePath,
    ),
  );
}

/// Supabaseを利用できない起動失敗時にも表示できる画面。
@visibleForTesting
class AuthStartupErrorApp extends StatelessWidget {
  final bool isPasswordRecoveryError;

  const AuthStartupErrorApp({
    super.key,
    required this.isPasswordRecoveryError,
  });

  void _retryPasswordReset() {
    replaceBrowserAuthRoute('/forgot-password');
    reloadBrowserLocation();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tennis Rival',
      theme: AppTheme.lightTheme,
      home: isPasswordRecoveryError
          ? ResetPasswordScreen(
              isRecoverySessionValid: false,
              onSubmit: ({
                required password,
                required confirmPassword,
              }) async =>
                  const PasswordUpdateResult(
                status: PasswordUpdateStatus.sessionInvalid,
                message: AppStrings.resetPasswordInvalidLink,
              ),
              onRequestAgainPressed: () async => _retryPasswordReset(),
            )
          : Scaffold(
              appBar: AppBar(title: const Text(AppStrings.appName)),
              body: const Center(
                child: Padding(
                  padding: EdgeInsets.all(AppSizes.screenPadding),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(AppStrings.authStartupFailed),
                      SizedBox(height: AppSizes.spacingMedium),
                      ElevatedButton(
                        onPressed: reloadBrowserLocation,
                        child: Text(AppStrings.retry),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

@visibleForTesting
Uri resolveInitialRouteUri({
  required Uri browserUri,
  required Uri defaultRouteUri,
  required bool isWeb,
}) {
  const browserPathRoutes = {
    '/login',
    '/sign-up',
    '/forgot-password',
    '/reset-password',
  };
  // WebではPKCEのredirect_toがブラウザパスに残るため、hash由来の初期ルートより優先する。
  if (isWeb && browserPathRoutes.contains(browserUri.path)) {
    return browserUri;
  }
  return defaultRouteUri;
}

@visibleForTesting
Future<T?> readInitialAuthState<T>(Future<T> initialState) async {
  try {
    return await initialState;
  } catch (_) {
    // SDKの認証例外は上位で無効な復旧状態として扱う。
    return null;
  }
}

@visibleForTesting
bool hasPasswordRecoveryError(Uri uri) {
  if (uri.path != '/reset-password') return false;
  final parameters = <String, String>{...uri.queryParameters};
  if (uri.fragment.contains('=')) {
    try {
      parameters.addAll(Uri.splitQueryString(uri.fragment));
    } on FormatException {
      // 壊れたfragmentから認証情報を推測せず、パスの判定だけに委ねる。
    }
  }
  return parameters.containsKey('error') ||
      parameters.containsKey('error_code') ||
      parameters.containsKey('error_description');
}

@visibleForTesting
String buildWebPasswordResetRedirectUrl(Uri currentUri) {
  // 現在のオリジンだけを引き継ぎ、Routerのqueryとfragmentは持ち込まない。
  return Uri(
    scheme: currentUri.scheme,
    host: currentUri.host,
    port: currentUri.hasPort ? currentUri.port : null,
    path: '/reset-password',
  ).toString();
}

void _preloadAuthenticatedData(String currentUserId) {
  // 画面描画を待たせず、同じServiceキャッシュをホーム画面から再利用する。
  unawaited(_preloadOpponents(currentUserId));
  unawaited(_preloadMatchHistory(currentUserId));
  unawaited(_preloadCurrentMonthMatches(currentUserId));
}

// HomeScreenと同じServiceを使い、画面描画を待たず最近の試合をキャッシュする。
Future<void> _preloadMatchHistory(String currentUserId) async {
  try {
    await MatchHistoryService.instance.loadRecentMatches(
      currentUserId: currentUserId,
    );
  } catch (e) {
    debugPrint(AppStrings.errorMatchHistoryFetch(e));
  }
}

// 起動月の試合一覧をキャッシュし、戦績画面の初回表示で再利用する。
Future<void> _preloadCurrentMonthMatches(String currentUserId) async {
  final now = DateTime.now();
  try {
    await MatchHistoryService.instance.loadMatchesByMonth(
      currentUserId: currentUserId,
      year: now.year,
      month: now.month,
    );
  } catch (e) {
    debugPrint(AppStrings.errorMatchHistoryFetch(e));
  }
}

// 先読み専用のエラー握りつぶし。失敗時の再試行導線はOpponentPickerSheet側に委ねる。
Future<void> _preloadOpponents(String currentUserId) async {
  try {
    await OpponentService.instance.loadOpponents(
      currentUserId: currentUserId,
    );
  } catch (e) {
    debugPrint(AppStrings.errorOpponentFetch(e));
  }
}

class MyApp extends StatefulWidget {
  final AuthService? authService;
  final String? initialUserId;
  final String? initialRecoveryUserId;
  final String? initialRoutePath;
  final void Function(String userId)? onAuthenticated;
  final Widget Function(
    String userId,
    HomeLogoutCallback onLogout,
  )? homeBuilder;
  final String? passwordResetRedirectUrl;
  final void Function(String routePath)? browserRouteNormalizer;

  const MyApp({
    super.key,
    this.authService,
    this.initialUserId,
    this.initialRecoveryUserId,
    this.initialRoutePath,
    this.onAuthenticated,
    this.homeBuilder,
    this.passwordResetRedirectUrl,
    this.browserRouteNormalizer,
  });

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late final AuthService _authService;
  late final _AppRouterDelegate _routerDelegate;
  late final _GuardedRouteInformationProvider _routeInformationProvider;
  StreamSubscription<AuthSessionChange>? _authSessionSubscription;
  String? _currentUserId;
  String? _authenticatedUserId;
  String? _loginNotice;

  @override
  void initState() {
    super.initState();
    _authService = widget.authService ?? AuthService();
    final initialRoutePath = widget.initialRoutePath ??
        Uri.parse(
          WidgetsBinding.instance.platformDispatcher.defaultRouteName,
        ).path;
    final isResetPasswordReload = initialRoutePath == '/reset-password';
    _currentUserId = isResetPasswordReload ? null : widget.initialUserId;
    _routerDelegate = _AppRouterDelegate(
      initialUserId: _currentUserId,
      initialRecoveryUserId: widget.initialRecoveryUserId,
      initialResetPasswordOpen: isResetPasswordReload,
      loginBuilder: _buildLoginScreen,
      signUpBuilder: _buildSignUpScreen,
      forgotPasswordBuilder: _buildForgotPasswordScreen,
      resetPasswordBuilder: _buildResetPasswordScreen,
      homeBuilder: _buildHomeScreen,
      onAuthRouteReplaced: _normalizeBrowserAuthRoute,
    );
    _routeInformationProvider = _GuardedRouteInformationProvider(
      initialRouteInformation: RouteInformation(
        uri: Uri.parse(initialRoutePath),
      ),
      shouldReject: _routerDelegate.shouldRejectRouteInformation,
      currentRouteInformation: () => RouteInformation(
        uri: _AppRouteInformationParser.uriFor(
          _routerDelegate.currentConfiguration,
        ),
      ),
    );
    _authSessionSubscription = _authService.authSessionChanges.listen(
      _handleAuthSessionChange,
      onError: _handleAuthSessionError,
    );
  }

  void _handleAuthSessionError(Object _) {
    if (!mounted) return;
    if (_routerDelegate.isResetPasswordOpen) {
      setState(() {
        // 復旧イベントを確認できない場合は更新権限を失効させる。
        _currentUserId = null;
        _authenticatedUserId = null;
      });
      _routerDelegate.invalidatePasswordRecovery(showResetScreen: true);
      return;
    }
    if (_authService.hasActiveSession && _currentUserId != null) {
      // 通常ログイン中の一時的な通信エラーでは、有効なセッションと画面を維持する。
      return;
    }
    setState(() {
      // セッションが消失している場合は、保護画面を破棄してログインへ戻す。
      _currentUserId = null;
      _authenticatedUserId = null;
    });
    _routerDelegate.setAuthenticatedUser(null);
  }

  void _handleAuthSessionChange(AuthSessionChange change) {
    if (!mounted) return;
    if (change.isPasswordRecovery) {
      final userId = change.userId!;
      setState(() {
        // 復旧セッションは通常ログインとして扱わず、ホームとプリロードを停止する。
        _currentUserId = null;
        _authenticatedUserId = null;
      });
      _routerDelegate.activatePasswordRecovery(userId);
      return;
    }
    if (_routerDelegate.hasPasswordRecovery &&
        (!change.hasSession ||
            !_routerDelegate.matchesRecoveryUser(change.userId))) {
      // signedOutや別ユーザーへの切替を検知した時点で更新権限を失効させる。
      _routerDelegate.invalidatePasswordRecovery();
    }
  }

  @override
  void dispose() {
    unawaited(_authSessionSubscription?.cancel());
    super.dispose();
  }

  Future<LoginSubmissionResult> _signIn({
    required String email,
    required String password,
  }) async {
    final result = await _authService.signIn(email: email, password: password);
    if (result.isSuccess) {
      _authenticatedUserId = result.userId;
      return const LoginSubmissionResult(LoginSubmissionStatus.completed);
    }

    return LoginSubmissionResult(switch (result.status) {
      AuthenticationStatus.networkError => LoginSubmissionStatus.networkError,
      AuthenticationStatus.unknownError =>
        LoginSubmissionStatus.unexpectedError,
      // 成功は上のisSuccess分岐だけで処理し、失敗経路から遷移させない。
      AuthenticationStatus.authenticated =>
        LoginSubmissionStatus.unexpectedError,
      AuthenticationStatus.validationError ||
      AuthenticationStatus.invalidCredentials =>
        LoginSubmissionStatus.failed,
      AuthenticationStatus.emailNotConfirmed =>
        LoginSubmissionStatus.emailNotConfirmed,
    });
  }

  Future<SignUpSubmissionResult> _signUp({
    required String displayName,
    required String email,
    required String password,
    required String confirmPassword,
  }) async {
    final result = await _authService.signUp(
      displayName: displayName,
      email: email,
      password: password,
      confirmPassword: confirmPassword,
    );
    return SignUpSubmissionResult(switch (result.status) {
      AccountRegistrationStatus.emailConfirmationRequired =>
        SignUpSubmissionStatus.emailConfirmationRequired,
      AccountRegistrationStatus.authenticated =>
        SignUpSubmissionStatus.completed,
      AccountRegistrationStatus.networkError =>
        SignUpSubmissionStatus.networkError,
      AccountRegistrationStatus.validationError ||
      AccountRegistrationStatus.authError ||
      AccountRegistrationStatus.unknownError =>
        SignUpSubmissionStatus.failed,
    });
  }

  Future<PasswordResetRequestResult> _requestPasswordReset({
    required String email,
  }) {
    final redirectUrl = widget.passwordResetRedirectUrl ??
        (kIsWeb ? buildWebPasswordResetRedirectUrl(Uri.base) : null);
    if (redirectUrl == null) {
      // モバイルのDeep Link仕様が確定するまでは、推測したURLをAuthへ渡さない。
      return Future.value(
        const PasswordResetRequestResult(
          status: PasswordResetRequestStatus.authError,
          message: AppStrings.forgotPasswordFailed,
        ),
      );
    }
    return _authService.requestPasswordReset(
      email: email,
      redirectTo: redirectUrl,
    );
  }

  Future<PasswordUpdateResult> _updateRecoveredPassword({
    required String password,
    required String confirmPassword,
  }) async {
    if (!_routerDelegate.isRecoverySessionValid ||
        !_routerDelegate.matchesRecoveryUser(_authService.activeUserId)) {
      _routerDelegate.invalidatePasswordRecovery();
      return const PasswordUpdateResult(
        status: PasswordUpdateStatus.sessionInvalid,
        message: AppStrings.resetPasswordInvalidLink,
      );
    }
    final result = await _authService.updatePassword(
      password: password,
      confirmPassword: confirmPassword,
    );
    if (!result.isSuccess) {
      if (result.status == PasswordUpdateStatus.sessionInvalid) {
        _routerDelegate.invalidatePasswordRecovery();
      }
      return result;
    }

    // 更新後の復旧セッションを端末から破棄できた場合だけ完了として扱う。
    await _authService.signOut();
    if (_authService.hasActiveSession) {
      return const PasswordUpdateResult(
        status: PasswordUpdateStatus.authError,
        message: AppStrings.resetPasswordFailed,
      );
    }
    return result;
  }

  Future<void> _requestPasswordResetAgain() async {
    // 再申請画面へ移る前に、復旧用セッションを端末から確実に破棄する。
    await _authService.signOut();
    if (_authService.hasActiveSession) {
      _routerDelegate.invalidatePasswordRecovery();
      return;
    }
    _routerDelegate.openForgotPasswordFromReset();
  }

  void _normalizeBrowserAuthRoute(String routePath) {
    final normalizer = widget.browserRouteNormalizer;
    if (normalizer != null) {
      normalizer(routePath);
      return;
    }
    replaceBrowserAuthRoute(routePath);
  }

  void _completeSignIn() {
    final userId = _authenticatedUserId;
    if (userId == null) return;
    setState(() {
      _currentUserId = userId;
      _loginNotice = null;
    });
    _routerDelegate.setAuthenticatedUser(userId);
    final onAuthenticated = widget.onAuthenticated;
    if (onAuthenticated != null) {
      onAuthenticated(userId);
    } else {
      _preloadAuthenticatedData(userId);
    }
  }

  Future<String?> _signOut() async {
    final result = await _authService.signOut();
    // SDKは通信エラーでもローカルセッションを先に消す場合があるため、実状態を優先する。
    final isSignedOut = !_authService.hasActiveSession;
    if (isSignedOut) {
      if (!mounted) return null;
      // ルート表示を置き換え、ログアウト前のホームをNavigatorスタックへ残さない。
      setState(() {
        _currentUserId = null;
        _authenticatedUserId = null;
        _loginNotice =
            result.isSuccess ? null : AppStrings.logoutSessionWarning;
      });
      _routerDelegate.setAuthenticatedUser(null);
      return null;
    }
    // 成功応答でもセッションが残る場合は、完了とせずホームに留める。
    return result.message.isEmpty ? AppStrings.logoutFailed : result.message;
  }

  @override
  Widget build(BuildContext context) {
    final userId = _currentUserId;
    return MaterialApp.router(
      // 認証境界を越えたときNavigatorも作り直し、保護画面の履歴を破棄する。
      key: ValueKey(
          userId == null ? 'unauthenticated' : 'authenticated:$userId'),
      title: 'Tennis Rival',
      theme: AppTheme.lightTheme,
      routeInformationProvider: _routeInformationProvider,
      routeInformationParser: const _AppRouteInformationParser(),
      routerDelegate: _routerDelegate,
    );
  }

  Widget _buildLoginScreen(BuildContext context) {
    return LoginScreen(
      onSubmit: _signIn,
      onLoginSucceeded: _completeSignIn,
      onSignUpPressed: () {
        // URL変更を明示的なナビゲーションとしてブラウザ履歴へ追加する。
        Router.navigate(context, _routerDelegate.openSignUp);
      },
      onForgotPasswordPressed: () {
        Router.navigate(context, _routerDelegate.openForgotPassword);
      },
      noticeMessage: _loginNotice,
    );
  }

  Widget _buildForgotPasswordScreen(BuildContext context) {
    return ForgotPasswordScreen(
      onSubmit: _requestPasswordReset,
      onSubmissionStateChanged: _routerDelegate.setForgotPasswordSubmitting,
      onLoginPressed: () {
        // 戻る導線では現在の履歴を置換し、不要な往復履歴を増やさない。
        Router.neglect(context, _routerDelegate.closeForgotPassword);
      },
    );
  }

  Widget _buildResetPasswordScreen(BuildContext context) {
    return ResetPasswordScreen(
      isRecoverySessionValid: _routerDelegate.isRecoverySessionValid,
      onSubmit: _updateRecoveredPassword,
      onSubmissionStateChanged: _routerDelegate.setResetPasswordSubmitting,
      onPasswordUpdated: () {
        // 古い復旧URLへ戻っても再更新できないよう権限を消費してログインへ戻す。
        Router.neglect(context, _routerDelegate.completePasswordRecovery);
      },
      onRequestAgainPressed: _requestPasswordResetAgain,
    );
  }

  Widget _buildSignUpScreen(BuildContext context) {
    return SignUpScreen(
      onSubmit: _signUp,
      onSubmissionStateChanged: _routerDelegate.setSignUpSubmitting,
      onLoginPressed: () {
        // 画面内の戻る導線では現在の履歴を置換し、往復で履歴を増やさない。
        Router.neglect(context, _routerDelegate.closeSignUp);
      },
    );
  }

  Widget _buildHomeScreen(BuildContext context, String userId) {
    return widget.homeBuilder?.call(userId, _signOut) ??
        HomeScreen(currentUserId: userId, onLogout: _signOut);
  }
}

enum _AppRoutePath { login, signUp, forgotPassword, resetPassword, home }

class _AppRouteInformationParser extends RouteInformationParser<_AppRoutePath> {
  const _AppRouteInformationParser();

  static Uri uriFor(_AppRoutePath path) => switch (path) {
        _AppRoutePath.login => Uri(path: '/login'),
        _AppRoutePath.signUp => Uri(path: '/sign-up'),
        _AppRoutePath.forgotPassword => Uri(path: '/forgot-password'),
        _AppRoutePath.resetPassword => Uri(path: '/reset-password'),
        _AppRoutePath.home => Uri(path: '/'),
      };

  @override
  Future<_AppRoutePath> parseRouteInformation(
    RouteInformation routeInformation,
  ) async {
    return switch (routeInformation.uri.path) {
      '/sign-up' => _AppRoutePath.signUp,
      '/forgot-password' => _AppRoutePath.forgotPassword,
      '/reset-password' => _AppRoutePath.resetPassword,
      '/' => _AppRoutePath.home,
      _ => _AppRoutePath.login,
    };
  }

  @override
  RouteInformation restoreRouteInformation(_AppRoutePath configuration) {
    return RouteInformation(uri: uriFor(configuration));
  }
}

class _GuardedRouteInformationProvider
    extends PlatformRouteInformationProvider {
  _GuardedRouteInformationProvider({
    required super.initialRouteInformation,
    required this.shouldReject,
    required this.currentRouteInformation,
  });

  final bool Function(RouteInformation routeInformation) shouldReject;
  final RouteInformation Function() currentRouteInformation;
  var _historyIndex = 0;
  var _isRestoringRejectedNavigation = false;

  static const _historyIndexKey = 'authHistoryIndex';

  int? _readHistoryIndex(RouteInformation routeInformation) {
    final state = routeInformation.state;
    if (state is! Map) return null;
    return (state[_historyIndexKey] as num?)?.toInt();
  }

  RouteInformation _withHistoryIndex(
    RouteInformation routeInformation,
    int historyIndex,
  ) {
    return RouteInformation(
      uri: routeInformation.uri,
      state: <String, Object?>{_historyIndexKey: historyIndex},
    );
  }

  @override
  void routerReportsNewRouteInformation(
    RouteInformation routeInformation, {
    RouteInformationReportingType type = RouteInformationReportingType.none,
  }) {
    if (type == RouteInformationReportingType.navigate) {
      _historyIndex++;
    }
    super.routerReportsNewRouteInformation(
      _withHistoryIndex(routeInformation, _historyIndex),
      type: type,
    );
  }

  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) {
    if (shouldReject(routeInformation)) {
      if (_isRestoringRejectedNavigation) return Future<bool>.value(true);

      final targetIndex = _readHistoryIndex(routeInformation);
      final delta = targetIndex == null ? 0 : _historyIndex - targetIndex;
      final restored = delta != 0 && restoreBrowserHistoryBy(delta);
      if (restored) {
        // 復旧先のpopstateを待ち、同じ戻る要求の連続処理を防止する。
        _isRestoringRejectedNavigation = true;
      } else {
        // 非Webや履歴番号がない直接URL変更では、現在のURLで置換する。
        routerReportsNewRouteInformation(
          currentRouteInformation(),
          type: RouteInformationReportingType.neglect,
        );
      }
      return Future<bool>.value(true);
    }

    final targetIndex = _readHistoryIndex(routeInformation);
    if (targetIndex != null) {
      _historyIndex = targetIndex;
    }
    _isRestoringRejectedNavigation = false;
    return super.didPushRouteInformation(routeInformation);
  }
}

class _AppRouterDelegate extends RouterDelegate<_AppRoutePath>
    with ChangeNotifier, PopNavigatorRouterDelegateMixin<_AppRoutePath> {
  _AppRouterDelegate({
    required String? initialUserId,
    required String? initialRecoveryUserId,
    required bool initialResetPasswordOpen,
    required this.loginBuilder,
    required this.signUpBuilder,
    required this.forgotPasswordBuilder,
    required this.resetPasswordBuilder,
    required this.homeBuilder,
    required this.onAuthRouteReplaced,
  })  : _userId = initialRecoveryUserId == null && !initialResetPasswordOpen
            ? initialUserId
            : null,
        _isResetPasswordOpen =
            initialRecoveryUserId != null || initialResetPasswordOpen,
        _recoveryUserId = initialRecoveryUserId;

  final WidgetBuilder loginBuilder;
  final WidgetBuilder signUpBuilder;
  final WidgetBuilder forgotPasswordBuilder;
  final WidgetBuilder resetPasswordBuilder;
  final Widget Function(BuildContext context, String userId) homeBuilder;
  final ValueChanged<String> onAuthRouteReplaced;

  @override
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  String? _userId;
  var _isSignUpOpen = false;
  var _isSignUpSubmitting = false;
  var _isForgotPasswordOpen = false;
  var _isForgotPasswordSubmitting = false;
  var _isResetPasswordOpen = false;
  var _isResetPasswordSubmitting = false;
  String? _recoveryUserId;

  bool get isRecoverySessionValid => _recoveryUserId != null;

  bool get hasPasswordRecovery => _recoveryUserId != null;

  bool get isResetPasswordOpen => _isResetPasswordOpen;

  bool matchesRecoveryUser(String? userId) =>
      _recoveryUserId != null && _recoveryUserId == userId;

  @override
  _AppRoutePath get currentConfiguration {
    if (_userId != null) return _AppRoutePath.home;
    if (_isResetPasswordOpen) return _AppRoutePath.resetPassword;
    if (_isForgotPasswordOpen) return _AppRoutePath.forgotPassword;
    return _isSignUpOpen ? _AppRoutePath.signUp : _AppRoutePath.login;
  }

  void openSignUp() {
    // 同一フレーム内で複数回要求されてもページは1枚だけにする。
    if (_userId != null ||
        _isSignUpOpen ||
        _isForgotPasswordOpen ||
        _isResetPasswordOpen) {
      return;
    }
    _isSignUpOpen = true;
    notifyListeners();
  }

  void openForgotPassword() {
    if (_userId != null ||
        _isSignUpOpen ||
        _isForgotPasswordOpen ||
        _isResetPasswordOpen) {
      return;
    }
    _isForgotPasswordOpen = true;
    notifyListeners();
  }

  void closeForgotPassword() {
    if (!_isForgotPasswordOpen || _isForgotPasswordSubmitting) return;
    _isForgotPasswordOpen = false;
    notifyListeners();
    onAuthRouteReplaced('/login');
  }

  void closeSignUp() {
    if (!_isSignUpOpen || _isSignUpSubmitting) return;
    _isSignUpOpen = false;
    notifyListeners();
  }

  void setSignUpSubmitting(bool isSubmitting) {
    _isSignUpSubmitting = isSubmitting;
  }

  void setForgotPasswordSubmitting(bool isSubmitting) {
    _isForgotPasswordSubmitting = isSubmitting;
  }

  void setResetPasswordSubmitting(bool isSubmitting) {
    _isResetPasswordSubmitting = isSubmitting;
  }

  void activatePasswordRecovery(String userId) {
    _userId = null;
    _isSignUpOpen = false;
    _isForgotPasswordOpen = false;
    _isResetPasswordOpen = true;
    _recoveryUserId = userId;
    notifyListeners();
  }

  void invalidatePasswordRecovery({bool showResetScreen = false}) {
    _recoveryUserId = null;
    if (showResetScreen) {
      _userId = null;
      _isSignUpOpen = false;
      _isForgotPasswordOpen = false;
      _isResetPasswordOpen = true;
    }
    notifyListeners();
  }

  void completePasswordRecovery() {
    _recoveryUserId = null;
    _isResetPasswordOpen = false;
    _isResetPasswordSubmitting = false;
    notifyListeners();
    onAuthRouteReplaced('/login');
  }

  void openForgotPasswordFromReset() {
    // 再申請コールバック自身が離脱ロックを保持したまま、安全な遷移だけを実行する。
    _recoveryUserId = null;
    _isResetPasswordOpen = false;
    _isForgotPasswordOpen = true;
    notifyListeners();
    onAuthRouteReplaced('/forgot-password');
  }

  void setAuthenticatedUser(String? userId) {
    _userId = userId;
    _isSignUpOpen = false;
    _isSignUpSubmitting = false;
    _isForgotPasswordOpen = false;
    _isForgotPasswordSubmitting = false;
    _isResetPasswordOpen = false;
    _isResetPasswordSubmitting = false;
    _recoveryUserId = null;
    notifyListeners();
  }

  bool shouldRejectRouteInformation(RouteInformation routeInformation) {
    final path = routeInformation.uri.path;
    return (_recoveryUserId != null && path != '/reset-password') ||
        (_isSignUpOpen && _isSignUpSubmitting && path != '/sign-up') ||
        (_isForgotPasswordOpen &&
            _isForgotPasswordSubmitting &&
            path != '/forgot-password') ||
        (_isResetPasswordOpen &&
            _isResetPasswordSubmitting &&
            path != '/reset-password');
  }

  @override
  Future<void> setNewRoutePath(_AppRoutePath configuration) async {
    if (_recoveryUserId != null &&
        configuration != _AppRoutePath.resetPassword) {
      // 復旧セッション中は通常ログイン画面との並行操作を許可しない。
      _isResetPasswordOpen = true;
      return;
    }
    if (_userId != null) {
      _isSignUpOpen = false;
      _isForgotPasswordOpen = false;
      return;
    }
    if (_isResetPasswordOpen &&
        _isResetPasswordSubmitting &&
        configuration != _AppRoutePath.resetPassword) {
      return;
    }
    if (_isSignUpOpen &&
        _isSignUpSubmitting &&
        configuration != _AppRoutePath.signUp) {
      return;
    }
    if (_isForgotPasswordOpen &&
        _isForgotPasswordSubmitting &&
        configuration != _AppRoutePath.forgotPassword) {
      return;
    }
    final wasForgotPasswordOpen = _isForgotPasswordOpen;
    final wasResetPasswordOpen = _isResetPasswordOpen;
    _isSignUpOpen = configuration == _AppRoutePath.signUp;
    _isForgotPasswordOpen = configuration == _AppRoutePath.forgotPassword;
    _isResetPasswordOpen = configuration == _AppRoutePath.resetPassword;
    if (wasResetPasswordOpen && !_isResetPasswordOpen) {
      onAuthRouteReplaced(
        configuration == _AppRoutePath.forgotPassword
            ? '/forgot-password'
            : '/login',
      );
    } else if (wasForgotPasswordOpen && !_isForgotPasswordOpen) {
      onAuthRouteReplaced('/login');
    }
  }

  @override
  Future<bool> popRoute() async {
    if (_recoveryUserId != null && _isResetPasswordOpen) return true;
    if (_isSignUpOpen) {
      if (_isSignUpSubmitting) return true;
      final navigator = navigatorKey.currentState;
      return navigator?.maybePop() ?? false;
    }
    if (_isForgotPasswordOpen) {
      if (_isForgotPasswordSubmitting) return true;
      final navigator = navigatorKey.currentState;
      return navigator?.maybePop() ?? false;
    }
    if (_isResetPasswordOpen) {
      if (_isResetPasswordSubmitting) return true;
      final navigator = navigatorKey.currentState;
      return navigator?.maybePop() ?? false;
    }
    return super.popRoute();
  }

  @override
  Widget build(BuildContext context) {
    final userId = _userId;
    return Navigator(
      key: navigatorKey,
      pages: [
        if (userId == null)
          MaterialPage<void>(
            key: const ValueKey('login'),
            name: '/login',
            child: Builder(builder: loginBuilder),
          )
        else
          MaterialPage<void>(
            key: ValueKey('home:$userId'),
            name: '/',
            child: Builder(builder: (context) => homeBuilder(context, userId)),
          ),
        if (userId == null && _isSignUpOpen)
          MaterialPage<void>(
            key: const ValueKey('sign-up'),
            name: '/sign-up',
            child: Builder(builder: signUpBuilder),
          ),
        if (userId == null && _isForgotPasswordOpen)
          MaterialPage<void>(
            key: const ValueKey('forgot-password'),
            name: '/forgot-password',
            child: Builder(builder: forgotPasswordBuilder),
          ),
        if (userId == null && _isResetPasswordOpen)
          MaterialPage<void>(
            key: const ValueKey('reset-password'),
            name: '/reset-password',
            child: Builder(builder: resetPasswordBuilder),
          ),
      ],
      onDidRemovePage: (page) {
        if (page.name == '/sign-up' && _isSignUpOpen) {
          // AppBarやAndroidの戻る操作も履歴を増やさずログインへ戻す。
          Router.neglect(context, closeSignUp);
          return;
        }
        if (page.name == '/forgot-password' && _isForgotPasswordOpen) {
          Router.neglect(context, closeForgotPassword);
          return;
        }
        if (page.name == '/reset-password' && _isResetPasswordOpen) {
          if (_isResetPasswordSubmitting) return;
          Router.neglect(context, completePasswordRecovery);
        }
      },
    );
  }
}
