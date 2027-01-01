import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/app_strings.dart';
import '../repositories/auth_repository.dart';

enum AccountRegistrationStatus {
  emailConfirmationRequired,
  authenticated,
  validationError,
  authError,
  networkError,
  unknownError,
}

enum AccountRegistrationField {
  displayName,
  email,
  password,
  confirmPassword,
}

enum AuthenticationStatus {
  authenticated,
  validationError,
  invalidCredentials,
  emailNotConfirmed,
  networkError,
  unknownError,
}

/// ログイン画面がSupabase固有型へ依存せず結果を扱うための値。
class AuthenticationResult {
  final AuthenticationStatus status;
  final String message;
  final String? userId;

  const AuthenticationResult({
    required this.status,
    required this.message,
    this.userId,
  });

  bool get isSuccess => status == AuthenticationStatus.authenticated;
}

enum LogoutStatus { signedOut, authError, networkError, unknownError }

enum PasswordResetRequestStatus {
  accepted,
  validationError,
  rateLimited,
  authError,
  networkError,
  unknownError,
}

enum PasswordUpdateStatus {
  updated,
  validationError,
  rateLimited,
  sessionInvalid,
  authError,
  networkError,
  unknownError,
}

enum PasswordResetField { email, password, confirmPassword }

/// 再設定メールの送信結果。アカウントの存在有無は結果から判別できない。
class PasswordResetRequestResult {
  final PasswordResetRequestStatus status;
  final String message;
  final Map<PasswordResetField, String> fieldErrors;

  const PasswordResetRequestResult({
    required this.status,
    required this.message,
    this.fieldErrors = const {},
  });

  bool get isSuccess => status == PasswordResetRequestStatus.accepted;
}

/// 復旧セッションを使ったパスワード更新結果をUIへ渡す値。
class PasswordUpdateResult {
  final PasswordUpdateStatus status;
  final String message;
  final Map<PasswordResetField, String> fieldErrors;

  const PasswordUpdateResult({
    required this.status,
    required this.message,
    this.fieldErrors = const {},
  });

  bool get isSuccess => status == PasswordUpdateStatus.updated;
}

/// ログアウト結果を画面遷移とエラー表示へ安全に渡すための値。
class LogoutResult {
  final LogoutStatus status;
  final String message;

  const LogoutResult({required this.status, required this.message});

  bool get isSuccess => status == LogoutStatus.signedOut;
}

/// 登録画面がSupabase固有型へ依存せず状態を表示するための結果。
class AccountRegistrationResult {
  final AccountRegistrationStatus status;
  final String message;
  final Map<AccountRegistrationField, String> fieldErrors;

  const AccountRegistrationResult({
    required this.status,
    required this.message,
    this.fieldErrors = const {},
  });

  bool get isSuccess =>
      status == AccountRegistrationStatus.emailConfirmationRequired ||
      status == AccountRegistrationStatus.authenticated;
}

/// アカウント登録の入力検証と結果分類を担当するService。
class AuthService {
  static const int minimumPasswordLength = 8;

  final AuthRepository _repository;

  AuthService({AuthRepository? repository})
      : _repository = repository ?? SupabaseAuthRepository();

  /// ログアウト通信の成否とは別に、端末上の認証状態を確認する。
  bool get hasActiveSession => _repository.hasActiveSession;

  bool get isActiveSessionExpired => _repository.isActiveSessionExpired;

  /// 復旧イベントを受けたユーザーと現在のセッションが一致するか確認する。
  String? get activeUserId => _repository.activeUserId;

  String? get activeSessionId => _repository.activeSessionId;

  Future<bool> refreshExpiredSession() => _repository.refreshExpiredSession();

  Future<bool> hasPendingPasswordRecovery() =>
      _repository.hasPendingPasswordRecovery();

  Future<bool> endPasswordRecovery(
          {required String userId, required String sessionId}) =>
      _repository.endPasswordRecovery(userId: userId, sessionId: sessionId);

  /// Routerが復旧リンクの認証完了を判定できるよう、SDK非依存のイベントを公開する。
  Stream<AuthSessionChange> get authSessionChanges =>
      _repository.authSessionChanges;

  Future<PasswordResetRequestResult> requestPasswordReset({
    required String email,
    required String redirectTo,
  }) async {
    final normalizedEmail = email.trim();
    final emailError = _validateEmail(normalizedEmail);
    if (emailError != null) {
      return PasswordResetRequestResult(
        status: PasswordResetRequestStatus.validationError,
        message: _passwordResetInputInvalid,
        fieldErrors: {PasswordResetField.email: emailError},
      );
    }

    try {
      await _repository.resetPasswordForEmail(
        email: normalizedEmail,
        redirectTo: redirectTo,
      );
      return const PasswordResetRequestResult(
        status: PasswordResetRequestStatus.accepted,
        message: _passwordResetRequestAccepted,
      );
    } on AuthRetryableFetchException {
      return const PasswordResetRequestResult(
        status: PasswordResetRequestStatus.networkError,
        message: _passwordResetNetworkError,
      );
    } on AuthException catch (error) {
      if (_isRateLimitError(error.code)) {
        return const PasswordResetRequestResult(
          status: PasswordResetRequestStatus.rateLimited,
          message: _passwordResetRateLimited,
        );
      }
      if (_isAccountExistenceError(error.code)) {
        // 登録有無にかかわらず同じ成功応答にし、第三者による照合を防ぐ。
        return const PasswordResetRequestResult(
          status: PasswordResetRequestStatus.accepted,
          message: _passwordResetRequestAccepted,
        );
      }
      return const PasswordResetRequestResult(
        status: PasswordResetRequestStatus.authError,
        message: _passwordResetRequestFailed,
      );
    } catch (_) {
      return const PasswordResetRequestResult(
        status: PasswordResetRequestStatus.unknownError,
        message: _passwordResetUnexpectedError,
      );
    }
  }

