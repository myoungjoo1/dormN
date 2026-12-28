import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/api/api_exception.dart';
import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/chat/chat_route_observer.dart';
import 'package:frontend/features/chat/chat_room_page.dart';
import 'package:frontend/models/chat_message.dart';
import 'package:frontend/models/chat_room.dart';
import 'package:frontend/models/post.dart';

const _currentUser = 'user-current';
const _hostUser = 'user-host';
const _participantUser = 'user-participant';
const _otherParticipant = 'user-other-participant';

Post _post() => Post(
  id: 1,
  authorId: _hostUser,
  productName: 'Group purchase',
  productUrl: null,
  imageUrl: null,
  totalPrice: 12000,
  totalQuantity: 12,
  hostQuantity: 2,
  deadline: DateTime.now().add(const Duration(hours: 2)),
  pickupLocation: 'Dorm lobby',
  shortfallPolicy: 'KEEP_BY_HOST',
  status: 'RECRUITING',
  createdAt: DateTime.now(),
  authorRoomNumber: '717-1',
  joinedQuantity: 5,
  remainingQuantity: 5,
  participantCount: 3,
);

ChatRoom _groupRoom() => ChatRoom(
  id: 10,
  roomType: 'GROUP',
  postId: 1,
  productName: 'Group purchase',
  otherUserId: null,
  otherUserRoomNumber: null,
  createdAt: DateTime.now(),
);

ChatRoom _directRoom(String otherUserId) => ChatRoom(
  id: 20,
  roomType: 'DM',
  postId: null,
  productName: null,
  otherUserId: otherUserId,
  otherUserRoomNumber: '718-2',
  createdAt: DateTime.now(),
);

ChatMessage _message(String senderId, String roomNumber, {int id = 1}) =>
    ChatMessage(
      id: id,
      senderId: senderId,
      senderRoomNumber: roomNumber,
      messageType: 'USER',
      body: 'Hello from $roomNumber',
      createdAt: DateTime.now(),
      deletedAt: null,
    );

class _FakeChatApi extends DormNApi {
  _FakeChatApi({
    required this.groupMessages,
    this.directRoom,
    this.failDirectCalls = 0,
    this.failRemovalCalls = 0,
    this.pendingDirectRoom,
    this.pendingMessages,
  });

  final List<ChatMessage> groupMessages;
  ChatRoom? directRoom;
  int failDirectCalls;
  int failRemovalCalls;
  Completer<ChatRoom>? pendingDirectRoom;
  Completer<List<ChatMessage>>? pendingMessages;
  final requestedUserIds = <String>[];
  final removedUserIds = <String>[];
  int messageListCalls = 0;
  final readCursorRequests = <int>[];

  @override
  Future<Post> getPost(int postId) async => _post();

  @override
  Future<List<ChatMessage>> getRoomMessages({
    required int roomId,
    required String accessToken,
    int? beforeId,
    int limit = 50,
  }) async {
    messageListCalls += 1;
    final pending = pendingMessages;
    if (pending != null) return pending.future;
    return roomId == 10 ? groupMessages : const [];
  }

  @override
  Future<void> markChatRoomRead({
    required int roomId,
    required int lastReadMessageId,
    required String accessToken,
  }) async {
    readCursorRequests.add(lastReadMessageId);
  }

  @override
  Future<ChatRoom> createDirectChat({
    required String userId,
    required String accessToken,
  }) async {
    requestedUserIds.add(userId);
    if (failDirectCalls > 0) {
      failDirectCalls -= 1;
      throw const ApiException(503, 'TEMPORARY', 'DM service unavailable');
    }
    final pending = pendingDirectRoom;
    if (pending != null) return pending.future;
    return directRoom ?? _directRoom(userId);
  }

  @override
  Future<void> removeGroupParticipant({
    required int postId,
    required String userId,
    required String accessToken,
  }) async {
    if (failRemovalCalls > 0) {
      failRemovalCalls -= 1;
      throw const ApiException(503, 'TEMPORARY', 'Removal unavailable');
    }
    removedUserIds.add(userId);
  }
}

Widget _chatPage({required _FakeChatApi api, required String currentUserId}) {
  return MaterialApp(
    navigatorObservers: [chatRouteObserver],
    home: ChatRoomPage(
      room: _groupRoom(),
      api: api,
      currentUserId: currentUserId,
      sessionProvider: () =>
          (userId: currentUserId, accessToken: 'test-access-token'),
      connectWebSocket: false,
      key: ValueKey(currentUserId),
    ),
  );
}

Future<void> _openDirectChat(
  WidgetTester tester, {
  required String expectedUserId,
  required _FakeChatApi api,
  required Finder profileTapTarget,
  String expectedRoomNumber = '718-2',
  int expectedRoomId = 20,
}) async {
  await tester.tap(profileTapTarget);
  await tester.pumpAndSettle();

  expect(find.text('호실 정보'), findsOneWidget);
  expect(find.text(expectedRoomNumber), findsWidgets);
  expect(find.text('1:1 채팅하기'), findsOneWidget);
  await tester.tap(find.text('1:1 채팅하기'));
  await tester.pumpAndSettle();

  expect(api.requestedUserIds, [expectedUserId]);
  final rooms = tester.widgetList<ChatRoomPage>(find.byType(ChatRoomPage));
  expect(rooms.length, 1);
  expect(rooms.last.room.id, expectedRoomId);
  expect(rooms.last.room.otherUserId, expectedUserId);
}

