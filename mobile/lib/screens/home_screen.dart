import 'package:flutter/material.dart';

import '../constants/app_colors.dart';
import '../constants/app_nav_items.dart';
import '../constants/app_sizes.dart';
import '../constants/app_strings.dart';
import '../constants/app_text_styles.dart';
import '../models/match_history_item.dart';
import '../models/user_stats.dart';
import '../services/match_history_service.dart';
import '../services/match_memo_service.dart';
import '../widgets/bottom_nav_bar.dart';
import '../widgets/pending_match_card.dart';
import '../widgets/primary_button.dart';
import '../widgets/recent_match_list.dart';
import '../widgets/match_detail_sheet.dart';
import '../widgets/stats_card.dart';
import 'group_list_screen.dart';
import 'match_entry_screen.dart';
import 'match_history_screen.dart';

typedef HomeLogoutCallback = Future<String?> Function();

/// 既存部品の配置と画面遷移・操作の接続を担当するホーム画面。
///
/// DB通信とキャッシュはServiceへ委譲し、画面では取得開始と状態表示を担当する。
/// 戦績の計算はUserStatsに任せる。
class HomeScreen extends StatefulWidget {
  final MatchHistoryService? matchHistoryService;
  final MatchMemoService? matchMemoService;
  final String currentUserId;
  final HomeLogoutCallback? onLogout;

  const HomeScreen({
    super.key,
    this.matchHistoryService,
    this.matchMemoService,
    required this.currentUserId,
    this.onLogout,
  });

  // 確認待ち件数は画面確認用の仮データ。DB対応時に差し替える。
  static const int _samplePendingCount = 1;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late MatchHistoryService _matchHistoryService;
  late MatchMemoService _matchMemoService;
  late String _currentUserId;
  var _isRecentMatchesLoading = true;
  Object? _recentMatchesError;
  List<MatchHistoryItem> _recentMatches = const [];
  int _recentMatchesRequestId = 0;
  UserStats? _monthlyStats;
  Object? _monthlyStatsError;
  var _isMonthlyStatsLoading = true;
  var _monthlyStatsRequestId = 0;
  var _isLoggingOut = false;

