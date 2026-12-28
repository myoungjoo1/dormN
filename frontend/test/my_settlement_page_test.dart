import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/chat/chat_room_page.dart';
import 'package:frontend/features/settlements/my_settlement_page.dart';
import 'package:frontend/models/chat_message.dart';
import 'package:frontend/models/chat_room.dart';
import 'package:frontend/models/pickup.dart';
import 'package:frontend/models/post.dart';
import 'package:frontend/models/settlement.dart';

const _participantId = '00000000-0000-0000-0000-000000000002';
const _hostId = '00000000-0000-0000-0000-000000000001';

Post _post({String status = 'CLOSED'}) => Post(
  id: 5,
  authorId: _hostId,
  productName: '마라탕 공동구매',
  productUrl: null,
  imageUrl: null,
  totalPrice: 22900,
  totalQuantity: 3,
  hostQuantity: 1,
  deadline: DateTime(2026, 12, 27),
  pickupLocation: '기숙사 로비',
  shortfallPolicy: 'KEEP_BY_HOST',
  status: status,
  createdAt: DateTime(2026, 12, 20),
  authorRoomNumber: '717-1',
  joinedQuantity: 2,
  remainingQuantity: 0,
  participantCount: 2,
);

Settlement _settlement(String paymentStatus) => Settlement(
  id: 18,
  participationId: 25,
  quantity: 1,
  pickupCompletedAt: null,
  amount: 7633,
  paymentStatus: paymentStatus,
  sentAt: paymentStatus == 'UNPAID' ? null : DateTime(2026, 12, 27, 1),
  confirmedAt: paymentStatus == 'CONFIRMED' ? DateTime(2026, 12, 27, 2) : null,
  createdAt: DateTime(2026, 12, 27),
);

class _SettlementApi extends DormNApi {
  _SettlementApi({required this.settlement, String postStatus = 'CLOSED'})
    : testPost = _post(status: postStatus);

  Post testPost;
  Settlement settlement;
  Completer<Settlement>? sendCompleter;
  int sentRequests = 0;
  int settlementLoads = 0;
  int directChatRequests = 0;
  int pickupRequests = 0;

  @override
  Future<Post> getPost(int postId) async => testPost;

  @override
  Future<Settlement> getMySettlement({
    required int postId,
    required String accessToken,
  }) async {
    settlementLoads += 1;
    return settlement;
  }

  @override
  Future<SettlementAccount> getPostSettlementAccount({
    required int postId,
    required String accessToken,
  }) async => const SettlementAccount(
    bankName: '테스트은행',
    accountNumber: '1234',
    accountHolderName: '모집자',
  );

  @override
  Future<Settlement> markSettlementSent({
    required int settlementId,
    required String accessToken,
  }) {
    sentRequests += 1;
    final completer = sendCompleter;
    if (completer != null) return completer.future;
    settlement = _settlement('SENT');
    return Future.value(settlement);
  }

  @override
  Future<ChatRoom> createDirectChat({
    required String userId,
    required String accessToken,
  }) async {
    directChatRequests += 1;
    return ChatRoom(
      id: 40,
      roomType: 'DM',
      postId: null,
      productName: null,
      otherUserId: userId,
      otherUserRoomNumber: '717-1',
      createdAt: DateTime(2026, 12, 27),
    );
  }

  @override
  Future<List<ChatMessage>> getRoomMessages({
    required int roomId,
    required String accessToken,
    int? beforeId,
    int limit = 50,
  }) async => [];

  @override
  Future<void> markChatRoomRead({
    required int roomId,
    required int lastReadMessageId,
    required String accessToken,
  }) async {}

  @override
  Future<PickupCompletion> completePickup({
    required int participationId,
    required String accessToken,
  }) async {
    pickupRequests += 1;
    final completedAt = DateTime(2026, 12, 28, 12);
    settlement = Settlement(
      id: settlement.id,
      participationId: settlement.participationId,
      quantity: settlement.quantity,
      pickupCompletedAt: completedAt,
      amount: settlement.amount,
      paymentStatus: settlement.paymentStatus,
      sentAt: settlement.sentAt,
      confirmedAt: settlement.confirmedAt,
      createdAt: settlement.createdAt,
    );
    return PickupCompletion(
      participationId: participationId,
      postId: testPost.id,
      pickupCompletedAt: completedAt,
      postStatus: testPost.status,
    );
  }
}

MySettlementPage _settlementPage(
  _SettlementApi api, {
  VoidCallback? onOpenParticipationHistory,
}) => MySettlementPage(
  postId: 5,
  api: api,
  accessTokenProvider: () => 'test-token',
  currentUserIdProvider: () => _participantId,
  onOpenParticipationHistory: onOpenParticipationHistory,
  connectChatWebSocket: false,
);

Widget _page(_SettlementApi api, {VoidCallback? onOpenParticipationHistory}) =>
    MaterialApp(
      home: _settlementPage(
        api,
        onOpenParticipationHistory: onOpenParticipationHistory,
      ),
    );

