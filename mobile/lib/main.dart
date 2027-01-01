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
import 'repositories/recovery_session_storage.dart';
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
  await _startApplication(initialRouteUri);
}

// 再試行でも復旧判定を含む通常の起動手順を同じ順序で実行する。
Future<void> _startApplication(Uri initialRouteUri) async {
  var authInitializationFailed = false;
  final recoveryStore =
      RecoverySessionStore(namespace: SupabaseConstants.apiUrl);
  final storage = RecoveryAwareLocalStorage(
    delegate: SharedPreferencesLocalStorage(
      persistSessionKey:
          'sb-${Uri.parse(SupabaseConstants.apiUrl).host.split('.').first}-auth-token',
    ),
    recoveryStore: recoveryStore,
    authStates: () => Supabase.instance.client.auth.onAuthStateChange,
  );
  Future<void> retry() async {
    // 初期化途中のSDKを再利用せず、購読を解放してから再実行する。
    await disposeFailedAuthStartup(storage);
    await _startApplication(initialRouteUri);
  }

  try {
    // PKCE復旧URLの解析もこの初期化中に行われる。
    await Supabase.initialize(
      url: SupabaseConstants.apiUrl,
      anonKey: SupabaseConstants.anonKey,
      authOptions: FlutterAuthClientOptions(
        localStorage: storage,
      ),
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
        onRetry: retry,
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
  Session? currentSession() => Supabase.instance.client.auth.currentSession;
  final authService = AuthService(
      repository: SupabaseAuthRepository(
          recoveryStore: recoveryStore, sessionStorage: storage));
  Future<AuthStartupSnapshot> resolve(AuthState? state) => resolveAuthStartup(
        currentSession: currentSession,
        refreshExpiredSession: authService.refreshExpiredSession,
        initialAuthState: state,
        isRecoveryRoute: isResetPasswordReload,
        hasRecoveryError: hasRecoveryError,
        markRecovery: recoveryStore.mark,
        hasPendingRecovery: recoveryStore.contains,
      );
  late AuthStartupSnapshot snapshot;
  try {
    snapshot = await resolve(initialAuthState);
    if (snapshot.isCurrent(currentSession()) &&
        snapshot.session != null &&
        snapshot.session!.user.emailConfirmedAt == null &&
        !snapshot.recoveryVerified) {
      try {
        // 判定したセッションと一致する場合だけ、未確認セッションを破棄する。
        await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
      } catch (_) {
        // 通信に失敗しても、再判定で未確認ユーザーをホームへ進めない。
      }
      snapshot = await resolve(null);
    }
  } catch (_) {
    runApp(AuthStartupErrorApp(
      isPasswordRecoveryError: isResetPasswordReload,
      onRetry: retry,
    ));
    return;
  }
  // ここから画面生成までawaitを挟まず、プリロードにも同じ判定を使う。
  if (!snapshot.preloadIfCurrent(currentSession, _preloadAuthenticatedData)) {
    runApp(AuthStartupErrorApp(
      isPasswordRecoveryError: isResetPasswordReload,
      onRetry: retry,
    ));
    return;
  }

  if (snapshot.blockRestoredSession) {
    // SDKがPKCEパラメータを処理し終えた後にのみ、復旧URLを正規化する。
    replaceBrowserAuthRoute('/reset-password');
  }

  runApp(
    MyApp(
      authService: authService,
      initialUserId: snapshot.userId,
      initialRecoveryUserId: snapshot.recoveryUserId,
      initialRecoverySessionId: snapshot.recoverySessionId,
      initialRecoveryVerified: snapshot.recoveryVerified,
      initialRoutePath:
          snapshot.blockRestoredSession ? '/reset-password' : initialRoutePath,
    ),
  );
}

/// 起動判定は同じセッションの識別子・復旧確認結果をまとめて扱う。
@visibleForTesting
class AuthStartupSnapshot {
  final Session? session;
  final bool recoveryVerified;
  final bool pendingRecovery;
  final bool blockRestoredSession;
  final bool consistent;

  const AuthStartupSnapshot({
    required this.session,
    required this.recoveryVerified,
    required this.pendingRecovery,
    required this.blockRestoredSession,
    this.consistent = true,
  });

  bool isCurrent(Session? current) =>
      consistent && sameAuthSession(session, current);
  String? get userId => consistent &&
          !blockRestoredSession &&
          session?.user.emailConfirmedAt != null &&
          session?.isExpired == false
      ? session!.user.id
      : null;
  String? get recoveryUserId =>
      consistent && pendingRecovery ? session?.user.id : null;
  String? get recoverySessionId =>
      recoveryUserId == null ? null : authSessionId(session);

  bool preloadIfCurrent(
      Session? Function() current, void Function(String) preload) {
    if (!isCurrent(current())) return false;
    final id = userId;
    if (id != null) preload(id);
    return true;
  }
}

@visibleForTesting
Future<AuthStartupSnapshot> resolveAuthStartup({
  required Session? Function() currentSession,
  required Future<bool> Function() refreshExpiredSession,
  required AuthState? initialAuthState,
  required bool isRecoveryRoute,
  required bool hasRecoveryError,
  required Future<void> Function(Session) markRecovery,
  required Future<bool> Function(Session?) hasPendingRecovery,
}) async {
  if (currentSession()?.isExpired == true && !await refreshExpiredSession()) {
    return const AuthStartupSnapshot(
      session: null,
      recoveryVerified: false,
      pendingRecovery: false,
      blockRestoredSession: true,
      consistent: false,
    );
  }
  final session = currentSession();
  AuthStartupSnapshot invalid() => AuthStartupSnapshot(
        session: session,
        recoveryVerified: false,
        pendingRecovery: false,
        blockRestoredSession: true,
        consistent: false,
      );
  final verified = !hasRecoveryError &&
      session != null &&
      initialAuthState?.event == AuthChangeEvent.passwordRecovery &&
      sameAuthSession(session, initialAuthState?.session);
  if (verified) {
    await markRecovery(session);
    if (!sameAuthSession(session, currentSession())) return invalid();
  }
  final pending = await hasPendingRecovery(session);
  if (!sameAuthSession(session, currentSession())) return invalid();
  return AuthStartupSnapshot(
    session: session,
    recoveryVerified: verified,
    pendingRecovery: pending || verified,
    blockRestoredSession:
        isRecoveryRoute || hasRecoveryError || pending || verified,
  );
}

@visibleForTesting
Future<void> disposeFailedAuthStartup(RecoveryAwareLocalStorage storage) async {
  await storage.dispose();
  Supabase? instance;
  try {
    instance = Supabase.instance;
  } on AssertionError {
    // client生成前の失敗ではSDKの破棄対象がまだ存在しない。
    return;
  }
  if (instance.isInitialized) {
    // 破棄に失敗した場合は例外を伝え、部分初期化を成功扱いしない。
    await instance.dispose();
  }
}

/// 起動URLが変わっても、保存済みの復旧セッションからホームを開始しない。
@visibleForTesting
Future<bool> shouldBlockRestoredSession(
  AuthService service, {
  required bool isRecoveryRoute,
  required bool isFreshRecovery,
}) async =>
    isRecoveryRoute ||
    isFreshRecovery ||
    await service.hasPendingPasswordRecovery();

/// Supabaseを利用できない起動失敗時にも表示できる画面。
@visibleForTesting
class AuthStartupErrorApp extends StatefulWidget {
  final bool isPasswordRecoveryError;
  final Future<void> Function()? onRetry;
  final bool isWeb;
  final VoidCallback reloadBrowser;

  const AuthStartupErrorApp({
    super.key,
    required this.isPasswordRecoveryError,
    this.onRetry,
    this.isWeb = kIsWeb,
    this.reloadBrowser = reloadBrowserLocation,
  });

  @override
  State<AuthStartupErrorApp> createState() => _AuthStartupErrorAppState();
}

class _AuthStartupErrorAppState extends State<AuthStartupErrorApp> {
  bool _isRetrying = false;

  Future<void> _retry({bool requestAgain = false}) async {
    if (_isRetrying) return;
    if (widget.isWeb) {
      if (requestAgain) replaceBrowserAuthRoute('/forgot-password');
      widget.reloadBrowser();
      return;
    }
    setState(() => _isRetrying = true);
    try {
      await widget.onRetry?.call();
    } catch (_) {
      // 初期化・破棄の詳細は表示せず、失敗画面から再試行を可能にする。
    } finally {
      if (mounted) setState(() => _isRetrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tennis Rival',
      theme: AppTheme.lightTheme,
      home: widget.isPasswordRecoveryError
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
              onRequestAgainPressed: () => _retry(requestAgain: true),
            )
          : Scaffold(
              appBar: AppBar(title: const Text(AppStrings.appName)),
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSizes.screenPadding),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(AppStrings.authStartupFailed),
                      const SizedBox(height: AppSizes.spacingMedium),
                      ElevatedButton(
                        onPressed: _isRetrying ? null : () => _retry(),
                        child: _isRetrying
                            ? const CircularProgressIndicator()
                            : const Text(AppStrings.retry),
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
  // 復旧リンクだけはPKCEパラメータを含む外側のパスを優先する。
  if (isWeb && browserUri.path == '/reset-password') return browserUri;
  if (isWeb && browserUri.fragment.startsWith('/')) {
    return Uri.parse(browserUri.fragment);
  }
  // hashがない直接アクセスは従来どおり外側の認証パスを利用する。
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
  final String? initialRecoverySessionId;
  final bool initialRecoveryVerified;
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
    this.initialRecoverySessionId,
    this.initialRecoveryVerified = false,
    this.initialRoutePath,
    this.onAuthenticated,
    this.homeBuilder,
    this.passwordResetRedirectUrl,
    this.browserRouteNormalizer,
  });

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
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
    WidgetsBinding.instance.addObserver(this);
    _authService = widget.authService ?? AuthService();
    final initialRoutePath = widget.initialRoutePath ??
        Uri.parse(
          WidgetsBinding.instance.platformDispatcher.defaultRouteName,
        ).path;
    final isResetPasswordReload = initialRoutePath == '/reset-password';
    _currentUserId =
        isResetPasswordReload || widget.initialRecoveryUserId != null
            ? null
            : widget.initialUserId;
    _routerDelegate = _AppRouterDelegate(
      initialUserId: _currentUserId,
      initialRecoveryUserId: widget.initialRecoveryUserId,
      initialRecoverySessionId: widget.initialRecoverySessionId ??
          (widget.initialRecoveryUserId != null
              ? _authService.activeSessionId
              : null),
      initialRecoveryVerified: widget.initialRecoveryVerified,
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
      _routerDelegate.activatePasswordRecovery(userId, change.sessionId,
          verified: change.sessionId != null &&
              change.sessionId == _authService.activeSessionId &&
              userId == _authService.activeUserId);
      return;
    }
    if (change.isPersistedRecovery) {
      if (!_routerDelegate.matchesRecoverySession(
          change.userId, change.sessionId)) {
        setState(() {
          _currentUserId = null;
          _authenticatedUserId = null;
        });
        _routerDelegate.activatePasswordRecovery(
            change.userId!, change.sessionId,
            verified: false);
      }
      return;
    }
    if (_routerDelegate.hasPasswordRecovery ||
        _routerDelegate.isResetPasswordOpen) {
      if (!change.hasSession ||
          !_routerDelegate.matchesRecoverySession(
              change.userId, change.sessionId)) {
        // signedOutや別ユーザーへの切替を検知した時点で更新権限を失効させる。
        _routerDelegate.invalidatePasswordRecovery();
      }
      return;
    }

    final userId = change.userId;
    if (change.isSessionExpired || _authService.isActiveSessionExpired) {
      if (_currentUserId != null || _authenticatedUserId != null) {
        setState(() {
          _currentUserId = null;
          _authenticatedUserId = null;
        });
        _routerDelegate.setAuthenticatedUser(null);
      }
      return;
    }
    if (userId == null ||
        !change.isAuthenticated ||
        !_authService.hasActiveSession ||
        userId != _authService.activeUserId) {
      if (_currentUserId == null && _authenticatedUserId == null) return;
      setState(() {
        _currentUserId = null;
        _authenticatedUserId = null;
      });
      _routerDelegate.setAuthenticatedUser(null);
      return;
    }

    if (_currentUserId == userId) return;
    setState(() {
      _currentUserId = userId;
      _authenticatedUserId = userId;
    });
    _routerDelegate.setAuthenticatedUser(userId);
    final onAuthenticated = widget.onAuthenticated;
    if (onAuthenticated != null) {
      onAuthenticated(userId);
    } else {
      _preloadAuthenticatedData(userId);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_authSessionSubscription?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    if (_routerDelegate.hasPasswordRecovery ||
        _routerDelegate.isResetPasswordOpen) {
      return;
    }
    if (!_authService.isActiveSessionExpired) return;

    final expectedUserId = _authService.activeUserId;
    final expectedSessionId = _authService.activeSessionId;
    setState(() {
      _currentUserId = null;
      _authenticatedUserId = null;
    });
    _routerDelegate.setAuthenticatedUser(null);
    unawaited(
      _refreshExpiredSessionAfterResume(expectedUserId, expectedSessionId),
    );
  }

  Future<void> _refreshExpiredSessionAfterResume(
    String? expectedUserId,
    String? expectedSessionId,
  ) async {
    bool isExpectedSessionCurrent() =>
        _authService.hasActiveSession &&
        _authService.activeUserId == expectedUserId &&
        _authService.activeSessionId == expectedSessionId;
    try {
      final refreshed = await _authService.refreshExpiredSession();
      if (!mounted ||
          _routerDelegate.hasPasswordRecovery ||
          _routerDelegate.isResetPasswordOpen ||
          !isExpectedSessionCurrent()) {
        return;
      }
      if (refreshed || _authService.hasActiveSession) {
        // 同じSessionが別経路で更新済みなら、tokenRefreshedイベントによる復元を待つ。
        return;
      }
    } catch (_) {
      if (!mounted ||
          _routerDelegate.hasPasswordRecovery ||
          _routerDelegate.isResetPasswordOpen ||
          !isExpectedSessionCurrent()) {
        return;
      }
    }
    setState(() {
      _currentUserId = null;
      _authenticatedUserId = null;
    });
    _routerDelegate.setAuthenticatedUser(null);
  }

  Future<LoginSubmissionResult> _signIn({
    required String email,
    required String password,
  }) async {
    final result = await _authService.signIn(email: email, password: password);
    if (result.isSuccess) {
      if (_routerDelegate.hasPasswordRecovery ||
          await _authService.hasPendingPasswordRecovery()) {
        // 別タブの復旧開始と競合しても、通常ログインの完了通知を出さない。
        return const LoginSubmissionResult(
            LoginSubmissionStatus.unexpectedError);
      }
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
    final recoveryUserId = _routerDelegate.recoveryUserId;
    final recoverySessionId = _routerDelegate.recoverySessionId;
    if (!_routerDelegate.isRecoverySessionValid ||
        !_routerDelegate.matchesRecoverySession(
            _authService.activeUserId, _authService.activeSessionId)) {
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
    if (!mounted ||
        !_routerDelegate.matchesRecoverySession(
            recoveryUserId, recoverySessionId) ||
        !_routerDelegate.matchesRecoverySession(
            _authService.activeUserId, _authService.activeSessionId)) {
      // 通信中に別の復旧や通常ログインへ切り替わった場合、そのセッションには触れない。
      return const PasswordUpdateResult(
          status: PasswordUpdateStatus.sessionInvalid,
          message: AppStrings.resetPasswordInvalidLink);
    }
    if (!result.isSuccess) {
      if (result.status == PasswordUpdateStatus.sessionInvalid) {
        _routerDelegate.invalidatePasswordRecovery();
      }
      return result;
    }

    // 更新後の復旧セッションを端末から破棄できた場合だけ完了として扱う。
    if (!await _endPasswordRecovery()) {
      return const PasswordUpdateResult(
        status: PasswordUpdateStatus.authError,
        message: AppStrings.resetPasswordFailed,
      );
    }
    if (!mounted ||
        !_routerDelegate.matchesRecoverySession(
            recoveryUserId, recoverySessionId)) {
      return const PasswordUpdateResult(
          status: PasswordUpdateStatus.sessionInvalid,
          message: AppStrings.resetPasswordInvalidLink);
    }
    return result;
  }

  Future<void> _requestPasswordResetAgain() async {
    final userId = _routerDelegate.recoveryUserId;
    final sessionId = _routerDelegate.recoverySessionId;
    // 再申請画面へ移る前に、復旧用セッションを端末から確実に破棄する。
    final ended = await _endPasswordRecovery();
    if (!mounted ||
        userId != _routerDelegate.recoveryUserId ||
        sessionId != _routerDelegate.recoverySessionId) {
      return;
    }
    if (!ended) {
      _routerDelegate.invalidatePasswordRecovery();
      return;
    }
    _routerDelegate.openForgotPasswordFromReset();
  }

  Future<bool> _endPasswordRecovery() async {
    final userId = _routerDelegate.recoveryUserId;
    final sessionId = _routerDelegate.recoverySessionId;
    if (userId == null) return true;
    // 識別不能なセッションは破棄対象を推測せず、離脱を許可しない。
    if (sessionId == null) return !_authService.hasActiveSession;
    try {
      return await _authService.endPasswordRecovery(
          userId: userId, sessionId: sessionId);
    } catch (_) {
      return false;
    }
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
    if (userId == null ||
        _routerDelegate.hasPasswordRecovery ||
        _routerDelegate.isResetPasswordOpen) {
      return;
    }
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
      hasPendingRecoverySession: _routerDelegate.hasPasswordRecovery,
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
    required String? initialRecoverySessionId,
    required bool initialRecoveryVerified,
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
        _recoveryUserId = initialRecoveryUserId,
        _recoverySessionId = initialRecoverySessionId,
        _recoveryVerified = initialRecoveryVerified;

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
  String? _recoverySessionId;
  bool _recoveryVerified;

  bool get isRecoverySessionValid =>
      _recoveryVerified &&
      _recoveryUserId != null &&
      _recoverySessionId != null;

  bool get hasPasswordRecovery => _recoveryUserId != null;

  bool get isResetPasswordOpen => _isResetPasswordOpen;

  String? get recoveryUserId => _recoveryUserId;

  String? get recoverySessionId => _recoverySessionId;

  bool matchesRecoverySession(String? userId, String? sessionId) =>
      _recoveryUserId != null &&
      _recoveryUserId == userId &&
      _recoverySessionId != null &&
      _recoverySessionId == sessionId;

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

  void activatePasswordRecovery(String userId, String? sessionId,
      {required bool verified}) {
    _userId = null;
    _isSignUpOpen = false;
    _isForgotPasswordOpen = false;
    _isResetPasswordOpen = true;
    _recoveryUserId = userId;
    _recoverySessionId = sessionId;
    _recoveryVerified = verified;
    notifyListeners();
  }

  void invalidatePasswordRecovery({bool showResetScreen = false}) {
    // 更新権限を失っても、セッション破棄の確認が済むまで離脱ロックは保持する。
    _recoveryVerified = false;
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
    _recoverySessionId = null;
    _recoveryVerified = false;
    _isResetPasswordOpen = false;
    _isResetPasswordSubmitting = false;
    notifyListeners();
    onAuthRouteReplaced('/login');
  }

  void openForgotPasswordFromReset() {
    // 再申請コールバック自身が離脱ロックを保持したまま、安全な遷移だけを実行する。
    _recoveryUserId = null;
    _recoverySessionId = null;
    _recoveryVerified = false;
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
    _recoverySessionId = null;
    _recoveryVerified = false;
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
            canPop: !hasPasswordRecovery && !_isResetPasswordSubmitting,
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
          // ページ削除通知だけを復旧完了の根拠にしない。
          if (_isResetPasswordSubmitting || hasPasswordRecovery) return;
          Router.neglect(context, completePasswordRecovery);
        }
      },
    );
  }
}
