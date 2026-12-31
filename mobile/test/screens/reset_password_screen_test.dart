import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/constants/app_strings.dart';
import 'package:mobile/constants/app_theme.dart';
import 'package:mobile/screens/reset_password_screen.dart';
import 'package:mobile/services/auth_service.dart';

void main() {
  testWidgets('新しいパスワード入力欄と変更操作を表示する', (tester) async {
    await tester.pumpWidget(_subject(onSubmit: _successfulSubmit));

    expect(find.text(AppStrings.resetPasswordTitle), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.text(AppStrings.resetPasswordSubmit), findsOneWidget);
  });

  testWidgets('必須・文字数・確認一致を検証し不正時は更新しない', (tester) async {
    var callCount = 0;
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required password, required confirmPassword}) async {
          callCount++;
          return _updatedResult;
        },
      ),
    );

    await _tapSubmit(tester);
    expect(find.text(AppStrings.resetPasswordRequired), findsOneWidget);
    expect(find.text(AppStrings.resetPasswordConfirmRequired), findsOneWidget);

    await _enterPasswords(tester, password: '1234567');
    await _tapSubmit(tester);
    expect(find.text(AppStrings.resetPasswordTooShort), findsOneWidget);

    await _enterPasswords(
      tester,
      password: 'new-password8',
      confirmPassword: 'different8',
    );
    await _tapSubmit(tester);
    expect(find.text(AppStrings.resetPasswordMismatch), findsOneWidget);
    expect(callCount, 0);
  });

  testWidgets('パスワードと確認用パスワードの表示を切り替える', (tester) async {
    await tester.pumpWidget(_subject(onSubmit: _successfulSubmit));

    expect(_textField(tester, 0).obscureText, isTrue);
    expect(_textField(tester, 1).obscureText, isTrue);
    await tester.tap(find.byTooltip(AppStrings.resetPasswordShow));
    await tester.tap(find.byTooltip(AppStrings.resetPasswordConfirmShow));
    await tester.pump();

    expect(_textField(tester, 0).obscureText, isFalse);
    expect(_textField(tester, 1).obscureText, isFalse);
  });

  testWidgets('正常なパスワードを親へ渡し完了表示後は再更新しない', (tester) async {
    var callCount = 0;
    String? receivedPassword;
    String? receivedConfirmation;
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required password, required confirmPassword}) async {
          callCount++;
          receivedPassword = password;
          receivedConfirmation = confirmPassword;
          return _updatedResult;
        },
      ),
    );
    await _enterPasswords(tester);

    await _tapSubmit(tester);
    await tester.pumpAndSettle();

    expect(receivedPassword, 'new-password8');
    expect(receivedConfirmation, 'new-password8');
    expect(find.text(AppStrings.resetPasswordCompleted), findsOneWidget);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    expect(callCount, 1);
  });

  testWidgets('更新中はLoadingを表示して二重送信を防ぐ', (tester) async {
    final completer = Completer<PasswordUpdateResult>();
    var callCount = 0;
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required password, required confirmPassword}) {
          callCount++;
          return completer.future;
        },
      ),
    );
    await _enterPasswords(tester);

    await _tapSubmit(tester);
    expect(find.text(AppStrings.resetPasswordSubmitting), findsOneWidget);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    expect(callCount, 1);

    completer.complete(_updatedResult);
    await tester.pumpAndSettle();
  });

  testWidgets('通信エラー後に入力を維持して再試行できる', (tester) async {
    var callCount = 0;
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required password, required confirmPassword}) async {
          callCount++;
          if (callCount == 1) {
            return const PasswordUpdateResult(
              status: PasswordUpdateStatus.networkError,
              message: AppStrings.resetPasswordNetworkError,
            );
          }
          return _updatedResult;
        },
      ),
    );
    await _enterPasswords(tester);

    await _tapSubmit(tester);
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.resetPasswordNetworkError), findsOneWidget);
    expect(_textField(tester, 0).controller?.text, 'new-password8');

    await _tapSubmit(tester);
    await tester.pumpAndSettle();
    expect(callCount, 2);
    expect(find.text(AppStrings.resetPasswordCompleted), findsOneWidget);
  });

  testWidgets('無効な復旧リンクでは入力と更新を禁止し再申請を通知する', (tester) async {
    var submitCallCount = 0;
    var requestAgainCallCount = 0;
    await tester.pumpWidget(
      _subject(
        isRecoverySessionValid: false,
        onSubmit: ({required password, required confirmPassword}) async {
          submitCallCount++;
          return _updatedResult;
        },
        onRequestAgainPressed: () async => requestAgainCallCount++,
      ),
    );

    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    expect(_textField(tester, 0).enabled, isFalse);
    expect(_textField(tester, 1).enabled, isFalse);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    await tester.tap(find.text(AppStrings.resetPasswordRequestAgain));

    expect(submitCallCount, 0);
    expect(requestAgainCallCount, 1);
  });

  testWidgets('更新時にリンク無効が判明した場合も入力を禁止する', (tester) async {
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required password, required confirmPassword}) async {
          return const PasswordUpdateResult(
            status: PasswordUpdateStatus.sessionInvalid,
            message: AppStrings.resetPasswordInvalidLink,
          );
        },
      ),
    );
    await _enterPasswords(tester);

    await _tapSubmit(tester);
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.resetPasswordInvalidLink), findsOneWidget);
    expect(_textField(tester, 0).enabled, isFalse);
    expect(_textField(tester, 1).enabled, isFalse);
    expect(find.text(AppStrings.resetPasswordRequestAgain), findsOneWidget);
  });

  testWidgets('更新前・更新中・通信失敗後も復旧セッションが有効なら戻れない', (tester) async {
    final completer = Completer<PasswordUpdateResult>();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ResetPasswordScreen(
                    isRecoverySessionValid: true,
                    onSubmit: ({
                      required password,
                      required confirmPassword,
                    }) =>
                        completer.future,
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    await _enterPasswords(tester);
    await _tapSubmit(tester);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ResetPasswordScreen), findsOneWidget);

    completer.complete(
      const PasswordUpdateResult(
        status: PasswordUpdateStatus.networkError,
        message: AppStrings.resetPasswordNetworkError,
      ),
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(ResetPasswordScreen), findsOneWidget);
    expect(find.text(AppStrings.resetPasswordNetworkError), findsOneWidget);
  });
}

