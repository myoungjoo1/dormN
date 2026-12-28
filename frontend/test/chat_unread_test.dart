import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/chat/chat_unread_controller.dart';
import 'package:frontend/models/chat_room.dart';

ChatRoom _room(int id, int unreadCount) => ChatRoom(
  id: id,
  roomType: 'DM',
  postId: null,
  productName: null,
  otherUserId: 'other-$id',
  otherUserRoomNumber: '717-$id',
  createdAt: DateTime.utc(2026, 12, 29),
  unreadCount: unreadCount,
);

class _FakeUnreadApi extends DormNApi {
  _FakeUnreadApi(this.rooms);

  final List<ChatRoom> rooms;

  @override
  Future<List<ChatRoom>> getChatRooms({required String accessToken}) async =>
      rooms;
}

void main() {
  test('ChatRoom parses unread count and supports older responses', () {
    final room = ChatRoom.fromJson({
      'id': 7,
      'room_type': 'DM',
      'post_id': null,
      'product_name': null,
      'other_user_id': 'other-user',
      'other_user_room_number': '717-2',
      'created_at': '2026-12-29T00:00:00Z',
      'unread_count': 4,
    });
    final oldRoom = ChatRoom.fromJson({
      'id': 8,
      'room_type': 'GROUP',
      'post_id': 12,
      'product_name': '간식',
      'other_user_id': null,
      'other_user_room_number': null,
      'created_at': '2026-12-29T00:00:00Z',
    });

    expect(room.unreadCount, 4);
    expect(oldRoom.unreadCount, 0);
  });

  test(
    'controller sums room counts and clears a room when it is read',
    () async {
      final controller = ChatUnreadController(
        api: _FakeUnreadApi([_room(1, 2), _room(2, 3)]),
        sessionProvider: () => (userId: 'user-1', accessToken: 'test-token'),
      );

      await controller.refresh();
      expect(controller.totalUnreadCount, 5);

      controller.markRoomReadLocally(1);
      expect(controller.totalUnreadCount, 3);
      expect(controller.roomCounts.value[1], 0);
      controller.dispose();
    },
  );

  testWidgets('badge displays 99+ for 100 or more unread messages', (
    tester,
  ) async {
    final controller = ChatUnreadController(
      api: _FakeUnreadApi([_room(1, 100)]),
      sessionProvider: () => (userId: 'user-1', accessToken: 'test-token'),
      pollInterval: const Duration(hours: 1),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatUnreadBadge(
            controller: controller,
            child: const Icon(Icons.chat_bubble_outline),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('99+'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
