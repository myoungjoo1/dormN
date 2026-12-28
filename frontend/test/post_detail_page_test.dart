import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

import 'package:frontend/core/api/api_exception.dart';
import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/chat/chat_room_page.dart';
import 'package:frontend/features/posts/post_detail_page.dart';
import 'package:frontend/features/verification/location_verification_page.dart';
import 'package:frontend/models/participation.dart';
import 'package:frontend/models/chat_room.dart';
import 'package:frontend/models/post.dart';
import 'package:frontend/models/user_profile.dart';

Post buildPost({
  String status = 'RECRUITING',
  int remainingQuantity = 6,
  String quantityUnit = 'PIECE',
  DateTime? deadline,
}) {
  return Post(
    id: 1,
    authorId: '00000000-0000-0000-0000-000000000001',
    productName: 'Test product',
    productUrl: 'https://example.com/item',
    imageUrl: null,
    totalPrice: 22900,
    quantityUnit: quantityUnit,
    totalQuantity: 24,
    hostQuantity: 4,
    deadline: deadline ?? DateTime.now().add(const Duration(hours: 2)),
    pickupLocation: 'Dorm lobby',
    shortfallPolicy: 'KEEP_BY_HOST',
    status: status,
    createdAt: DateTime.now(),
    authorRoomNumber: '717-1호',
    joinedQuantity: 14,
    remainingQuantity: remainingQuantity,
    participantCount: 3,
  );
}

UserProfile buildProfile({String? roomNumber, required bool dormVerified}) {
  return UserProfile(
    id: '00000000-0000-0000-0000-000000000002',
    roomNumber: roomNumber,
    dormVerified: dormVerified,
    dormVerifiedAt: dormVerified ? DateTime.now() : null,
    createdAt: DateTime.now(),
  );
}

class FakeDormNApi extends DormNApi {
  FakeDormNApi({
    required this.testPost,
    required this.profile,
    this.participationError,
  }) : super();

  final Post testPost;
  UserProfile profile;
  final ApiException? participationError;
  bool isJoined = false;
  int participationCalls = 0;
  int quoteCalls = 0;
  int joinCalls = 0;
  int roomUpdateCalls = 0;
  int locationCheckCalls = 0;
  int directChatCalls = 0;
  String? directChatUserId;
  String? directChatAccessToken;

  @override
  Future<Post> getPost(int postId) async => testPost;

  @override
  Future<UserProfile> getMyProfile(
    String accessToken, {
    Duration? timeout,
    bool debugLog = false,
  }) async => profile;

  @override
  Future<UserProfile> updateMyProfile({
    required String roomNumber,
    required String accessToken,
  }) async {
    roomUpdateCalls += 1;
    profile = buildProfile(roomNumber: roomNumber, dormVerified: false);
    return profile;
  }

  @override
  Future<UserProfile> submitLocationCheck({
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required String accessToken,
  }) async {
    locationCheckCalls += 1;
    profile = buildProfile(roomNumber: profile.roomNumber, dormVerified: true);
    return profile;
  }

  @override
  Future<MyParticipation> getMyParticipation({
    required int postId,
    required String accessToken,
  }) async {
    participationCalls += 1;
    final error = participationError;
    if (error != null) throw error;
    return MyParticipation(
      isJoined: isJoined,
      participationId: isJoined ? 99 : null,
      quantity: isJoined ? 1 : null,
    );
  }

  @override
  Future<ParticipationQuote> quoteParticipation({
    required int postId,
    required int quantity,
    required String accessToken,
  }) async {
    quoteCalls += 1;
    return ParticipationQuote(
      postId: postId,
      quantity: quantity,
      estimatedAmount: 22900 * quantity ~/ 24,
      remainingQuantityAfterJoin: testPost.remainingQuantity - quantity,
    );
  }

  @override
  Future<Participation> joinPost({
    required int postId,
    required int quantity,
    required String accessToken,
  }) async {
    joinCalls += 1;
    isJoined = true;
    return Participation(
      id: 99,
      postId: postId,
      userId: profile.id,
      quantity: quantity,
      createdAt: DateTime.now(),
    );
  }

