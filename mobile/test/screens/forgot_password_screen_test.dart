import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/constants/app_strings.dart';
import 'package:mobile/constants/app_theme.dart';
import 'package:mobile/screens/forgot_password_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/widgets/labeled_text_field.dart';

void main() {
  testWidgets('再設定メール送信に必要な項目と操作を表示する', (tester) async {
    await tester.pumpWidget(_subject(onSubmit: _successfulSubmit));

    expect(find.text(AppStrings.forgotPasswordTitle), findsOneWidget);
    expect(find.byType(LabeledTextField), findsOneWidget);
    expect(find.text(AppStrings.forgotPasswordSubmit), findsOneWidget);
    expect(find.text(AppStrings.forgotPasswordLoginPrompt), findsOneWidget);
  });

  testWidgets('ログイン画面に戻る操作を親へ通知する', (tester) async {
    var pressed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: ForgotPasswordScreen(
          onSubmit: _successfulSubmit,
          onLoginPressed: () => pressed = true,
        ),
      ),
    );

    await tester.tap(find.text(AppStrings.forgotPasswordLoginPrompt));

    expect(pressed, isTrue);
  });

  testWidgets('必須入力とメール形式を検証し不正時は送信しない', (tester) async {
    var callCount = 0;
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required email}) async {
          callCount++;
          return _acceptedResult;
        },
      ),
    );

    await _tapSubmit(tester);
    expect(find.text(AppStrings.forgotPasswordEmailRequired), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'invalid-email');
    await _tapSubmit(tester);

    expect(find.text(AppStrings.forgotPasswordEmailInvalid), findsOneWidget);
    expect(callCount, 0);
  });

  testWidgets('前後空白を除いたメールで正常送信する', (tester) async {
    String? receivedEmail;
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required email}) async {
          receivedEmail = email;
          return _acceptedResult;
        },
      ),
    );
    await tester.enterText(
      find.byType(TextField),
      '  user@example.com  ',
    );

    await _tapSubmit(tester);
    await tester.pumpAndSettle();

    expect(receivedEmail, 'user@example.com');
    expect(find.text(AppStrings.forgotPasswordAccepted), findsOneWidget);
    final button = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
    expect(button.onPressed, isNull);
  });

  testWidgets('送信中はLoadingを表示して二重送信を防ぐ', (tester) async {
    final completer = Completer<PasswordResetRequestResult>();
    var callCount = 0;
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required email}) {
          callCount++;
          return completer.future;
        },
      ),
    );
    await _enterValidEmail(tester);

    await _tapSubmit(tester);
    expect(find.text(AppStrings.forgotPasswordSubmitting), findsOneWidget);
    final button = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
    expect(button.onPressed, isNull);
    expect(
        tester.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
    expect(callCount, 1);

    completer.complete(_acceptedResult);
    await tester.pumpAndSettle();
  });

  testWidgets('通信失敗後に入力を維持して再試行できる', (tester) async {
    var callCount = 0;
    await tester.pumpWidget(
      _subject(
        onSubmit: ({required email}) async {
          callCount++;
          if (callCount == 1) {
            return const PasswordResetRequestResult(
              status: PasswordResetRequestStatus.networkError,
              message: AppStrings.forgotPasswordNetworkError,
            );
          }
          return _acceptedResult;
        },
      ),
    );
    await _enterValidEmail(tester);

    await _tapSubmit(tester);
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.forgotPasswordNetworkError), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text,
        'user@example.com');

    await _tapSubmit(tester);
    await tester.pumpAndSettle();
    expect(callCount, 2);
    expect(find.text(AppStrings.forgotPasswordAccepted), findsOneWidget);
  });

  testWidgets('送信中は戻る操作を抑止し完了後は戻れる', (tester) async {
    final completer = Completer<PasswordResetRequestResult>();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (screenContext) => ForgotPasswordScreen(
                    onSubmit: ({required email}) => completer.future,
                    onLoginPressed: () => Navigator.pop(screenContext),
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
    await _enterValidEmail(tester);
    await _tapSubmit(tester);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordScreen), findsOneWidget);

    completer.complete(
      const PasswordResetRequestResult(
        status: PasswordResetRequestStatus.networkError,
        message: AppStrings.forgotPasswordNetworkError,
      ),
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(ForgotPasswordScreen), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });
}

Widget _subject({required PasswordResetRequestCallback onSubmit}) {
  return MaterialApp(
    theme: AppTheme.lightTheme,
    home: ForgotPasswordScreen(onSubmit: onSubmit),
  );
}

const _acceptedResult = PasswordResetRequestResult(
  status: PasswordResetRequestStatus.accepted,
  message: AppStrings.forgotPasswordAccepted,
);

Future<PasswordResetRequestResult> _successfulSubmit({
  required String email,
}) async =>
    _acceptedResult;

Future<void> _enterValidEmail(WidgetTester tester) {
  return tester.enterText(find.byType(TextField), 'user@example.com');
}

Future<void> _tapSubmit(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(ElevatedButton));
  await tester.tap(find.byType(ElevatedButton));
  await tester.pump();
}
