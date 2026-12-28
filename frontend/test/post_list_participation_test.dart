import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/api/api_exception.dart';
import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/chat/chat_unread_controller.dart';
import 'package:frontend/features/posts/post_detail_page.dart';
import 'package:frontend/features/posts/post_list_page.dart';
import 'package:frontend/models/participation_history.dart';
import 'package:frontend/models/post.dart';
import 'package:frontend/models/user_profile.dart';

const _userA = 'user-a';
const _userB = 'user-b';
const _host = 'post-host';

Post _post(
  int id,
  String status, {
  String authorId = _host,
  DateTime? deadline,
}) => Post(
  id: id,
  authorId: authorId,
  productName: 'Product $id',
  productUrl: null,
  imageUrl: null,
  totalPrice: 12000,
  totalQuantity: 12,
  hostQuantity: 2,
  deadline: deadline ?? DateTime.now().add(const Duration(hours: 3)),
  pickupLocation: 'Dorm lobby',
  shortfallPolicy: 'KEEP_BY_HOST',
  status: status,
  createdAt: DateTime.now(),
  authorRoomNumber: '717-2',
  joinedQuantity: 4,
  remainingQuantity: 6,
  participantCount: 3,
);

ParticipationHistory _history(Post post, {bool wasRemoved = false}) =>
    ParticipationHistory(
      post: post,
      participationId: post.id + 100,
      quantity: 2,
      wasRemoved: wasRemoved,
      settlementId: null,
      settlementAmount: null,
      paymentStatus: null,
      pickupCompletedAt: null,
    );

class _FeedApi extends DormNApi {
  _FeedApi({required this.posts, this.participationsByToken = const {}});

  List<Post> posts;
  Map<String, List<ParticipationHistory>> participationsByToken;
  bool failNextParticipationRequest = false;
  int postListCalls = 0;
  int participationCalls = 0;
  final tokensUsed = <String>[];

  @override
  Future<List<Post>> getPosts() async {
    postListCalls += 1;
    return posts;
  }

  @override
  Future<UserProfile> getMyProfile(
    String accessToken, {
    Duration? timeout,
    bool debugLog = false,
  }) async => UserProfile(
    id: accessToken == 'token-b' ? _userB : _userA,
    roomNumber: '717-2',
    dormVerified: true,
    dormVerifiedAt: DateTime.now(),
    createdAt: DateTime.now(),
  );

  @override
  Future<List<ParticipationHistory>> getMyParticipations({
    required String accessToken,
  }) async {
    participationCalls += 1;
    tokensUsed.add(accessToken);
    if (failNextParticipationRequest) {
      failNextParticipationRequest = false;
      throw const ApiException(503, 'TEMPORARY', 'Temporary error');
    }
    return participationsByToken[accessToken] ?? const [];
  }

  @override
  Future<Post> getPost(int postId) async =>
      posts.singleWhere((post) => post.id == postId);
}

FeedIdentity _identity(String userId, String accessToken) =>
    (userId: userId, accessToken: accessToken);

void _useTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _disposeFeedAndUnreadTimer(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  ChatUnreadController.instance.dispose();
}