Widget _subject({
  required PasswordUpdateCallback onSubmit,
  bool isRecoverySessionValid = true,
  PasswordResetRequestAgainCallback? onRequestAgainPressed,
}) {
  return MaterialApp(
    theme: AppTheme.lightTheme,
    home: ResetPasswordScreen(
      isRecoverySessionValid: isRecoverySessionValid,
      onSubmit: onSubmit,
      onRequestAgainPressed: onRequestAgainPressed,
    ),
  );
}

const _updatedResult = PasswordUpdateResult(
  status: PasswordUpdateStatus.updated,
  message: AppStrings.resetPasswordCompleted,
);

Future<PasswordUpdateResult> _successfulSubmit({
  required String password,
  required String confirmPassword,
}) async =>
    _updatedResult;

Future<void> _enterPasswords(
  WidgetTester tester, {
  String password = 'new-password8',
  String? confirmPassword,
}) async {
  await tester.enterText(find.byType(TextField).at(0), password);
  await tester.enterText(
    find.byType(TextField).at(1),
    confirmPassword ?? password,
  );
}

Future<void> _tapSubmit(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(ElevatedButton));
  await tester.tap(find.byType(ElevatedButton));
  await tester.pump();
}

TextField _textField(WidgetTester tester, int index) {
  return tester.widget<TextField>(find.byType(TextField).at(index));
}