  @override
  Future<ChatRoom> createDirectChat({
    required String userId,
    required String accessToken,
  }) async {
    directChatCalls += 1;
    directChatUserId = userId;
    directChatAccessToken = accessToken;
    return ChatRoom(
      id: 17,
      roomType: 'DM',
      postId: null,
      productName: null,
      otherUserId: userId,
      otherUserRoomNumber: '717-1',
      createdAt: DateTime.now(),
    );
  }
}

class FakeLocationDevice implements LocationDevice {
  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;

  @override
  Future<LocationPermission> requestPermission() async =>
      LocationPermission.whileInUse;

  @override
  Future<LocationAccuracyStatus> getAccuracyStatus() async =>
      LocationAccuracyStatus.precise;

  @override
  Future<LocationMeasurement> getCurrentLocation() async =>
      const LocationMeasurement(
        latitude: 37.5,
        longitude: 126.9,
        accuracyMeters: 5,
      );

  @override
  Future<bool> openAppSettings() async => true;

  @override
  Future<bool> openLocationSettings() async => true;
}

Widget buildPage({
  required PostLoader loader,
  String? currentUserId,
  ParticipationLoader? participationLoader,
  QuoteLoader? quoteLoader,
  JoinLoader? joinLoader,
  FakeDormNApi? api,
}) {
  final pageApi =
      api ??
      FakeDormNApi(
        testPost: buildPost(),
        profile: buildProfile(roomNumber: '717-2', dormVerified: true),
      );
  return MaterialApp(
    home: PostDetailPage(
      postId: 1,
      api: pageApi,
      postLoader: loader,
      currentUserIdProvider: () => currentUserId,
      accessTokenProvider: () => 'access-token',
      participationLoader:
          participationLoader ??
          (_, _) async => const MyParticipation(
            isJoined: false,
            participationId: null,
            quantity: null,
          ),
      quoteLoader:
          quoteLoader ??
          ((postId, quantity, token) async {
            return ParticipationQuote(
              postId: postId,
              quantity: quantity,
              estimatedAmount: 22900 * quantity ~/ 24,
              remainingQuantityAfterJoin: 6 - quantity,
            );
          }),
      joinLoader:
          joinLoader ??
          ((postId, quantity, token) async {
            return Participation(
              id: 99,
              postId: postId,
              userId: '00000000-0000-0000-0000-000000000002',
              quantity: quantity,
              createdAt: DateTime.now(),
            );
          }),
    ),
  );
}

Widget buildDefaultApiPage({
  required FakeDormNApi api,
  required String currentUserId,
  LocationDevice? locationDevice,
}) {
  return MaterialApp(
    home: PostDetailPage(
      postId: api.testPost.id,
      api: api,
      currentUserIdProvider: () => currentUserId,
      accessTokenProvider: () => 'access-token',
      locationDevice: locationDevice,
    ),
  );
}

