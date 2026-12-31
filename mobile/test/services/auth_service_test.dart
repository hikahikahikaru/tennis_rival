import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/repositories/auth_repository.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('AuthService', () {
    test('normalizes input and returns email confirmation state', () async {
      final repository = _FakeAuthRepository();
      final service = AuthService(repository: repository);

      final result = await service.signUp(
        displayName: '  たけし\t',
        email: '  takeshi@example.com  ',
        password: 'password8',
        confirmPassword: 'password8',
      );

      expect(
          result.status, AccountRegistrationStatus.emailConfirmationRequired);
      expect(result.isSuccess, isTrue);
      expect(
        result.message,
        '登録手続きを受け付けました。確認メールが届いた場合は、メール内のリンクから登録を完了してください。',
      );
      expect(repository.callCount, 1);
      expect(repository.displayName, 'たけし');
      expect(repository.email, 'takeshi@example.com');
      expect(repository.password, 'password8');
    });

    test('returns authenticated state when a session is issued', () async {
      final repository = _FakeAuthRepository(
        response: const AuthSignUpResponse(
          userId: 'user-1',
          hasSession: true,
        ),
      );

      final result = await AuthService(repository: repository).signUp(
        displayName: 'たけし',
        email: 'takeshi@example.com',
        password: 'password8',
        confirmPassword: 'password8',
      );

      expect(result.status, AccountRegistrationStatus.authenticated);
      expect(result.isSuccess, isTrue);
    });

    test('accepts a password with exactly eight characters', () async {
      final repository = _FakeAuthRepository();

      final result = await AuthService(repository: repository).signUp(
        displayName: 'たけし',
        email: 'takeshi@example.com',
        password: '12345678',
        confirmPassword: '12345678',
      );

      expect(result.isSuccess, isTrue);
      expect(repository.callCount, 1);
    });

    final invalidCases = <String, _InvalidInputCase>{
      'rejects an empty display name': const _InvalidInputCase(
        displayName: ' \t\n ',
        expectedField: AccountRegistrationField.displayName,
      ),
      'rejects an empty email': const _InvalidInputCase(
        email: '   ',
        expectedField: AccountRegistrationField.email,
      ),
      'rejects an invalid email format': const _InvalidInputCase(
        email: 'invalid-email',
        expectedField: AccountRegistrationField.email,
      ),
      'rejects a password with seven characters': const _InvalidInputCase(
        password: '1234567',
        confirmPassword: '1234567',
        expectedField: AccountRegistrationField.password,
      ),
      'rejects a mismatched confirmation password': const _InvalidInputCase(
        confirmPassword: 'different8',
        expectedField: AccountRegistrationField.confirmPassword,
      ),
    };

    for (final entry in invalidCases.entries) {
      test('${entry.key} without calling the repository', () async {
        final repository = _FakeAuthRepository();
        final input = entry.value;

        final result = await AuthService(repository: repository).signUp(
          displayName: input.displayName,
          email: input.email,
          password: input.password,
          confirmPassword: input.confirmPassword,
        );

        expect(result.status, AccountRegistrationStatus.validationError);
        expect(result.fieldErrors, contains(input.expectedField));
        expect(repository.callCount, 0);
      });
    }

    test('maps AuthException to a safe registration error', () async {
      const secret = 'registered-email-internal-detail';
      final repository = _FakeAuthRepository(
        error: const AuthException(secret, code: 'user_already_exists'),
      );

      final result = await AuthService(repository: repository).signUp(
        displayName: 'たけし',
        email: 'takeshi@example.com',
        password: 'password8',
        confirmPassword: 'password8',
      );

      expect(result.status, AccountRegistrationStatus.authError);
      expect(result.message, isNot(contains(secret)));
    });

    test('maps a retryable communication failure to a network error', () async {
      final repository = _FakeAuthRepository(
        error: AuthRetryableFetchException(message: 'socket detail'),
      );

      final result = await AuthService(repository: repository).signUp(
        displayName: 'たけし',
        email: 'takeshi@example.com',
        password: 'password8',
        confirmPassword: 'password8',
      );

      expect(result.status, AccountRegistrationStatus.networkError);
      expect(result.message, isNot(contains('socket detail')));
    });

    test('maps a retryable server failure to a network error', () async {
      final repository = _FakeAuthRepository(
        error: AuthRetryableFetchException(
          message: 'service unavailable detail',
          statusCode: '503',
        ),
      );

      final result = await AuthService(repository: repository).signUp(
        displayName: 'たけし',
        email: 'takeshi@example.com',
        password: 'password8',
        confirmPassword: 'password8',
      );

      expect(result.status, AccountRegistrationStatus.networkError);
      expect(result.message, isNot(contains('service unavailable detail')));
    });

    test('does not expose details from an unknown error', () async {
      const secret = 'secret-token-and-password';
      final repository = _FakeAuthRepository(error: Exception(secret));

      final result = await AuthService(repository: repository).signUp(
        displayName: 'たけし',
        email: 'takeshi@example.com',
        password: 'password8',
        confirmPassword: 'password8',
      );

      expect(result.status, AccountRegistrationStatus.unknownError);
      expect(result.message, isNot(contains(secret)));
    });

    test('signs in with a normalized email and returns the user ID', () async {
      final repository = _FakeAuthRepository(
        signInResponse: const AuthSignInResponse(
          userId: 'user-2',
          hasSession: true,
        ),
      );

      final result = await AuthService(repository: repository).signIn(
        email: '  login@example.com  ',
        password: 'password8',
      );

      expect(result.status, AuthenticationStatus.authenticated);
      expect(result.userId, 'user-2');
      expect(repository.signInEmail, 'login@example.com');
      expect(repository.signInCallCount, 1);
    });

    test('does not call sign in for invalid input', () async {
      final repository = _FakeAuthRepository();

      final result = await AuthService(repository: repository).signIn(
        email: 'invalid-email',
        password: '',
      );

      expect(result.status, AuthenticationStatus.validationError);
      expect(repository.signInCallCount, 0);
    });

    test('does not authenticate when the repository reports no session',
        () async {
      final repository = _FakeAuthRepository(
        signInResponse: const AuthSignInResponse(
          userId: 'user-2',
          hasSession: false,
        ),
      );

      final result = await AuthService(repository: repository).signIn(
        email: 'login@example.com',
        password: 'password8',
      );

      expect(result.status, AuthenticationStatus.unknownError);
      expect(result.isSuccess, isFalse);
    });

    test('classifies credential, confirmation, and unexpected auth errors',
        () async {
      final invalidRepository = _FakeAuthRepository(
        signInError:
            const AuthException('invalid', code: 'invalid_credentials'),
      );
      final unconfirmedRepository = _FakeAuthRepository(
        signInError:
            const AuthException('unconfirmed', code: 'email_not_confirmed'),
      );
      final unexpectedRepository = _FakeAuthRepository(
        signInError: const AuthException(
          'invalid response detail',
          code: 'invalid_auth_response',
        ),
      );

      final invalid = await AuthService(repository: invalidRepository).signIn(
        email: 'login@example.com',
        password: 'password8',
      );
      final unconfirmed =
          await AuthService(repository: unconfirmedRepository).signIn(
        email: 'login@example.com',
        password: 'password8',
      );
      final unexpected =
          await AuthService(repository: unexpectedRepository).signIn(
        email: 'login@example.com',
        password: 'password8',
      );

      expect(invalid.status, AuthenticationStatus.invalidCredentials);
      expect(unconfirmed.status, AuthenticationStatus.emailNotConfirmed);
      expect(unconfirmed.isSuccess, isFalse);
      expect(unexpected.status, AuthenticationStatus.unknownError);
      expect(unexpected.message, isNot(contains('invalid response detail')));
    });

    test('classifies retryable and unknown sign in failures safely', () async {
      final networkRepository = _FakeAuthRepository(
        signInError: AuthRetryableFetchException(message: 'socket secret'),
      );
      final unknownRepository = _FakeAuthRepository(
        signInError: Exception('token secret'),
      );

      final network = await AuthService(repository: networkRepository).signIn(
        email: 'login@example.com',
        password: 'password8',
      );
      final unknown = await AuthService(repository: unknownRepository).signIn(
        email: 'login@example.com',
        password: 'password8',
      );

      expect(network.status, AuthenticationStatus.networkError);
      expect(network.message, isNot(contains('socket secret')));
      expect(unknown.status, AuthenticationStatus.unknownError);
      expect(unknown.message, isNot(contains('token secret')));
    });

    test('signs out and classifies logout failures', () async {
      final successRepository = _FakeAuthRepository();
      final networkRepository = _FakeAuthRepository(
        signOutError: AuthRetryableFetchException(message: 'offline'),
      );
      final authRepository = _FakeAuthRepository(
        signOutError: const AuthException('denied'),
      );

      final success =
          await AuthService(repository: successRepository).signOut();
      final network =
          await AuthService(repository: networkRepository).signOut();
      final auth = await AuthService(repository: authRepository).signOut();

      expect(success.status, LogoutStatus.signedOut);
      expect(successRepository.signOutCallCount, 1);
      expect(network.status, LogoutStatus.networkError);
      expect(auth.status, LogoutStatus.authError);
    });

    group('password reset', () {
      test('normalizes email and forwards the redirect URL', () async {
        final repository = _FakeAuthRepository();

        final result =
            await AuthService(repository: repository).requestPasswordReset(
          email: '  takeshi@example.com  ',
          redirectTo: 'https://app.example.com/reset-password',
        );

        expect(result.status, PasswordResetRequestStatus.accepted);
        expect(repository.resetPasswordCallCount, 1);
        expect(repository.resetPasswordEmail, 'takeshi@example.com');
        expect(
          repository.resetPasswordRedirectTo,
          'https://app.example.com/reset-password',
        );
      });

      for (final input in ['', 'invalid-email']) {
        test('rejects invalid reset email "$input" without a request',
            () async {
          final repository = _FakeAuthRepository();

          final result =
              await AuthService(repository: repository).requestPasswordReset(
            email: input,
            redirectTo: 'https://app.example.com/reset-password',
          );

          expect(result.status, PasswordResetRequestStatus.validationError);
          expect(result.fieldErrors, contains(PasswordResetField.email));
          expect(repository.resetPasswordCallCount, 0);
        });
      }

      test('does not reveal whether an account exists', () async {
        final existing = await AuthService(
          repository: _FakeAuthRepository(),
        ).requestPasswordReset(
          email: 'exists@example.com',
          redirectTo: 'https://app.example.com/reset-password',
        );
        final missing = await AuthService(
          repository: _FakeAuthRepository(
            resetPasswordError: const AuthException(
              'user missing detail',
              code: 'user_not_found',
            ),
          ),
        ).requestPasswordReset(
          email: 'missing@example.com',
          redirectTo: 'https://app.example.com/reset-password',
        );

        expect(missing.status, existing.status);
        expect(missing.message, existing.message);
        expect(missing.message, isNot(contains('user missing detail')));
      });

      test('classifies reset rate limit, network, and auth errors safely',
          () async {
        final rateLimited = await AuthService(
          repository: _FakeAuthRepository(
            resetPasswordError: const AuthException(
              'rate detail',
              code: 'over_email_send_rate_limit',
            ),
          ),
        ).requestPasswordReset(
          email: 'takeshi@example.com',
          redirectTo: 'https://app.example.com/reset-password',
        );
        final network = await AuthService(
          repository: _FakeAuthRepository(
            resetPasswordError:
                AuthRetryableFetchException(message: 'network detail'),
          ),
        ).requestPasswordReset(
          email: 'takeshi@example.com',
          redirectTo: 'https://app.example.com/reset-password',
        );
        final auth = await AuthService(
          repository: _FakeAuthRepository(
            resetPasswordError: const AuthException(
              'redirect detail',
              code: 'bad_redirect',
            ),
          ),
        ).requestPasswordReset(
          email: 'takeshi@example.com',
          redirectTo: 'https://app.example.com/reset-password',
        );

        expect(rateLimited.status, PasswordResetRequestStatus.rateLimited);
        expect(network.status, PasswordResetRequestStatus.networkError);
        expect(auth.status, PasswordResetRequestStatus.authError);
        expect(rateLimited.message, isNot(contains('rate detail')));
        expect(network.message, isNot(contains('network detail')));
        expect(auth.message, isNot(contains('redirect detail')));
      });

      test('updates a valid password', () async {
        final repository = _FakeAuthRepository();

        final result = await AuthService(repository: repository).updatePassword(
          password: 'new-password8',
          confirmPassword: 'new-password8',
        );

        expect(result.status, PasswordUpdateStatus.updated);
        expect(repository.updatePasswordCallCount, 1);
        expect(repository.updatedPassword, 'new-password8');
      });

      final invalidPasswords = <String, List<String>>{
        'empty': ['', ''],
        'short': ['1234567', '1234567'],
        'mismatch': ['new-password8', 'different8'],
      };
      for (final entry in invalidPasswords.entries) {
        test('rejects ${entry.key} password without an update', () async {
          final repository = _FakeAuthRepository();

          final result =
              await AuthService(repository: repository).updatePassword(
            password: entry.value[0],
            confirmPassword: entry.value[1],
          );

          expect(result.status, PasswordUpdateStatus.validationError);
          expect(repository.updatePasswordCallCount, 0);
        });
      }

      test('classifies invalid recovery session and update failures', () async {
        final session = await AuthService(
          repository: _FakeAuthRepository(
            updatePasswordError: AuthSessionMissingException(),
          ),
        ).updatePassword(
          password: 'new-password8',
          confirmPassword: 'new-password8',
        );
        final network = await AuthService(
          repository: _FakeAuthRepository(
            updatePasswordError:
                AuthRetryableFetchException(message: 'network detail'),
          ),
        ).updatePassword(
          password: 'new-password8',
          confirmPassword: 'new-password8',
        );
        final auth = await AuthService(
          repository: _FakeAuthRepository(
            updatePasswordError:
                const AuthException('weak detail', code: 'weak_password'),
          ),
        ).updatePassword(
          password: 'new-password8',
          confirmPassword: 'new-password8',
        );

        expect(session.status, PasswordUpdateStatus.sessionInvalid);
        expect(network.status, PasswordUpdateStatus.networkError);
        expect(auth.status, PasswordUpdateStatus.authError);
        expect(network.message, isNot(contains('network detail')));
        expect(auth.message, isNot(contains('weak detail')));
      });
    });
  });
}

