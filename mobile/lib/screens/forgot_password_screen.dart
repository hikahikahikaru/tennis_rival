import 'package:flutter/material.dart';

import '../constants/app_colors.dart';
import '../constants/app_sizes.dart';
import '../constants/app_strings.dart';
import '../constants/app_text_styles.dart';
import '../services/auth_service.dart';
import '../widgets/labeled_text_field.dart';
import '../widgets/primary_button.dart';

typedef PasswordResetRequestCallback = Future<PasswordResetRequestResult>
    Function({required String email});

/// 再設定メール送信の入力・検証・表示状態を担当し、Auth通信は親へ委譲する画面。
class ForgotPasswordScreen extends StatefulWidget {
  final PasswordResetRequestCallback onSubmit;
  final VoidCallback? onLoginPressed;
  final ValueChanged<bool>? onSubmissionStateChanged;

  const ForgotPasswordScreen({
    super.key,
    required this.onSubmit,
    this.onLoginPressed,
    this.onSubmissionStateChanged,
  });

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  static final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  final _emailController = TextEditingController();
  String? _emailError;
  PasswordResetRequestStatus? _submissionStatus;
  var _isSubmitting = false;

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSubmitting || _isSuccessful) return;

    final email = _emailController.text.trim();
    final emailError = _validateEmail(email);
    setState(() {
      _emailError = emailError;
      _submissionStatus = null;
    });
    if (emailError != null) return;

    setState(() => _isSubmitting = true);
    final onSubmissionStateChanged = widget.onSubmissionStateChanged;
    onSubmissionStateChanged?.call(true);
    late final PasswordResetRequestResult result;
    try {
      result = await widget.onSubmit(email: email);
    } catch (_) {
      result = const PasswordResetRequestResult(
        status: PasswordResetRequestStatus.unknownError,
        message: AppStrings.forgotPasswordUnexpectedError,
      );
    } finally {
      // 例外や画面破棄の有無にかかわらず、親側の離脱ロックを解除する。
      onSubmissionStateChanged?.call(false);
    }
    if (!mounted) return;
    setState(() {
      _isSubmitting = false;
      _submissionStatus = result.status;
      _emailError = result.fieldErrors[PasswordResetField.email];
    });
  }

  String? _validateEmail(String email) {
    if (email.isEmpty) return AppStrings.forgotPasswordEmailRequired;
    if (!_emailPattern.hasMatch(email)) {
      return AppStrings.forgotPasswordEmailInvalid;
    }
    return null;
  }

  void _clearError() {
    if (_emailError == null && _submissionStatus == null) return;
    setState(() {
      _emailError = null;
      _submissionStatus = null;
    });
  }

  bool get _isSuccessful =>
      _submissionStatus == PasswordResetRequestStatus.accepted;

  String? get _feedbackMessage => switch (_submissionStatus) {
        PasswordResetRequestStatus.accepted =>
          AppStrings.forgotPasswordAccepted,
        PasswordResetRequestStatus.rateLimited =>
          AppStrings.forgotPasswordRateLimited,
        PasswordResetRequestStatus.networkError =>
          AppStrings.forgotPasswordNetworkError,
        PasswordResetRequestStatus.authError => AppStrings.forgotPasswordFailed,
        PasswordResetRequestStatus.unknownError =>
          AppStrings.forgotPasswordUnexpectedError,
        PasswordResetRequestStatus.validationError || null => null,
      };

  @override
  Widget build(BuildContext context) {
    final feedbackMessage = _feedbackMessage;
    final fieldsEnabled = !_isSubmitting && !_isSuccessful;

    return PopScope(
      // メール送信が完了するまでは、戻る操作による通信の置き去りを防ぐ。
      canPop: !_isSubmitting,
      child: Scaffold(
        appBar: AppBar(title: const Text(AppStrings.appName)),
        body: SafeArea(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(
              AppSizes.screenPadding,
              AppSizes.screenPadding,
              AppSizes.screenPadding,
              AppSizes.screenPadding + MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: AutofillGroup(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    AppStrings.forgotPasswordTitle,
                    style: AppTextStyles.signUpTitle,
                  ),
                  const SizedBox(height: AppSizes.spacingSmall),
                  const Text(
                    AppStrings.forgotPasswordDescription,
                    style: AppTextStyles.signUpDescription,
                  ),
                  const SizedBox(height: AppSizes.spacingLarge),
                  LabeledTextField(
                    label: AppStrings.forgotPasswordEmailLabel,
                    hint: AppStrings.forgotPasswordEmailHint,
                    controller: _emailController,
                    isRequired: true,
                    errorText: _emailError,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    enabled: fieldsEnabled,
                    textInputAction: TextInputAction.done,
                    onChanged: (_) => _clearError(),
                  ),
                  if (feedbackMessage != null) ...[
                    const SizedBox(height: AppSizes.spacingMedium),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        feedbackMessage,
                        style: AppTextStyles.signUpFeedback.copyWith(
                          color: _isSuccessful
                              ? AppColors.primary
                              : AppColors.requiredMark,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSizes.spacingLarge),
                  PrimaryButton(
                    label: _isSubmitting
                        ? AppStrings.forgotPasswordSubmitting
                        : AppStrings.forgotPasswordSubmit,
                    onPressed: fieldsEnabled ? _submit : null,
                  ),
                  const SizedBox(height: AppSizes.spacingMedium),
                  TextButton(
                    onPressed: _isSubmitting ? null : widget.onLoginPressed,
                    child: const Text(AppStrings.forgotPasswordLoginPrompt),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
