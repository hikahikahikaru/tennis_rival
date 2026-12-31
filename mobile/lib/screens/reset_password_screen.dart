import 'package:flutter/material.dart';

import '../constants/app_colors.dart';
import '../constants/app_sizes.dart';
import '../constants/app_strings.dart';
import '../constants/app_text_styles.dart';
import '../services/auth_service.dart';
import '../widgets/labeled_text_field.dart';
import '../widgets/primary_button.dart';

typedef PasswordUpdateCallback = Future<PasswordUpdateResult> Function({
  required String password,
  required String confirmPassword,
});
typedef PasswordResetRequestAgainCallback = Future<void> Function();

/// 新しいパスワードの入力・検証・表示状態を担当し、Auth通信は親へ委譲する画面。
class ResetPasswordScreen extends StatefulWidget {
  final bool isRecoverySessionValid;
  final bool hasPendingRecoverySession;
  final PasswordUpdateCallback onSubmit;
  final PasswordResetRequestAgainCallback? onRequestAgainPressed;
  final VoidCallback? onPasswordUpdated;
  final ValueChanged<bool>? onSubmissionStateChanged;

  const ResetPasswordScreen({
    super.key,
    required this.isRecoverySessionValid,
    this.hasPendingRecoverySession = false,
    required this.onSubmit,
    this.onRequestAgainPressed,
    this.onPasswordUpdated,
    this.onSubmissionStateChanged,
  });

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

enum _ResetPasswordField { password, confirmPassword }

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  Map<_ResetPasswordField, String> _fieldErrors = const {};
  PasswordUpdateStatus? _submissionStatus;
  var _isSubmitting = false;
  var _isRequestingAgain = false;
  var _obscurePassword = true;
  var _obscureConfirmPassword = true;

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    // UIの有効表示だけを信用せず、コールバック実行直前にも復旧状態を確認する。
    if (!widget.isRecoverySessionValid || _isSubmitting || _isSuccessful) {
      return;
    }

    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;
    final errors = _validate(
      password: password,
      confirmPassword: confirmPassword,
    );
    setState(() {
      _fieldErrors = errors;
      _submissionStatus = null;
    });
    if (errors.isNotEmpty) return;