class _InvalidInputCase {
  final String displayName;
  final String email;
  final String password;
  final String confirmPassword;
  final AccountRegistrationField expectedField;

  const _InvalidInputCase({
    this.displayName = 'たけし',
    this.email = 'takeshi@example.com',
    this.password = 'password8',
    this.confirmPassword = 'password8',
    required this.expectedField,
  });
}

class _FakeAuthRepository implements AuthRepository {
  _FakeAuthRepository({
    this.response = const AuthSignUpResponse(
      userId: 'user-1',
      hasSession: false,
    ),
    this.error,
    this.signInResponse = const AuthSignInResponse(
      userId: 'user-1',
      hasSession: true,
    ),
    this.signInError,
    this.signOutError,
    this.resetPasswordError,
    this.updatePasswordError,
  });

  final AuthSignUpResponse response;
  final Object? error;
  final AuthSignInResponse signInResponse;
  final Object? signInError;
  final Object? signOutError;
  final Object? resetPasswordError;
  final Object? updatePasswordError;
  @override
  bool get hasActiveSession => false;

  @override
  bool get isActiveSessionExpired => false;

  @override
  String? get activeUserId => null;

  @override
  String? get activeSessionId => null;

  @override
  Future<bool> hasPendingPasswordRecovery() async => false;