void main() {
  testWidgets('SENT keeps settlement details and navigation visible', (
    tester,
  ) async {
    await tester.pumpWidget(
      _page(
        _SettlementApi(settlement: _settlement('SENT')),
        onOpenParticipationHistory: () {},
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('마라탕 공동구매'), findsOneWidget);
    expect(find.text('7633원'), findsOneWidget);
    expect(find.text('모집자의 입금 확인을 기다리는 중입니다.'), findsOneWidget);
    expect(find.text('모집자와 1:1 채팅'), findsOneWidget);
    expect(find.text('참여내역으로 돌아가기'), findsOneWidget);
    expect(tester.getRect(find.text('마라탕 공동구매')).height, greaterThan(0));
  });

  testWidgets('CONFIRMED keeps details visible and shows completed status', (
    tester,
  ) async {
    await tester.pumpWidget(
      _page(
        _SettlementApi(
          settlement: _settlement('CONFIRMED'),
          postStatus: 'COMPLETED',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('마라탕 공동구매'), findsOneWidget);
    expect(find.text('정산이 완료되었습니다.'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('거래 완료'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('거래 완료'), findsOneWidget);
  });

  testWidgets('cancelled trade does not offer payment and remains navigable', (
    tester,
  ) async {
    await tester.pumpWidget(
      _page(
        _SettlementApi(
          settlement: _settlement('UNPAID'),
          postStatus: 'CANCELLED',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('취소된 거래입니다. 송금할 필요가 없습니다.'), findsOneWidget);
    expect(find.text('송금했어요'), findsNothing);
  });

  testWidgets('sending marks SENT once and preserves the page', (tester) async {
    final api = _SettlementApi(settlement: _settlement('UNPAID'));
    api.sendCompleter = Completer<Settlement>();
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();

    await tester.tap(find.text('송금했어요'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('송금했어요').last);
    await tester.pump(const Duration(milliseconds: 300));

    expect(api.sentRequests, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final sendingButton = find.ancestor(
      of: find.byType(CircularProgressIndicator),
      matching: find.byType(FilledButton),
    );
    expect(sendingButton, findsOneWidget);
    expect(tester.widget<FilledButton>(sendingButton).onPressed, isNull);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('마라탕 공동구매'), findsOneWidget);

    api.settlement = _settlement('SENT');
    api.sendCompleter!.complete(api.settlement);
    await tester.pumpAndSettle();

    expect(find.text('모집자의 입금 확인을 기다리는 중입니다.'), findsOneWidget);
    expect(api.sentRequests, 1);
  });

  testWidgets('resume reloads the host confirmation from the server', (
    tester,
  ) async {
    final api = _SettlementApi(settlement: _settlement('SENT'));
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();
    final previousLoads = api.settlementLoads;

    api.settlement = _settlement('CONFIRMED');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(api.settlementLoads, greaterThan(previousLoads));
    expect(find.text('정산이 완료되었습니다.'), findsOneWidget);
  });

  testWidgets(
    'server status changes are returned to the previous history flow',
    (tester) async {
      final api = _SettlementApi(settlement: _settlement('SENT'));
      Map<String, dynamic>? settlementResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  settlementResult = await Navigator.of(context)
                      .push<Map<String, dynamic>>(
                        MaterialPageRoute(builder: (_) => _settlementPage(api)),
                      );
                },
                child: const Text('Open settlement'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open settlement'));
      await tester.pumpAndSettle();

      api.settlement = _settlement('CONFIRMED');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      await tester.pumpAndSettle();

      expect(settlementResult?['changed'], true);
    },
  );

  testWidgets('PICKUP lets the participant confirm receipt in the same page', (
    tester,
  ) async {
    final api = _SettlementApi(
      settlement: _settlement('CONFIRMED'),
      postStatus: 'PICKUP',
    );
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();

    final pickupButton = find.widgetWithText(FilledButton, '상품 수령 완료');
    await tester.scrollUntilVisible(
      pickupButton,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(pickupButton);
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsOneWidget);
    expect(pickupButton, findsOneWidget);
    await tester.tap(pickupButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '수령 완료'));
    await tester.pumpAndSettle();

    expect(api.pickupRequests, 1);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('수령 완료 처리되었습니다.'), findsOneWidget);
  });

  testWidgets('history and host chat actions use existing navigation and API', (
    tester,
  ) async {
    final api = _SettlementApi(settlement: _settlement('SENT'));
    var historyOpens = 0;
    await tester.pumpWidget(
      _page(api, onOpenParticipationHistory: () => historyOpens += 1),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('참여내역으로 돌아가기'));
    expect(historyOpens, 1);

    await tester.tap(find.text('모집자와 1:1 채팅'));
    await tester.pumpAndSettle();
    expect(api.directChatRequests, 1);
    expect(find.byType(ChatRoomPage), findsOneWidget);
  });

  testWidgets('android back returns from settlement to the previous screen', (
    tester,
  ) async {
    final api = _SettlementApi(settlement: _settlement('SENT'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(builder: (_) => _settlementPage(api)),
              ),
              child: const Text('Open settlement'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open settlement'));
    await tester.pumpAndSettle();
    expect(find.text('마라탕 공동구매'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Open settlement'), findsOneWidget);
  });
}
