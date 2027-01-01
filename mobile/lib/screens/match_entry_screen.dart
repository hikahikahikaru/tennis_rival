import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../constants/app_colors.dart';
import '../constants/app_sizes.dart';
import '../constants/app_strings.dart';
import '../constants/app_text_styles.dart';
import '../models/match_format.dart';
import '../models/match_set_score.dart';
import '../models/user_model.dart';
import '../services/match_history_service.dart';
import '../services/match_registration_service.dart';
import '../services/opponent_service.dart';
import '../widgets/match_date_picker.dart';
import '../widgets/opponent_picker_sheet.dart';
import '../widgets/primary_button.dart';
import '../widgets/score_input_section.dart';
import '../widgets/selection_field.dart';
import 'match_confirm_screen.dart';
import 'request_sent_screen.dart';

class MatchEntryScreen extends StatefulWidget {
  final String currentUserId;
  final MatchRegistrationService? matchRegistrationService;
  final OpponentService? opponentService;
  final MatchHistoryService? matchHistoryService;

  const MatchEntryScreen({
    super.key,
    required this.currentUserId,
    this.matchRegistrationService,
    this.opponentService,
    this.matchHistoryService,
  });

  @override
  State<MatchEntryScreen> createState() => _MatchEntryScreenState();
}

class _MatchEntryScreenState extends State<MatchEntryScreen> {
  DateTime _selectedDate = DateTime.now();
  UserModel? _selectedOpponentUser;
  MatchFormat _selectedFormat = MatchFormat.threeSets;

  /// 選択中の対戦相手の表示名（未選択時は「未選択」）
  String get _selectedOpponent =>
      _selectedOpponentUser?.name ?? AppStrings.unselected;

  // ControllerはScoreInputSection内に閉じ込め、確認画面へ渡すのは入力値のスナップショットだけにする。
  List<MatchSetScore>? _confirmSetScores;
  // 確認画面での再送時も同じ試合として扱えるよう、試行IDを保持する。
  String? _registrationRequestId;
  // 確認画面での連続タップによる同一試合の重複登録を防ぐ。
  bool _isRegistering = false;

  // DB登録後の画面遷移やエラー表示など、画面固有の制御だけを担当する。
  Future<void> _registerMatch(BuildContext confirmContext) async {
    if (_isRegistering) {
      return;
    }

    final opponent = _selectedOpponentUser;
    final setScores = _confirmSetScores;
    if (opponent == null || setScores == null) {
      return;
    }

    _isRegistering = true;
    try {
      // 登録データへの変換とDB通信はServiceに委譲し、ScreenはUI状態を扱う。
      await (widget.matchRegistrationService ??
              MatchRegistrationService.instance)
          .registerSinglesMatch(
        matchDate: _selectedDate,
        matchFormat: _selectedFormat,
        currentUserId: widget.currentUserId,
        opponentUserId: opponent.id,
        setScores: setScores,
        clientRequestId: _registrationRequestId!,
      );
    } catch (error) {
      debugPrint(AppStrings.errorMatchRegistration(error));
      if (!confirmContext.mounted) {
        return;
      }

      ScaffoldMessenger.of(confirmContext).showSnackBar(
        const SnackBar(
          content: Text(AppStrings.matchRegistrationFailed),
        ),
      );
      return;
    } finally {
      _isRegistering = false;
    }

    // 画面離脱後でも、登録済み試合を次回のホーム表示で再取得できるようにする。
    (widget.matchHistoryService ?? MatchHistoryService.instance).clearCache();
    if (!confirmContext.mounted) {
      return;
    }

    Navigator.push(
      confirmContext,
      MaterialPageRoute(
        builder: (requestSentContext) => RequestSentScreen(
          opponentName: _selectedOpponent,
        ),
      ),
    );
  }