void main() {
  testWidgets(
    'feed actions cover every post status, participation, and author',
    (tester) async {
      _useTallViewport(tester);
      final posts = [
        _post(1, 'RECRUITING'),
        _post(2, 'RECRUITING'),
        _post(3, 'RECRUITING', authorId: _userA),
        _post(4, 'CLOSED'),
        _post(5, 'CLOSED'),
        _post(6, 'CLOSED', authorId: _userA),
        _post(7, 'ORDERED'),
        _post(8, 'ARRIVED'),
        _post(9, 'PICKUP', authorId: _userA),
        _post(10, 'COMPLETED', authorId: _userA),
        _post(11, 'CANCELLED'),
      ];
      final api = _FeedApi(
        posts: posts,
        participationsByToken: {
          'token-a': [
            _history(posts[1]),
            _history(posts[4]),
            _history(posts[7]),
            _history(posts[9]),
            _history(posts[10]),
          ],
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PostListPage(
            api: api,
            identityProvider: () => _identity(_userA, 'token-a'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('참여하기'), findsOneWidget);
      expect(find.text('참여완료'), findsNWidgets(3));
      expect(find.text('관리하기'), findsNWidgets(3));
      expect(find.text('상세보기'), findsNWidgets(4));
      expect(find.text('상태 확인 필요'), findsNothing);
      expect(api.participationCalls, 1);
      await _disposeFeedAndUnreadTimer(tester);
    },
  );

  testWidgets('guest can browse and sees join only for recruiting posts', (
    tester,
  ) async {
    final api = _FeedApi(posts: [_post(1, 'RECRUITING'), _post(2, 'CLOSED')]);
    await tester.pumpWidget(
      MaterialApp(
        home: PostListPage(api: api, identityProvider: () => null),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('참여하기'), findsOneWidget);
    expect(find.text('상세보기'), findsOneWidget);
    expect(find.text('참여완료'), findsNothing);
    expect(find.text('관리하기'), findsNothing);
    expect(api.participationCalls, 0);
    await _disposeFeedAndUnreadTimer(tester);
  });

  testWidgets('removed participant is shown as excluded and cannot rejoin', (
    tester,
  ) async {
    final post = _post(1, 'RECRUITING');
    final api = _FeedApi(
      posts: [post],
      participationsByToken: {
        'token-a': [_history(post, wasRemoved: true)],
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: PostListPage(
          api: api,
          identityProvider: () => _identity(_userA, 'token-a'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('참여 제외'), findsOneWidget);
    expect(find.text('참여하기'), findsNothing);
    await _disposeFeedAndUnreadTimer(tester);
  });

  testWidgets('expired recruiting post no longer advertises participation', (
    tester,
  ) async {
    final expired = _post(
      1,
      'RECRUITING',
      deadline: DateTime.now().subtract(const Duration(minutes: 1)),
    );
    final api = _FeedApi(posts: [expired]);
    await tester.pumpWidget(
      MaterialApp(
        home: PostListPage(api: api, identityProvider: () => null),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('● 마감 처리 중'), findsOneWidget);
    expect(find.text('참여하기'), findsNothing);
    expect(find.text('상세보기'), findsOneWidget);
    await _disposeFeedAndUnreadTimer(tester);
  });

  testWidgets('participation lookup failure remains unknown and can retry', (
    tester,
  ) async {
    final api = _FeedApi(posts: [_post(1, 'RECRUITING')])
      ..failNextParticipationRequest = true;
    await tester.pumpWidget(
      MaterialApp(
        home: PostListPage(
          api: api,
          identityProvider: () => _identity(_userA, 'token-a'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('참여 상태를 확인하지 못했습니다. 다시 시도해 주세요.'), findsOneWidget);
    expect(find.text('상태 확인 필요'), findsOneWidget);
    expect(find.text('참여하기'), findsNothing);
    await tester.tap(find.text('다시 시도'));
    await tester.pumpAndSettle();

    expect(api.participationCalls, 2);
    expect(find.text('참여하기'), findsOneWidget);
    expect(find.text('상태 확인 필요'), findsNothing);
    await _disposeFeedAndUnreadTimer(tester);
  });

  testWidgets('returning from detail refreshes participation state', (
    tester,
  ) async {
    final post = _post(1, 'RECRUITING');
    final api = _FeedApi(posts: [post]);
    await tester.pumpWidget(
      MaterialApp(
        home: PostListPage(
          api: api,
          identityProvider: () => _identity(_userA, 'token-a'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('참여하기'));
    await tester.pumpAndSettle();
    expect(find.byType(PostDetailPage), findsOneWidget);
    api.participationsByToken = {
      'token-a': [_history(post)],
    };
    Navigator.of(tester.element(find.byType(PostDetailPage)))
        .pop({'changed': true});
    await tester.pumpAndSettle();

    expect(api.postListCalls, 2);
    expect(api.participationCalls, 2);
    expect(find.text('참여완료'), findsOneWidget);
    expect(find.text('참여하기'), findsNothing);
    await _disposeFeedAndUnreadTimer(tester);
  });

  testWidgets(
    'account changes and logout clear then reload participation ids',
    (tester) async {
      _useTallViewport(tester);
      final post = _post(1, 'RECRUITING');
      final api = _FeedApi(
        posts: [post],
        participationsByToken: {
          'token-a': [_history(post)],
          'token-b': const [],
        },
      );
      FeedIdentity? identity = _identity(_userA, 'token-a');
      final identityChanges = StreamController<FeedIdentity?>.broadcast();
      addTearDown(identityChanges.close);

      await tester.pumpWidget(
        MaterialApp(
          home: PostListPage(
            api: api,
            identityProvider: () => identity,
            identityChanges: identityChanges.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('참여완료'), findsOneWidget);

      identity = _identity(_userB, 'token-b');
      identityChanges.add(identity);
      await tester.pumpAndSettle();
      expect(find.text('참여하기'), findsOneWidget);

      identity = null;
      identityChanges.add(null);
      await tester.pumpAndSettle();
      expect(find.text('참여하기'), findsOneWidget);
      expect(api.tokensUsed, ['token-a', 'token-b']);
      await _disposeFeedAndUnreadTimer(tester);
    },
  );
}