  @override
  Future<bool> endPasswordRecovery(
          {required String userId, required String sessionId}) async =>
      true;

  @override
  Stream<AuthSessionChange> get authSessionChanges => const Stream.empty();

  @override
  Future<bool> refreshExpiredSession() async => false;
  int callCount = 0;
  int signInCallCount = 0;
  int signOutCallCount = 0;
  int resetPasswordCallCount = 0;
  int updatePasswordCallCount = 0;
  String? displayName;
  String? email;
  String? password;
  String? signInEmail;
  String? resetPasswordEmail;
  String? resetPasswordRedirectTo;
  String? updatedPassword;

  @override
  Future<AuthSignUpResponse> signUp({
    required String displayName,
    required String email,
    required String password,
  }) async {
    callCount++;
    this.displayName = displayName;
    this.email = email;
    this.password = password;
    final failure = error;
    if (failure != null) throw failure;
    return response;
  }

  @override
  Future<AuthSignInResponse> signIn({
    required String email,
    required String password,
  }) async {
    signInCallCount++;
    signInEmail = email;
    final failure = signInError;
    if (failure != null) throw failure;
    return signInResponse;
  }

  @override
  Future<void> signOut() async {
    signOutCallCount++;
    final failure = signOutError;
    if (failure != null) throw failure;
  }

  @override
  Future<void> resetPasswordForEmail({
    required String email,
    required String redirectTo,
  }) async {
    resetPasswordCallCount++;
    resetPasswordEmail = email;
    resetPasswordRedirectTo = redirectTo;
    final failure = resetPasswordError;
    if (failure != null) throw failure;
  }

  @override
  Future<void> updatePassword({required String password}) async {
    updatePasswordCallCount++;
    updatedPassword = password;
    final failure = updatePasswordError;
    if (failure != null) throw failure;
  }
}