  // カレンダー部品を呼び出す処理
  Future<void> _handleDateSelection() async {
    final picked = await MatchDatePicker.show(context, _selectedDate);
    if (picked != null && picked != _selectedDate) {
      setState(() {
        _selectedDate = picked;
      });
    }
  }

  // 対戦相手選択シートを呼び出し、選択結果を画面状態に反映する処理
  Future<void> _handleOpponentSelection() async {
    final picked = await OpponentPickerSheet.show(
      context,
      currentUserId: widget.currentUserId,
      opponentService: widget.opponentService,
    );
    if (picked != null) {
      setState(() {
        _selectedOpponentUser = picked;
      });
    }
  }

  void _showScoreRequiredMessage() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(AppStrings.matchEntryScoreRequired),
      ),
    );
  }

  void _handleScoresChanged(List<MatchSetScore>? setScores) {
    _confirmSetScores = setScores;
  }

  // 入力済みスコアを確認画面へ渡し、確認画面側のcallbackで以降の遷移を制御する。
  void _handleConfirmPressed() {
    final setScores = _confirmSetScores;
    if (setScores == null) {
      _showScoreRequiredMessage();
      return;
    }

    // 修正後に再確認した試合は別の登録として扱い、確認画面内の再送では同じIDを使う。
    _registrationRequestId = const Uuid().v4();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (confirmContext) => MatchConfirmScreen(
          matchDate: _selectedDate,
          opponentName: _selectedOpponent,
          matchFormat: _selectedFormat,
          setScores: setScores,
          onEdit: () => Navigator.pop(confirmContext),
          onRequestConfirmation: () => _registerMatch(confirmContext),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String formattedDate = DateFormat('yyyy年M月d日').format(_selectedDate);

    return Scaffold(
      appBar: AppBar(
        title: const Text(AppStrings.recordMatch),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSizes.screenPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              AppStrings.matchInfo,
              style: AppTextStyles.matchInfoTitle,
            ),
            const SizedBox(height: AppSizes.scoreSectionSpacing),
            SelectionField(
              title: AppStrings.matchDate,
              value: formattedDate,
              icon: Icons.calendar_today,
              onTap: _handleDateSelection, // 切り出した処理を呼ぶだけ
            ),
            const SizedBox(height: AppSizes.scoreSectionSpacing),
            SelectionField(
              title: AppStrings.opponent,
              value: _selectedOpponent,
              icon: Icons.person_search,
              // 切り出した対戦相手選択処理を呼び出す
              onTap: _handleOpponentSelection,
            ),
            const SizedBox(height: AppSizes.scoreSectionSpacing),
            const Text(
              AppStrings.matchFormat,
              style: AppTextStyles.selectionFieldTitle,
            ),
            const SizedBox(height: AppSizes.scoreHeaderSpacing),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<MatchFormat>(
                segments: [
                  ButtonSegment(
                    value: MatchFormat.oneSet,
                    label: Text(MatchFormat.oneSet.label),
                  ),
                  ButtonSegment(
                    value: MatchFormat.threeSets,
                    label: Text(MatchFormat.threeSets.label),
                  ),
                ],
                selected: {_selectedFormat},
                onSelectionChanged: (Set<MatchFormat> newSelection) {
                  setState(() {
                    _selectedFormat = newSelection.first;
                    _confirmSetScores = null;
                  });
                },
                style: SegmentedButton.styleFrom(
                  selectedBackgroundColor: AppColors.primary,
                  selectedForegroundColor: AppColors.primaryText,
                ),
                showSelectedIcon: false,
              ),
            ),
            const SizedBox(height: AppSizes.scoreSectionSpacing),
            ScoreInputSection(
              matchFormat: _selectedFormat,
              onScoresChanged: _handleScoresChanged,
            ),
            const SizedBox(height: AppSizes.spacingLarge),
            PrimaryButton(
              label: AppStrings.matchConfirmTitle,
              onPressed: _handleConfirmPressed,
            ),
          ],
        ),
      ),
    );
  }
}
