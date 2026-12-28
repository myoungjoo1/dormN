import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/api/api_exception.dart';
import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/mypage/purchase_history_page.dart';
import 'package:frontend/features/chat/chat_unread_controller.dart';
import 'package:frontend/features/posts/post_list_page.dart';
import 'package:frontend/models/participation_history.dart';
import 'package:frontend/models/post.dart';
import 'package:frontend/models/user_profile.dart';

Post buildPost({String status = 'RECRUITING'}) => Post(
  id: 42,
  authorId: '00000000-0000-0000-0000-000000000002',
  productName: 'Participation history item',
  productUrl: null,
  imageUrl: null,
  totalPrice: 12000,
  totalQuantity: 12,
  hostQuantity: 2,
  deadline: DateTime.now().add(const Duration(hours: 3)),
  pickupLocation: 'Dorm lobby',
  shortfallPolicy: 'KEEP_BY_HOST',
  status: status,
  createdAt: DateTime.now(),
  authorRoomNumber: '717-2',
  joinedQuantity: 4,
  remainingQuantity: 6,
  participantCount: 3,
);

ParticipationHistory buildHistory(Post post, {bool wasRemoved = false}) =>
    ParticipationHistory(
      post: post,
      participationId: 15,
      quantity: 2,
      wasRemoved: wasRemoved,
      settlementId: null,
      settlementAmount: null,
      paymentStatus: null,
      pickupCompletedAt: null,
    );

class FakeHistoryApi extends DormNApi {
  FakeHistoryApi({this.participations = const []});

  List<ParticipationHistory> participations;
  bool failNextParticipationRequest = false;
  int feedCalls = 0;
  int profileCalls = 0;
  int hostedHistoryCalls = 0;
  int participationHistoryCalls = 0;
  int detailCalls = 0;

  @override
  Future<List<Post>> getPosts() async {
    feedCalls += 1;
    return [];
  }

  @override
  Future<UserProfile> getMyProfile(
    String accessToken, {
    Duration? timeout,
    bool debugLog = false,
  }) async {
    profileCalls += 1;
    return UserProfile(
      id: '00000000-0000-0000-0000-000000000001',
      roomNumber: '717-1',
      dormVerified: true,
      dormVerifiedAt: DateTime.now(),
      createdAt: DateTime.now(),
    );
  }

  @override
  Future<List<Post>> getMyPosts({required String accessToken}) async {
    hostedHistoryCalls += 1;
    return [];
  }

  @override
  Future<List<ParticipationHistory>> getMyParticipations({
    required String accessToken,
  }) async {
    participationHistoryCalls += 1;
    if (failNextParticipationRequest) {
      failNextParticipationRequest = false;
      throw const ApiException(503, 'TEMPORARY', 'Temporary error');
    }
    return participations;
  }

  @override
  Future<Post> getPost(int postId) async {
    detailCalls += 1;
    return participations.single.post;
  }
}

void main() {
  testWidgets('feed participation tab opens the participated history page', (
    tester,
  ) async {
    addTearDown(ChatUnreadController.instance.dispose);
    final api = FakeHistoryApi();
    await tester.pumpWidget(
      MaterialApp(
        home: PostListPage(
          api: api,
          identityProvider: () => (
            userId: '00000000-0000-0000-0000-000000000001',
            accessToken: 'test-token',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('참여내역'));
    await tester.pumpAndSettle();

    expect(find.text('공동구매 내역'), findsOneWidget);
    expect(find.text('내가 참여한 내역'), findsOneWidget);
    // The feed reads once for card actions; the history page loads its own list.
    expect(api.participationHistoryCalls, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    ChatUnreadController.instance.dispose();
  });

  testWidgets('participation history shows an empty state', (tester) async {
    final api = FakeHistoryApi();
    await tester.pumpWidget(
      MaterialApp(
        home: PurchaseHistoryPage(
          initialTab: PurchaseHistoryTab.participated,
          api: api,
          accessTokenProvider: () => 'test-token',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('공동구매 내역이 없습니다.'), findsOneWidget);
    expect(api.participationHistoryCalls, 1);
    expect(api.hostedHistoryCalls, 1);
  });

  testWidgets('participation history retries after an API error', (
    tester,
  ) async {
    final api = FakeHistoryApi()..failNextParticipationRequest = true;
    await tester.pumpWidget(
      MaterialApp(
        home: PurchaseHistoryPage(
          initialTab: PurchaseHistoryTab.participated,
          api: api,
          accessTokenProvider: () => 'test-token',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Temporary error'), findsOneWidget);
    await tester.tap(find.text('다시 시도'));
    await tester.pumpAndSettle();

    expect(api.participationHistoryCalls, 2);
    expect(find.text('공동구매 내역이 없습니다.'), findsOneWidget);
  });

  testWidgets('selecting a participation opens its post detail', (
    tester,
  ) async {
    final post = buildPost(status: 'CLOSED');
    final api = FakeHistoryApi(participations: [buildHistory(post)]);
    await tester.pumpWidget(
      MaterialApp(
        home: PurchaseHistoryPage(
          initialTab: PurchaseHistoryTab.participated,
          api: api,
          accessTokenProvider: () => 'test-token',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(post.productName));
    await tester.pumpAndSettle();

    expect(api.detailCalls, 1);
    expect(find.text('공동구매 상세'), findsOneWidget);
    expect(find.text(post.productName), findsOneWidget);
  });

  testWidgets('participation history keeps a removed entry visible', (
    tester,
  ) async {
    final post = buildPost();
    final api = FakeHistoryApi(
      participations: [buildHistory(post, wasRemoved: true)],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: PurchaseHistoryPage(
          initialTab: PurchaseHistoryTab.participated,
          api: api,
          accessTokenProvider: () => 'test-token',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(post.productName), findsOneWidget);
    expect(find.text('모집자와 합의 후 참여 제외'), findsOneWidget);
    expect(find.text('정산 대기'), findsNothing);
  });
}