void _popDirectRoom(WidgetTester tester) {
  final directRoom = find.byWidgetPredicate(
    (widget) => widget is ChatRoomPage && widget.room.isDirect,
  );
  Navigator.of(tester.element(directRoom)).pop();
}

void main() {
  testWidgets(
    'recruiter can start a DM with a participant from the group room',
    (tester) async {
      final api = _FakeChatApi(
        groupMessages: [_message(_participantUser, '718-2')],
      );
      await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
      await tester.pumpAndSettle();

      await _openDirectChat(
        tester,
        expectedUserId: _participantUser,
        api: api,
        profileTapTarget: find.text('718-2'),
      );
      _popDirectRoom(tester);
      await tester.pumpAndSettle();

      expect(find.text('Hello from 718-2'), findsOneWidget);
      expect(find.text('Group purchase'), findsOneWidget);
    },
  );

  testWidgets(
    'participant can start a DM with the recruiter from the group room',
    (tester) async {
      final api = _FakeChatApi(groupMessages: [_message(_hostUser, '717-1')]);
      await tester.pumpWidget(
        _chatPage(api: api, currentUserId: _participantUser),
      );
      await tester.pumpAndSettle();

      await _openDirectChat(
        tester,
        expectedUserId: _hostUser,
        api: api,
        profileTapTarget: find.text('717-1'),
        expectedRoomNumber: '717-1',
      );
    },
  );

  testWidgets('participant can start a DM with another participant by avatar', (
    tester,
  ) async {
    final api = _FakeChatApi(
      groupMessages: [_message(_otherParticipant, '719-2')],
    );
    await tester.pumpWidget(
      _chatPage(api: api, currentUserId: _participantUser),
    );
    await tester.pumpAndSettle();

    await _openDirectChat(
      tester,
      expectedUserId: _otherParticipant,
      api: api,
      profileTapTarget: find.byIcon(Icons.person_rounded),
      expectedRoomNumber: '719-2',
    );
  });

  testWidgets('own profile does not open a DM action', (tester) async {
    final api = _FakeChatApi(groupMessages: [_message(_currentUser, '717-3')]);
    await tester.pumpWidget(_chatPage(api: api, currentUserId: _currentUser));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Hello from 717-3'));
    await tester.pumpAndSettle();

    expect(find.text('1:1 채팅하기'), findsNothing);
    expect(api.requestedUserIds, isEmpty);
  });

  testWidgets('host can remove an agreed participant from a recruiting group', (
    tester,
  ) async {
    final api = _FakeChatApi(
      groupMessages: [_message(_participantUser, '718-2')],
    );
    await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
    await tester.pumpAndSettle();

    await tester.tap(find.text('718-2'));
    await tester.pumpAndSettle();
    expect(find.text('참여자 제외'), findsOneWidget);

    await tester.tap(find.text('참여자 제외'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        '모집자와 합의한 참여자를 공동구매에서 제외할까요? 참여 수량은 모집 가능 수량으로 돌아가며, 제외 후에는 이 단체방의 이후 메시지를 볼 수 없습니다.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('제외하기'));
    await tester.pumpAndSettle();

    expect(api.removedUserIds, [_participantUser]);
    expect(find.text('참여자를 공동구매에서 제외했습니다.'), findsOneWidget);
  });

  testWidgets('participant does not see host-only removal action', (
    tester,
  ) async {
    final api = _FakeChatApi(groupMessages: [_message(_hostUser, '717-1')]);
    await tester.pumpWidget(
      _chatPage(api: api, currentUserId: _participantUser),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('717-1'));
    await tester.pumpAndSettle();

    expect(find.text('1:1 채팅하기'), findsOneWidget);
    expect(find.text('참여자 제외'), findsNothing);
  });

  testWidgets('host can retry participant removal after an API failure', (
    tester,
  ) async {
    final api = _FakeChatApi(
      groupMessages: [_message(_participantUser, '718-2')],
      failRemovalCalls: 1,
    );
    await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
    await tester.pumpAndSettle();

    Future<void> confirmRemoval() async {
      await tester.tap(find.text('718-2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('참여자 제외'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('제외하기'));
      await tester.pumpAndSettle();
    }

    await confirmRemoval();
    expect(find.text('Removal unavailable'), findsOneWidget);
    expect(find.text('참여자 제외'), findsOneWidget);

    await tester.tap(find.text('참여자 제외'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('제외하기'));
    await tester.pumpAndSettle();

    expect(api.removedUserIds, [_participantUser]);
  });

  testWidgets('removed participant can read history but cannot compose', (
    tester,
  ) async {
    final api = _FakeChatApi(groupMessages: [_message(_hostUser, '717-1')]);
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [chatRouteObserver],
        home: ChatRoomPage(
          room: ChatRoom(
            id: 10,
            roomType: 'GROUP',
            postId: 1,
            productName: 'Group purchase',
            otherUserId: null,
            otherUserRoomNumber: null,
            createdAt: DateTime.now(),
            isRemoved: true,
          ),
          api: api,
          currentUserId: _participantUser,
          sessionProvider: () =>
              (userId: _participantUser, accessToken: 'test-access-token'),
          connectWebSocket: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('참여에서 제외되어 퇴출 시점까지의 메시지만 볼 수 있습니다.'), findsOneWidget);
    expect(find.text('Hello from 717-1'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
  });

  testWidgets(
    'read cursor advances only to the loaded message shown in the room',
    (tester) async {
      final api = _FakeChatApi(
        groupMessages: [
          _message(_participantUser, '718-2', id: 10),
          _message(_participantUser, '718-2', id: 11),
        ],
      );
      await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
      await tester.pumpAndSettle();

      expect(api.readCursorRequests, isNotEmpty);
      expect(api.readCursorRequests.last, 11);
    },
  );

  testWidgets(
    'messages loaded while another route covers chat are not read until return',
    (tester) async {
      final pendingMessages = Completer<List<ChatMessage>>();
      final api = _FakeChatApi(
        groupMessages: const [],
        pendingMessages: pendingMessages,
      );
      await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
      await tester.pump();
      Navigator.of(tester.element(find.byType(ChatRoomPage))).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('cover')),
        ),
      );
      await tester.pumpAndSettle();

      pendingMessages.complete([_message(_participantUser, '718-2', id: 22)]);
      await tester.pumpAndSettle();
      expect(api.readCursorRequests, isEmpty);

      Navigator.of(tester.element(find.text('cover'))).pop();
      await tester.pumpAndSettle();
      expect(api.readCursorRequests, contains(22));
    },
  );

  testWidgets('messages loaded in background are not marked read', (
    tester,
  ) async {
    final pendingMessages = Completer<List<ChatMessage>>();
    final api = _FakeChatApi(
      groupMessages: const [],
      pendingMessages: pendingMessages,
    );
    await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    pendingMessages.complete([_message(_participantUser, '718-2', id: 31)]);
    await tester.pumpAndSettle();
    expect(api.readCursorRequests, isEmpty);
  });

  testWidgets('existing DM room is reused and back returns to the group room', (
    tester,
  ) async {
    final reusedRoom = ChatRoom(
      id: 77,
      roomType: 'DM',
      postId: null,
      productName: null,
      otherUserId: _participantUser,
      otherUserRoomNumber: '718-2',
      createdAt: DateTime.now(),
    );
    final api = _FakeChatApi(
      groupMessages: [_message(_participantUser, '718-2')],
      directRoom: reusedRoom,
    );
    await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
    await tester.pumpAndSettle();

    await _openDirectChat(
      tester,
      expectedUserId: _participantUser,
      api: api,
      profileTapTarget: find.text('718-2'),
      expectedRoomId: 77,
    );
    final rooms = tester.widgetList<ChatRoomPage>(find.byType(ChatRoomPage));
    expect(rooms.last.room.id, 77);

    _popDirectRoom(tester);
    await tester.pumpAndSettle();
    expect(find.text('Hello from 718-2'), findsOneWidget);
  });

  testWidgets('DM creation error stays in the menu and can be retried', (
    tester,
  ) async {
    final api = _FakeChatApi(
      groupMessages: [_message(_participantUser, '718-2')],
      failDirectCalls: 1,
    );
    await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
    await tester.pumpAndSettle();
    await tester.tap(find.text('718-2'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('1:1 채팅하기'));
    await tester.pumpAndSettle();
    expect(find.text('DM service unavailable'), findsOneWidget);
    expect(find.byType(ChatRoomPage), findsOneWidget);

    await tester.tap(find.text('1:1 채팅하기'));
    await tester.pumpAndSettle();
    expect(api.requestedUserIds, [_participantUser, _participantUser]);
    expect(find.byType(ChatRoomPage), findsOneWidget);
  });

  testWidgets('duplicate taps while creating a DM send only one request', (
    tester,
  ) async {
    final pending = Completer<ChatRoom>();
    final api = _FakeChatApi(
      groupMessages: [_message(_participantUser, '718-2')],
      pendingDirectRoom: pending,
    );
    await tester.pumpWidget(_chatPage(api: api, currentUserId: _hostUser));
    await tester.pumpAndSettle();
    await tester.tap(find.text('718-2'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('1:1 채팅하기'));
    await tester.pump();
    expect(find.text('채팅방 여는 중...'), findsOneWidget);
    expect(api.requestedUserIds, [_participantUser]);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );

    pending.complete(_directRoom(_participantUser));
    await tester.pumpAndSettle();
    expect(find.byType(ChatRoomPage), findsOneWidget);
  });
}