  Future<PasswordUpdateResult> updatePassword({
    required String password,
    required String confirmPassword,
  }) async {
    final fieldErrors = <PasswordResetField, String>{};
    if (password.isEmpty) {
      fieldErrors[PasswordResetField.password] = _passwordRequired;
    } else if (password.length < minimumPasswordLength) {
      fieldErrors[PasswordResetField.password] =
          AppStrings.accountPasswordTooShort;
    }
    if (confirmPassword.isEmpty) {
      fieldErrors[PasswordResetField.confirmPassword] =
          _confirmPasswordRequired;
    } else if (password != confirmPassword) {
      fieldErrors[PasswordResetField.confirmPassword] =
          AppStrings.accountPasswordMismatch;
    }
    if (fieldErrors.isNotEmpty) {
      return PasswordUpdateResult(
        status: PasswordUpdateStatus.validationError,
        message: _passwordResetInputInvalid,
        fieldErrors: fieldErrors,
      );
    }

    try {
      await _repository.updatePassword(password: password);
      return const PasswordUpdateResult(
        status: PasswordUpdateStatus.updated,
        message: _passwordUpdateCompleted,
      );
    } on AuthRetryableFetchException {
      return const PasswordUpdateResult(
        status: PasswordUpdateStatus.networkError,
        message: _passwordResetNetworkError,
      );
    } on AuthException catch (error) {
      if (_isRateLimitError(error.code)) {
        return const PasswordUpdateResult(
          status: PasswordUpdateStatus.rateLimited,
          message: _passwordResetRateLimited,
        );
      }
      if (error is AuthSessionMissingException ||
          const {'session_missing', 'otp_expired'}.contains(error.code)) {
        return const PasswordUpdateResult(
          status: PasswordUpdateStatus.sessionInvalid,
          message: _passwordResetSessionInvalid,
        );
      }
      return const PasswordUpdateResult(
        status: PasswordUpdateStatus.authError,
        message: _passwordUpdateFailed,
      );
    } catch (_) {
      return const PasswordUpdateResult(
        status: PasswordUpdateStatus.unknownError,
        message: _passwordResetUnexpectedError,
      );
    }
  }

  Future<AccountRegistrationResult> signUp({
    required String displayName,
    required String email,
    required String password,
    required String confirmPassword,
  }) async {
    final normalizedDisplayName = displayName.trim();
    final normalizedEmail = email.trim();
    final fieldErrors = _validate(
      displayName: normalizedDisplayName,
      email: normalizedEmail,
      password: password,
      confirmPassword: confirmPassword,
    );
    if (fieldErrors.isNotEmpty) {
      return AccountRegistrationResult(
        status: AccountRegistrationStatus.validationError,
        message: AppStrings.accountRegistrationInputInvalid,
        fieldErrors: fieldErrors,
      );
    }

    try {
      final response = await _repository.signUp(
        displayName: normalizedDisplayName,
        email: normalizedEmail,
        password: password,
      );
      if (response.hasSession) {
        return const AccountRegistrationResult(
          status: AccountRegistrationStatus.authenticated,
          message: AppStrings.accountRegistrationCompleted,
        );
      }
      // userが返ってもsessionがなければ、確認完了前のログイン状態とは扱わない。
      return const AccountRegistrationResult(
        status: AccountRegistrationStatus.emailConfirmationRequired,
        message: AppStrings.accountRegistrationConfirmationPending,
      );
    } on AuthRetryableFetchException {
      // gotrue 2.25.0では通信失敗とHTTP 5xxの双方がこの例外に統一される。
      return const AccountRegistrationResult(
        status: AccountRegistrationStatus.networkError,
        message: AppStrings.accountRegistrationNetworkError,
      );
    } on AuthException {
      // 登録済みメールの有無やAuth内部情報を画面へ露出しない。
      return const AccountRegistrationResult(
        status: AccountRegistrationStatus.authError,
        message: AppStrings.accountRegistrationFailed,
      );
    } catch (_) {
      return const AccountRegistrationResult(
        status: AccountRegistrationStatus.unknownError,
        message: AppStrings.accountRegistrationUnexpectedError,
      );
    }
  }