  @override
  void initState() {
    super.initState();
    _setDependencies();
    _loadRecentMatches();
    _loadMonthlyStats();
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.matchHistoryService != widget.matchHistoryService ||
        oldWidget.matchMemoService != widget.matchMemoService ||
        oldWidget.currentUserId != widget.currentUserId) {
      _setDependencies();
      _loadRecentMatches();
      _loadMonthlyStats();
    }
  }

  void _setDependencies() {
    _matchHistoryService =
        widget.matchHistoryService ?? MatchHistoryService.instance;
    _matchMemoService = widget.matchMemoService ??
        MatchMemoService(matchHistoryService: _matchHistoryService);
    _currentUserId = widget.currentUserId;
  }

  int get _homeNavIndex {
    return appNavItems.indexWhere((item) => item.label == AppStrings.navHome);
  }

  Future<void> _loadRecentMatches() async {
    // ユーザー変更や再試行が重なっても、古い通信結果で最新の表示を上書きしない。
    final requestId = ++_recentMatchesRequestId;
    setState(() {
      _isRecentMatchesLoading = true;
      _recentMatchesError = null;
    });

    try {
      final matches = await _matchHistoryService.loadRecentMatches(
        currentUserId: _currentUserId,
      );

      if (!mounted || requestId != _recentMatchesRequestId) {
        return;
      }

      setState(() {
        _recentMatches = matches;
        _isRecentMatchesLoading = false;
      });
    } catch (error) {
      if (!mounted || requestId != _recentMatchesRequestId) {
        return;
      }

      setState(() {
        _recentMatches = const [];
        _recentMatchesError = error;
        _isRecentMatchesLoading = false;
      });
    }
  }

  Future<void> _loadMonthlyStats() async {
    // プリロードと同じ現在年月をキーにし、日付変更後の再試行でも新しい月を参照する。
    final now = DateTime.now();
    final requestId = ++_monthlyStatsRequestId;
    setState(() {
      _isMonthlyStatsLoading = true;
      _monthlyStatsError = null;
      _monthlyStats = null;
    });

    try {
      final matches = await _matchHistoryService.loadMatchesByMonth(
        currentUserId: _currentUserId,
        year: now.year,
        month: now.month,
      );
      if (!mounted || requestId != _monthlyStatsRequestId) return;

      setState(() {
        _monthlyStats = UserStats.fromMatches(matches);
        _isMonthlyStatsLoading = false;
      });
    } catch (error) {
      if (!mounted || requestId != _monthlyStatsRequestId) return;

      setState(() {
        _monthlyStatsError = error;
        _isMonthlyStatsLoading = false;
      });
    }
  }

  Future<void> _showMatchDetail(MatchHistoryItem match) {
    return MatchDetailSheet.show(
      context,
      match: match,
      onSaveMemo: (memo) => _savePersonalMemo(match, memo),
    );
  }

  Future<String?> _savePersonalMemo(
    MatchHistoryItem match,
    String memo,
  ) async {
    final matchId = match.matchId;
    if (matchId == null) {
      throw StateError('A match ID is required to save a personal memo.');
    }

    final savedMemo = await _matchMemoService.savePersonalMemo(
      matchId: matchId,
      userId: _currentUserId,
      memo: memo,
    );
    if (!mounted) {
      return savedMemo;
    }

    setState(() {
      _recentMatches = [
        for (final item in _recentMatches)
          if (item.matchId == matchId)
            item.copyWithPersonalMemo(savedMemo)
          else
            item,
      ];
    });
    return savedMemo;
  }

  void _openMatchEntryScreen(BuildContext context) {
    // 記録ボタンと下部ナビの「登録」は同じ遷移先なので、入口を共通化する。
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => MatchEntryScreen(
          currentUserId: _currentUserId,
        ),
      ),
    );
  }

  void _openMatchHistoryScreen(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => MatchHistoryScreen(
          currentUserId: _currentUserId,
        ),
      ),
    );
  }

  void _showTemporaryMessage(BuildContext context, String message) {
    // 通知・確認待ち・未実装タブは遷移先ができるまでSnackBarで仮案内する。
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _logout() async {
    final onLogout = widget.onLogout;
    if (onLogout == null || _isLoggingOut) return;

    setState(() => _isLoggingOut = true);
    try {
      final errorMessage = await onLogout();
      // 成功時は親がこの画面を破棄するため、残っている場合だけ状態を戻す。
      if (!mounted) return;
      setState(() => _isLoggingOut = false);
      if (errorMessage != null) {
        _showTemporaryMessage(context, errorMessage);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoggingOut = false);
      _showTemporaryMessage(context, AppStrings.logoutUnexpectedError);
    }
  }

  void _handleBottomNavTap(BuildContext context, int index) {
    final selectedItem = appNavItems[index];

    if (selectedItem.label == AppStrings.navHome) {
      return;
    }

    if (selectedItem.label == AppStrings.navEntry) {
      _openMatchEntryScreen(context);
      return;
    }

    if (selectedItem.label == AppStrings.navStats) {
      _openMatchHistoryScreen(context);
      return;
    }

    if (selectedItem.label == AppStrings.navGroup) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => GroupListScreen(
            currentUserId: _currentUserId,
          ),
        ),
      );
      return;
    }

    _showTemporaryMessage(context, AppStrings.homeNavUnavailable);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        // 下部ナビと重ならないようSafeArea内に置き、カード追加に備えて本文を縦スクロールにする。
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSizes.screenPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildHeader(context),
              const SizedBox(height: AppSizes.spacingLarge),
              const Text(
                AppStrings.homeGreeting,
                style: AppTextStyles.homeGreeting,
              ),
              const SizedBox(height: AppSizes.scoreSectionSpacing),
              PrimaryButton(
                label: AppStrings.recordMatch,
                icon: Icons.add,
                onPressed: () => _openMatchEntryScreen(context),
              ),
              const SizedBox(height: AppSizes.spacingLarge),
              _buildMonthlyStats(),
              const SizedBox(height: AppSizes.scoreSectionSpacing),
              PendingMatchCard(
                pendingCount: HomeScreen._samplePendingCount,
                onConfirm: () {
                  _showTemporaryMessage(
                    context,
                    AppStrings.homePendingMatchUnavailable,
                  );
                },
              ),
              const SizedBox(height: AppSizes.spacingLarge),
              const Text(
                AppStrings.homeRecentMatchesTitle,
                style: AppTextStyles.homeSectionTitle,
              ),
              const SizedBox(height: AppSizes.scoreSectionSpacing),
              RecentMatchList(
                isLoading: _isRecentMatchesLoading,
                error: _recentMatchesError,
                matches: _recentMatches,
                onRetry: _loadRecentMatches,
                onMatchTap: _showMatchDetail,
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: CustomBottomNavBar(
        currentIndex: _homeNavIndex,
        onTap: (index) => _handleBottomNavTap(context, index),
      ),
    );
  }

  Widget _buildMonthlyStats() {
    if (_isMonthlyStatsLoading) {
      return const Center(
        child: Column(
          children: [
            CircularProgressIndicator(),
            SizedBox(height: AppSizes.spacingMedium),
            Text(
              AppStrings.homeStatsLoading,
              style: AppTextStyles.opponentPickerEmpty,
            ),
          ],
        ),
      );
    }

    if (_monthlyStatsError != null) {
      return Center(
        child: Column(
          children: [
            const Text(
              AppStrings.homeStatsFetchFailed,
              style: AppTextStyles.opponentPickerError,
            ),
            const SizedBox(height: AppSizes.spacingSmall),
            OutlinedButton(
              onPressed: _loadMonthlyStats,
              child: const Text(AppStrings.retry),
            ),
          ],
        ),
      );
    }

    return StatsCard(stats: _monthlyStats!);
  }

  Widget _buildHeader(BuildContext context) {
    return Row(
      children: [
        const Icon(
          Icons.sports_tennis,
          color: AppColors.primary,
          size: AppSizes.homeHeaderIconSize,
        ),
        const SizedBox(width: AppSizes.spacingMedium),
        const Expanded(
          child: Text(
            AppStrings.appName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.homeAppName,
          ),
        ),
        IconButton(
          tooltip: AppStrings.homeNotificationTooltip,
          onPressed: () {
            _showTemporaryMessage(
              context,
              AppStrings.homeNotificationUnavailable,
            );
          },
          icon: const Icon(
            Icons.notifications_none,
            color: AppColors.primary,
            size: AppSizes.homeNotificationIconSize,
          ),
        ),
        if (widget.onLogout != null)
          _isLoggingOut
              ? const Padding(
                  padding: EdgeInsets.all(AppSizes.spacingMedium),
                  child: SizedBox.square(
                    dimension: AppSizes.homeNotificationIconSize,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : IconButton(
                  tooltip: AppStrings.logoutTooltip,
                  onPressed: _logout,
                  icon: const Icon(
                    Icons.logout,
                    color: AppColors.primary,
                    size: AppSizes.homeNotificationIconSize,
                  ),
                ),
      ],
    );
  }
}
