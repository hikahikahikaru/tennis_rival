import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/constants/app_theme.dart';
import 'package:mobile/models/match_history_item.dart';
import 'package:mobile/models/match_history_query.dart';
import 'package:mobile/models/match_registration.dart';
import 'package:mobile/models/user_model.dart';
import 'package:mobile/repositories/match_history_repository.dart';
import 'package:mobile/repositories/match_registration_repository.dart';
import 'package:mobile/repositories/user_repository.dart';
import 'package:mobile/screens/match_entry_screen.dart';
import 'package:mobile/services/match_history_service.dart';
import 'package:mobile/services/match_registration_service.dart';
import 'package:mobile/services/opponent_service.dart';

const authenticatedUserId = '44444444-4444-4444-4444-444444444444';
const opponentUserId = '55555555-5555-5555-5555-555555555555';

void main() {
  testWidgets('試合登録と対戦相手取得に認証ユーザーIDを渡す', (tester) async {
    final opponentRepository = _FakeUserRepository();
    OpponentService.instance.userRepository = opponentRepository;
    OpponentService.instance.clearCache();
    addTearDown(OpponentService.instance.clearCache);

    final registrationRepository = _FakeRegistrationRepository();
    final historyService = MatchHistoryService(
      repository: _EmptyMatchHistoryRepository(),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: MatchEntryScreen(
          currentUserId: authenticatedUserId,
          opponentService: OpponentService.instance,
          matchRegistrationService: MatchRegistrationService(
            repository: registrationRepository,
          ),
          matchHistoryService: historyService,
        ),
      ),
    );

    await tester.tap(find.text('1セット'));
    await tester.pump();
    await tester.tap(find.text('未選択'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('対戦相手A'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('-').at(0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('6'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('-').at(0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('入力内容を確認'));
    await tester.tap(find.text('入力内容を確認'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('相手に確認依頼を送る'));
    await tester.tap(find.text('相手に確認依頼を送る'));
    await tester.pumpAndSettle();

    expect(opponentRepository.requestedUserIds, [authenticatedUserId]);
    expect(
      registrationRepository.registration?.currentUserId,
      authenticatedUserId,
    );
    expect(
      registrationRepository.registration?.opponentUserId,
      opponentUserId,
    );
  });
}

class _FakeUserRepository extends UserRepository {
  final List<String> requestedUserIds = [];

  @override
  Future<List<UserModel>> fetchGroupOpponents(String userId) async {
    requestedUserIds.add(userId);
    return const [
      UserModel(
        id: opponentUserId,
        name: '対戦相手A',
      ),
    ];
  }
}

class _FakeRegistrationRepository implements MatchRegistrationRepository {
  MatchRegistration? registration;

  @override
  Future<String> registerMatch(MatchRegistration registration) async {
    this.registration = registration;
    return 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
  }
}

class _EmptyMatchHistoryRepository implements MatchHistoryRepository {
  @override
  Future<List<MatchHistoryItem>> fetchRecentMatches(
      String currentUserId) async {
    return const [];
  }

  @override
  Future<List<MatchHistoryItem>> fetchMatches(
    MatchHistoryQuery query,
  ) async {
    return const [];
  }
}