  Future<AuthenticationResult> signIn({
    required String email,
    required String password,
  }) async {
    final normalizedEmail = email.trim();
    if (normalizedEmail.isEmpty ||
        !_emailPattern.hasMatch(normalizedEmail) ||
        password.isEmpty) {
      return const AuthenticationResult(
        status: AuthenticationStatus.validationError,
        message: AppStrings.authenticationInputInvalid,
      );
    }

    try {
      final response = await _repository.signIn(
        email: normalizedEmail,
        password: password,
      );
      if (!response.hasSession) {
        return const AuthenticationResult(
          status: AuthenticationStatus.unknownError,
          message: AppStrings.authenticationUnexpectedError,
        );
      }
      return AuthenticationResult(
        status: AuthenticationStatus.authenticated,
        message: AppStrings.loginCompleted,
        userId: response.userId,
      );
    } on AuthRetryableFetchException {
      return const AuthenticationResult(
        status: AuthenticationStatus.networkError,
        message: AppStrings.authenticationNetworkError,
      );
    } on AuthException catch (error) {
      switch (error.code) {
        case 'invalid_credentials':
          return const AuthenticationResult(
            status: AuthenticationStatus.invalidCredentials,
            message: AppStrings.authenticationFailed,
          );
        case 'email_not_confirmed':
          return const AuthenticationResult(
            status: AuthenticationStatus.emailNotConfirmed,
            message: AppStrings.authenticationEmailNotConfirmed,
          );
        default:
          // Auth内部の詳細は公開せず、想定外の応答として再試行可能な状態にする。
          return const AuthenticationResult(
            status: AuthenticationStatus.unknownError,
            message: AppStrings.authenticationUnexpectedError,
          );
      }
    } catch (_) {
      return const AuthenticationResult(
        status: AuthenticationStatus.unknownError,
        message: AppStrings.authenticationUnexpectedError,
      );
    }
  }

  Future<LogoutResult> signOut() async {
    try {
      await _repository.signOut();
      return const LogoutResult(
        status: LogoutStatus.signedOut,
        message: '',
      );
    } on AuthRetryableFetchException {
      return const LogoutResult(
        status: LogoutStatus.networkError,
        message: AppStrings.logoutNetworkError,
      );
    } on AuthException {
      return const LogoutResult(
        status: LogoutStatus.authError,
        message: AppStrings.logoutFailed,
      );
    } catch (_) {
      return const LogoutResult(
        status: LogoutStatus.unknownError,
        message: AppStrings.logoutUnexpectedError,
      );
    }
  }

  Map<AccountRegistrationField, String> _validate({
    required String displayName,
    required String email,
    required String password,
    required String confirmPassword,
  }) {
    final errors = <AccountRegistrationField, String>{};
    if (displayName.isEmpty) {
      errors[AccountRegistrationField.displayName] =
          AppStrings.accountDisplayNameRequired;
    }
    if (email.isEmpty) {
      errors[AccountRegistrationField.email] = AppStrings.accountEmailRequired;
    } else if (!_emailPattern.hasMatch(email)) {
      errors[AccountRegistrationField.email] = AppStrings.accountEmailInvalid;
    }
    if (password.length < minimumPasswordLength) {
      errors[AccountRegistrationField.password] =
          AppStrings.accountPasswordTooShort;
    }
    if (password != confirmPassword) {
      errors[AccountRegistrationField.confirmPassword] =
          AppStrings.accountPasswordMismatch;
    }
    return errors;
  }

  String? _validateEmail(String email) {
    if (email.isEmpty) return AppStrings.accountEmailRequired;
    if (!_emailPattern.hasMatch(email)) return AppStrings.accountEmailInvalid;
    return null;
  }

  static bool _isRateLimitError(String? code) => const {
        'over_request_rate_limit',
        'over_email_send_rate_limit',
      }.contains(code);

  static bool _isAccountExistenceError(String? code) => const {
        'user_not_found',
        'email_not_found',
      }.contains(code);

  static const _passwordResetInputInvalid = '入力内容を確認してください';
  static const _passwordResetRequestAccepted =
      '入力したメールアドレスが登録されている場合、パスワード再設定メールを送信しました。';
  static const _passwordResetRequestFailed =
      '再設定メールを送信できませんでした。しばらくしてからもう一度お試しください';
  static const _passwordResetNetworkError = '通信に失敗しました。通信環境を確認してもう一度お試しください';
  static const _passwordResetRateLimited =
      '短時間に送信が繰り返されました。しばらく待ってからもう一度お試しください';
  static const _passwordResetUnexpectedError = 'パスワード再設定中に予期しないエラーが発生しました';
  static const _passwordResetSessionInvalid =
      '再設定リンクが無効または期限切れです。もう一度メールを送信してください';
  static const _passwordRequired = '新しいパスワードを入力してください';
  static const _confirmPasswordRequired = '確認用パスワードを入力してください';
  static const _passwordUpdateCompleted = 'パスワードを変更しました';
  static const _passwordUpdateFailed = 'パスワードを変更できませんでした。入力内容を確認してください';

  static final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
}