    setState(() => _isSubmitting = true);
    final onSubmissionStateChanged = widget.onSubmissionStateChanged;
    onSubmissionStateChanged?.call(true);
    late final PasswordUpdateResult result;
    try {
      result = await widget.onSubmit(
        password: password,
        confirmPassword: confirmPassword,
      );
    } catch (_) {
      result = const PasswordUpdateResult(
        status: PasswordUpdateStatus.unknownError,
        message: AppStrings.resetPasswordUnexpectedError,
      );
    } finally {
      // 通信結果にかかわらず、親Routerへ通知した離脱ロックを解除する。
      onSubmissionStateChanged?.call(false);
    }
    if (!mounted) return;
    setState(() {
      _isSubmitting = false;
      _submissionStatus = result.status;
      _fieldErrors = {
        if (result.fieldErrors[PasswordResetField.password] case final error?)
          _ResetPasswordField.password: error,
        if (result.fieldErrors[PasswordResetField.confirmPassword]
            case final error?)
          _ResetPasswordField.confirmPassword: error,
      };
    });
    if (result.isSuccess) {
      // 成功表示を反映してから親Routerへ復旧フローの終了を通知する。
      widget.onPasswordUpdated?.call();
    }
  }

  Map<_ResetPasswordField, String> _validate({
    required String password,
    required String confirmPassword,
  }) {
    final errors = <_ResetPasswordField, String>{};
    if (password.isEmpty) {
      errors[_ResetPasswordField.password] = AppStrings.resetPasswordRequired;
    } else if (password.length < AuthService.minimumPasswordLength) {
      errors[_ResetPasswordField.password] = AppStrings.resetPasswordTooShort;
    }
    if (confirmPassword.isEmpty) {
      errors[_ResetPasswordField.confirmPassword] =
          AppStrings.resetPasswordConfirmRequired;
    } else if (password != confirmPassword) {
      errors[_ResetPasswordField.confirmPassword] =
          AppStrings.resetPasswordMismatch;
    }
    return errors;
  }

  void _clearError(_ResetPasswordField field) {
    if (!_fieldErrors.containsKey(field) && _submissionStatus == null) return;
    setState(() {
      _fieldErrors = Map.of(_fieldErrors)..remove(field);
      _submissionStatus = null;
    });
  }

  bool get _isSuccessful => _submissionStatus == PasswordUpdateStatus.updated;

  Future<void> _requestAgain() async {
    if (_isSubmitting || _isRequestingAgain) return;
    final callback = widget.onRequestAgainPressed;
    if (callback == null) return;
    setState(() => _isRequestingAgain = true);
    widget.onSubmissionStateChanged?.call(true);
    try {
      // 親で復旧セッションを破棄し終えるまで、離脱と再実行を防止する。
      await callback();
    } finally {
      widget.onSubmissionStateChanged?.call(false);
      if (mounted) setState(() => _isRequestingAgain = false);
    }
  }

  bool get _isSessionInvalid =>
      _submissionStatus == PasswordUpdateStatus.sessionInvalid;

  String? get _feedbackMessage {
    if (!widget.isRecoverySessionValid) {
      return AppStrings.resetPasswordInvalidLink;
    }
    return switch (_submissionStatus) {
      PasswordUpdateStatus.updated => AppStrings.resetPasswordCompleted,
      PasswordUpdateStatus.rateLimited => AppStrings.resetPasswordRateLimited,
      PasswordUpdateStatus.sessionInvalid =>
        AppStrings.resetPasswordInvalidLink,
      PasswordUpdateStatus.authError => AppStrings.resetPasswordFailed,
      PasswordUpdateStatus.networkError => AppStrings.resetPasswordNetworkError,
      PasswordUpdateStatus.unknownError =>
        AppStrings.resetPasswordUnexpectedError,
      PasswordUpdateStatus.validationError || null => null,
    };
  }

  Widget _visibilityButton({
    required bool obscureText,
    required String showTooltip,
    required String hideTooltip,
    required VoidCallback onPressed,
    required bool enabled,
  }) {
    return IconButton(
      tooltip: obscureText ? showTooltip : hideTooltip,
      onPressed: enabled ? onPressed : null,
      icon: Icon(obscureText ? Icons.visibility : Icons.visibility_off),
    );
  }

  @override
  Widget build(BuildContext context) {
    final feedbackMessage = _feedbackMessage;
    final fieldsEnabled = widget.isRecoverySessionValid &&
        !_isSubmitting &&
        !_isRequestingAgain &&
        !_isSuccessful &&
        !_isSessionInvalid;
    final canRequestAgain = !widget.isRecoverySessionValid || _isSessionInvalid;

    return PopScope(
      // 有効な復旧中と破棄確認待ちでは、AppBarからもセッションを残して離脱させない。
      canPop: !widget.isRecoverySessionValid &&
          !widget.hasPendingRecoverySession &&
          !_isSubmitting &&
          !_isRequestingAgain,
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
                    AppStrings.resetPasswordTitle,
                    style: AppTextStyles.signUpTitle,
                  ),
                  const SizedBox(height: AppSizes.spacingSmall),
                  const Text(
                    AppStrings.resetPasswordDescription,
                    style: AppTextStyles.signUpDescription,
                  ),
                  const SizedBox(height: AppSizes.spacingLarge),
                  LabeledTextField(
                    label: AppStrings.resetPasswordLabel,
                    hint: AppStrings.resetPasswordHint,
                    controller: _passwordController,
                    isRequired: true,
                    errorText: _fieldErrors[_ResetPasswordField.password],
                    obscureText: _obscurePassword,
                    autofillHints: const [AutofillHints.newPassword],
                    enabled: fieldsEnabled,
                    suffixIcon: _visibilityButton(
                      obscureText: _obscurePassword,
                      showTooltip: AppStrings.resetPasswordShow,
                      hideTooltip: AppStrings.resetPasswordHide,
                      enabled: fieldsEnabled,
                      onPressed: () => setState(
                        () => _obscurePassword = !_obscurePassword,
                      ),
                    ),
                    onChanged: (_) => _clearError(_ResetPasswordField.password),
                  ),
                  const SizedBox(height: AppSizes.scoreSectionSpacing),
                  LabeledTextField(
                    label: AppStrings.resetPasswordConfirmLabel,
                    hint: AppStrings.resetPasswordConfirmHint,
                    controller: _confirmPasswordController,
                    isRequired: true,
                    errorText:
                        _fieldErrors[_ResetPasswordField.confirmPassword],
                    obscureText: _obscureConfirmPassword,
                    autofillHints: const [AutofillHints.newPassword],
                    enabled: fieldsEnabled,
                    textInputAction: TextInputAction.done,
                    suffixIcon: _visibilityButton(
                      obscureText: _obscureConfirmPassword,
                      showTooltip: AppStrings.resetPasswordConfirmShow,
                      hideTooltip: AppStrings.resetPasswordConfirmHide,
                      enabled: fieldsEnabled,
                      onPressed: () => setState(
                        () =>
                            _obscureConfirmPassword = !_obscureConfirmPassword,
                      ),
                    ),
                    onChanged: (_) =>
                        _clearError(_ResetPasswordField.confirmPassword),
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
                        ? AppStrings.resetPasswordSubmitting
                        : AppStrings.resetPasswordSubmit,
                    onPressed: fieldsEnabled ? _submit : null,
                  ),
                  if (canRequestAgain) ...[
                    const SizedBox(height: AppSizes.spacingMedium),
                    TextButton(
                      onPressed: _isSubmitting || _isRequestingAgain
                          ? null
                          : _requestAgain,
                      child: const Text(AppStrings.resetPasswordRequestAgain),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