void main() {
  testWidgets('loads and displays the server post', (tester) async {
    final post = buildPost();
    var calls = 0;
    await tester.pumpWidget(
      buildPage(
        loader: (_) async {
          calls += 1;
          return post;
        },
        currentUserId: '00000000-0000-0000-0000-000000000002',
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.text('Test product'), findsOneWidget);
    expect(find.text('남은 모집 수량 6개'), findsOneWidget);
    expect(find.text('공동구매 참여하기'), findsOneWidget);
  });

  testWidgets(
    'serving unit is used throughout detail and expired join is disabled',
    (tester) async {
      final post = buildPost(
        quantityUnit: 'SERVING',
        deadline: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      await tester.pumpWidget(
        buildPage(
          loader: (_) async => post,
          currentUserId: '00000000-0000-0000-0000-000000000002',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('예상 1인분당 가격'), findsOneWidget);
      expect(find.text('전체 인분'), findsOneWidget);
      expect(find.text('모집자 구매 인분'), findsOneWidget);
      expect(find.text('남은 모집 수량 6인분'), findsOneWidget);
      expect(find.text('모집 마감 시간이 지났습니다'), findsOneWidget);
      expect(find.text('공동구매 참여하기'), findsNothing);
    },
  );

  testWidgets('retries after a detail request failure', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      buildPage(
        loader: (_) async {
          calls += 1;
          if (calls == 1) {
            throw const ApiException(503, 'TEMPORARY', 'temporary');
          }
          return buildPost();
        },
        currentUserId: '00000000-0000-0000-0000-000000000002',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('게시글을 불러오지 못했습니다.'), findsOneWidget);
    await tester.tap(find.text('다시 시도'));
    await tester.pumpAndSettle();

    expect(calls, 2);
    expect(find.text('Test product'), findsOneWidget);
  });

  testWidgets('shows a not-found message without retry for 404', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildPage(
        loader: (_) async =>
            throw const ApiException(404, 'POST_NOT_FOUND', 'not found'),
        currentUserId: '00000000-0000-0000-0000-000000000002',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('게시글을 찾을 수 없습니다.'), findsOneWidget);
    expect(find.text('다시 시도'), findsNothing);
  });

  testWidgets('hides participation area for the post author', (tester) async {
    await tester.pumpWidget(
      buildPage(
        loader: (_) async => buildPost(),
        currentUserId: '00000000-0000-0000-0000-000000000001',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('공동구매 참여하기'), findsNothing);
    expect(find.text('Test product'), findsOneWidget);
  });

  testWidgets(
    'does not show a participation lookup error for an unverified user',
    (tester) async {
      final api = FakeDormNApi(
        testPost: buildPost(),
        profile: buildProfile(roomNumber: null, dormVerified: false),
        participationError: const ApiException(
          403,
          'DORM_VERIFICATION_REQUIRED',
          'Dorm verification is required',
        ),
      );
      await tester.pumpWidget(
        buildDefaultApiPage(
          api: api,
          currentUserId: '00000000-0000-0000-0000-000000000002',
        ),
      );
      await tester.pumpAndSettle();

      expect(api.participationCalls, 1);
      expect(find.text('호실 등록 후 참여하기'), findsOneWidget);
      expect(find.text('참여 여부를 확인하지 못했습니다. 잠시 후 다시 시도해주세요.'), findsNothing);
    },
  );

  testWidgets(
    'registers a legacy roomless account, re-verifies GPS, and returns to its post',
    (tester) async {
      final api = FakeDormNApi(
        testPost: buildPost(),
        profile: buildProfile(roomNumber: null, dormVerified: true),
      );
      await tester.pumpWidget(
        buildDefaultApiPage(
          api: api,
          currentUserId: '00000000-0000-0000-0000-000000000002',
          locationDevice: FakeLocationDevice(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('호실 등록 후 참여하기'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '717-2');
      await tester.tap(find.text('호실 등록하고 계속하기'));
      await tester.pumpAndSettle();

      expect(api.roomUpdateCalls, 1);
      expect(find.text('기숙사 위치 인증'), findsOneWidget);
      await tester.tap(find.text('현재 위치 확인'));
      await tester.pumpAndSettle();

      expect(api.locationCheckCalls, 1);
      expect(find.text('공동구매 참여 확인'), findsOneWidget);
      await tester.tap(find.text('취소'));
      await tester.pumpAndSettle();
      expect(find.text('Test product'), findsOneWidget);
      expect(find.text('공동구매 참여하기'), findsOneWidget);
    },
  );

  testWidgets(
    'unverified users can view details and return from GPS without joining',
    (tester) async {
      final api = FakeDormNApi(
        testPost: buildPost(),
        profile: buildProfile(roomNumber: '717-2', dormVerified: false),
      );
      await tester.pumpWidget(
        buildDefaultApiPage(
          api: api,
          currentUserId: '00000000-0000-0000-0000-000000000002',
          locationDevice: FakeLocationDevice(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Test product'), findsOneWidget);
      expect(find.text('기숙사 인증 후 참여하기'), findsOneWidget);
      await tester.tap(find.text('기숙사 인증 후 참여하기'));
      await tester.pumpAndSettle();

      expect(find.text('기숙사 위치 인증'), findsOneWidget);
      await tester.tap(find.text('나중에 하기'));
      await tester.pumpAndSettle();

      expect(find.text('공동구매 상세'), findsOneWidget);
      expect(find.text('Test product'), findsOneWidget);
      expect(api.joinCalls, 0);
      expect(api.profile.dormVerified, isFalse);
    },
  );

  testWidgets(
    'uses the default API methods for a verified member participation',
    (tester) async {
      final api = FakeDormNApi(
        testPost: buildPost(),
        profile: buildProfile(roomNumber: '717-2', dormVerified: true),
      );
      await tester.pumpWidget(
        buildDefaultApiPage(
          api: api,
          currentUserId: '00000000-0000-0000-0000-000000000002',
        ),
      );
      await tester.pumpAndSettle();

      expect(api.participationCalls, 1);
      expect(api.quoteCalls, 1);
      expect(find.text('954원'), findsWidgets);

      await tester.tap(find.text('공동구매 참여하기'));
      await tester.pumpAndSettle();
      expect(find.text('공동구매 참여 확인'), findsOneWidget);

      await tester.tap(find.text('참여 확정'));
      await tester.pumpAndSettle();

      expect(api.joinCalls, 1);
      expect(api.participationCalls, 3);
      expect(find.text('참여 완료'), findsOneWidget);
    },
  );

  testWidgets('does not query participation for the post author', (
    tester,
  ) async {
    final post = buildPost();
    final api = FakeDormNApi(
      testPost: post,
      profile: buildProfile(roomNumber: null, dormVerified: false),
    );
    await tester.pumpWidget(
      buildDefaultApiPage(api: api, currentUserId: post.authorId),
    );
    await tester.pumpAndSettle();

    expect(api.participationCalls, 0);
    expect(api.quoteCalls, 0);
    expect(find.text('공동구매 참여하기'), findsNothing);
  });

  testWidgets('shows the current participation instead of join controls', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildPage(
        loader: (_) async => buildPost(),
        currentUserId: '00000000-0000-0000-0000-000000000002',
        participationLoader: (_, _) async => const MyParticipation(
          isJoined: true,
          participationId: 55,
          quantity: 4,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('참여 완료'), findsOneWidget);
    expect(find.text('신청 수량 4개'), findsOneWidget);
    expect(find.text('공동구매 참여하기'), findsNothing);
  });

  testWidgets('shows removed participation without a rejoin action', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildPage(
        loader: (_) async => buildPost(),
        currentUserId: '00000000-0000-0000-0000-000000000002',
        participationLoader: (_, _) async => const MyParticipation(
          isJoined: false,
          participationId: 55,
          quantity: 4,
          wasRemoved: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('모집자와 합의 후 참여에서 제외되었습니다.'), findsOneWidget);
    expect(find.text('공동구매 참여하기'), findsNothing);
  });

  testWidgets('joined participant can open a DM with the post host', (
    tester,
  ) async {
    final post = buildPost();
    final api = FakeDormNApi(
      testPost: post,
      profile: buildProfile(roomNumber: '717-2', dormVerified: true),
    );
    await tester.pumpWidget(
      buildPage(
        loader: (_) async => post,
        currentUserId: '00000000-0000-0000-0000-000000000002',
        api: api,
        participationLoader: (_, _) async => const MyParticipation(
          isJoined: true,
          participationId: 55,
          quantity: 4,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('모집자와 1:1 채팅'), findsOneWidget);
    await tester.tap(find.text('모집자와 1:1 채팅'));
    await tester.pumpAndSettle();

    expect(api.directChatCalls, 1);
    expect(api.directChatUserId, post.authorId);
    expect(api.directChatAccessToken, 'access-token');
    expect(find.byType(ChatRoomPage), findsOneWidget);
    expect(tester.widget<ChatRoomPage>(find.byType(ChatRoomPage)).room.id, 17);

    Navigator.of(tester.element(find.byType(ChatRoomPage))).pop();
    await tester.pumpAndSettle();
    expect(find.text('공동구매 상세'), findsOneWidget);
  });

  testWidgets('post author does not get the participant-only DM button', (
    tester,
  ) async {
    final post = buildPost();
    await tester.pumpWidget(
      buildPage(loader: (_) async => post, currentUserId: post.authorId),
    );
    await tester.pumpAndSettle();

    expect(find.text('모집자와 1:1 채팅'), findsNothing);
  });

  testWidgets('disables joining when quote lookup fails', (tester) async {
    await tester.pumpWidget(
      buildPage(
        loader: (_) async => buildPost(),
        currentUserId: '00000000-0000-0000-0000-000000000002',
        quoteLoader: (_, _, _) async {
          throw const ApiException(409, 'INSUFFICIENT_QUANTITY', 'not enough');
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('예상 금액을 조회하지 못했습니다. 수량을 다시 선택해주세요.'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
  });

  testWidgets('updates quantity and clamps to refreshed remaining quantity', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildPage(
        loader: (_) async => buildPost(remainingQuantity: 2),
        currentUserId: '00000000-0000-0000-0000-000000000002',
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.add));
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('2개'), findsOneWidget);
    expect(find.text('1908원'), findsOneWidget);
  });

  testWidgets('confirms and submits a participation', (tester) async {
    var postCalls = 0;
    var joined = false;
    var closed = false;
    var joinCalls = 0;
    await tester.pumpWidget(
      buildPage(
        loader: (_) async {
          postCalls += 1;
          return buildPost(
            status: closed ? 'CLOSED' : 'RECRUITING',
            remainingQuantity: closed ? 0 : 6,
          );
        },
        currentUserId: '00000000-0000-0000-0000-000000000002',
        participationLoader: (_, _) async => MyParticipation(
          isJoined: joined,
          participationId: joined ? 99 : null,
          quantity: joined ? 1 : null,
        ),
        joinLoader: (postId, quantity, token) async {
          joinCalls += 1;
          joined = true;
          closed = true;
          return Participation(
            id: 99,
            postId: postId,
            userId: '00000000-0000-0000-0000-000000000002',
            quantity: quantity,
            createdAt: DateTime.now(),
          );
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('공동구매 참여하기'));
    await tester.pumpAndSettle();
    expect(find.text('신청 수량'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('예상 부담 금액'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('픽업 장소'),
      ),
      findsOneWidget,
    );
    expect(find.text('모집 마감 후 최종 정산 금액이 확정됩니다.'), findsOneWidget);

    await tester.tap(find.text('참여 확정'));
    await tester.pumpAndSettle();

    expect(joinCalls, 1);
    expect(postCalls, greaterThanOrEqualTo(2));
    expect(find.text('나의 정산'), findsOneWidget);
    expect(find.text('모집 마감'), findsWidgets);
  });

  testWidgets('does not submit when participation is cancelled', (
    tester,
  ) async {
    var joinCalls = 0;
    await tester.pumpWidget(
      buildPage(
        loader: (_) async => buildPost(),
        currentUserId: '00000000-0000-0000-0000-000000000002',
        joinLoader: (_, _, _) async {
          joinCalls += 1;
          throw StateError('should not be called');
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('공동구매 참여하기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();

    expect(joinCalls, 0);
    expect(find.text('공동구매 참여하기'), findsOneWidget);
  });

  testWidgets('prevents duplicate participation requests while submitting', (
    tester,
  ) async {
    final pending = Completer<Participation>();
    var joinCalls = 0;
    await tester.pumpWidget(
      buildPage(
        loader: (_) async => buildPost(),
        currentUserId: '00000000-0000-0000-0000-000000000002',
        joinLoader: (_, _, _) {
          joinCalls += 1;
          return pending.future;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('공동구매 참여하기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('참여 확정'));
    await tester.pump();
    expect(joinCalls, 1);

    final joinButton = find.text('참여 처리 중');
    expect(joinButton, findsOneWidget);
    await tester.tap(joinButton);
    expect(joinCalls, 1);

    pending.complete(
      Participation(
        id: 99,
        postId: 1,
        userId: '00000000-0000-0000-0000-000000000002',
        quantity: 1,
        createdAt: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('refreshes after a join conflict without resubmitting', (
    tester,
  ) async {
    var postCalls = 0;
    var joinCalls = 0;
    await tester.pumpWidget(
      buildPage(
        loader: (_) async {
          postCalls += 1;
          return buildPost(remainingQuantity: postCalls == 1 ? 6 : 2);
        },
        currentUserId: '00000000-0000-0000-0000-000000000002',
        joinLoader: (_, _, _) async {
          joinCalls += 1;
          throw const ApiException(
            409,
            'INSUFFICIENT_QUANTITY',
            'not enough quantity',
          );
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('공동구매 참여하기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('참여 확정'));
    await tester.pumpAndSettle();

    expect(joinCalls, 1);
    expect(postCalls, greaterThanOrEqualTo(2));
    expect(find.text('남은 모집 수량이 부족합니다.'), findsOneWidget);
  });
}
