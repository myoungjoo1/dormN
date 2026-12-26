import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/api/api_exception.dart';
import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/mypage/mypage_page.dart';
import 'package:frontend/features/onboarding/room_registration_page.dart';
import 'package:frontend/main.dart';
import 'package:frontend/models/user_profile.dart';

const _userId = '00000000-0000-0000-0000-000000000001';
const _token = 'test-access-token';

UserProfile makeProfile({String? roomNumber, bool dormVerified = false}) =>
    UserProfile(
      id: _userId,
      roomNumber: roomNumber,
      dormVerified: dormVerified,
      dormVerifiedAt: dormVerified ? DateTime.utc(2026, 12, 1) : null,
      createdAt: DateTime.utc(2026, 11, 1),
    );

class FakeRoomApi extends DormNApi {
  FakeRoomApi(this.profile);

  UserProfile profile;
  Object? updateError;
  Completer<UserProfile>? pendingUpdate;
  int profileCalls = 0;
  int updateCalls = 0;
  String? updatedRoomNumber;

  @override
  Future<UserProfile> getMyProfile(
    String accessToken, {
    Duration? timeout,
    bool debugLog = false,
  }) async {
    profileCalls += 1;
    return profile;
  }

  @override
  Future<UserProfile> updateMyProfile({
    required String roomNumber,
    required String accessToken,
  }) async {
    updateCalls += 1;
    updatedRoomNumber = roomNumber;
    final error = updateError;
    if (error is Object) throw error;
    final pending = pendingUpdate;
    if (pending != null) return pending.future;
    profile = makeProfile(roomNumber: roomNumber, dormVerified: false);
    return profile;
  }
}

Widget roomRegistrationHarness({
  required FakeRoomApi api,
  ValueChanged<UserProfile>? onRegistered,
}) => MaterialApp(
  home: RoomRegistrationPage(
    api: api,
    accessTokenProvider: () => _token,
    onRegistered: onRegistered,
  ),
);

void main() {
  testWidgets('rejects an invalid room number before sending a request', (
    tester,
  ) async {
    final api = FakeRoomApi(makeProfile());
    await tester.pumpWidget(roomRegistrationHarness(api: api));

    await tester.enterText(find.byType(TextFormField), 'room-1');
    await tester.tap(find.text('호실 등록하고 계속하기'));
    await tester.pumpAndSettle();

    expect(find.text('호실 번호를 확인해주세요. 예: 717-2'), findsOneWidget);
    expect(api.updateCalls, 0);
  });

  testWidgets('registers a valid room and returns the refreshed profile', (
    tester,
  ) async {
    final api = FakeRoomApi(makeProfile());
    UserProfile? registered;
    await tester.pumpWidget(
      roomRegistrationHarness(
        api: api,
        onRegistered: (profile) => registered = profile,
      ),
    );

    await tester.enterText(find.byType(TextFormField), ' 717-2 ');
    await tester.tap(find.text('호실 등록하고 계속하기'));
    await tester.pumpAndSettle();

    expect(api.updateCalls, 1);
    expect(api.updatedRoomNumber, '717-2');
    expect(registered?.roomNumber, '717-2');
    expect(registered?.dormVerified, isFalse);
  });

  testWidgets('shows a duplicate room error and permits retry', (tester) async {
    final api = FakeRoomApi(makeProfile())
      ..updateError = const ApiException(
        409,
        'ROOM_NUMBER_ALREADY_REGISTERED',
        'Room number is already registered',
      );
    await tester.pumpWidget(roomRegistrationHarness(api: api));

    await tester.enterText(find.byType(TextFormField), '717-2');
    await tester.tap(find.text('호실 등록하고 계속하기'));
    await tester.pumpAndSettle();

    expect(find.text('이미 다른 사용자가 등록한 호실입니다. 호실 번호를 확인해주세요.'), findsOneWidget);
    expect(find.text('호실 등록하고 계속하기'), findsOneWidget);
    expect(api.updateCalls, 1);
  });

  testWidgets('prevents duplicate submits while the request is pending', (
    tester,
  ) async {
    final api = FakeRoomApi(makeProfile())
      ..pendingUpdate = Completer<UserProfile>();
    await tester.pumpWidget(roomRegistrationHarness(api: api));

    await tester.enterText(find.byType(TextFormField), '717-2');
    await tester.tap(find.text('호실 등록하고 계속하기'));
    await tester.pump();
    await tester.tap(find.byType(FilledButton));
    await tester.pump();

    expect(api.updateCalls, 1);
    api.pendingUpdate!.complete(makeProfile(roomNumber: '717-2'));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'AuthGate routes a legacy verified profile without a room to registration then GPS',
    (tester) async {
      final api = FakeRoomApi(makeProfile(dormVerified: true));
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [authGateRouteObserver],
          home: AuthGate(
            api: api,
            identityProvider: () => (userId: _userId, accessToken: _token),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('호실 등록하고 계속하기'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '717-2');
      await tester.tap(find.text('호실 등록하고 계속하기'));
      await tester.pumpAndSettle();

      expect(find.text('기숙사 인증 관리'), findsOneWidget);
      expect(find.text('위치 인증 화면 열기'), findsOneWidget);
      expect(api.profile.dormVerified, isFalse);
    },
  );

  testWidgets('MyPage offers room registration and opens GPS setup afterward', (
    tester,
  ) async {
    final api = FakeRoomApi(makeProfile());
    await tester.pumpWidget(
      MaterialApp(
        home: MypagePage(
          api: api,
          identityProvider: () => (userId: _userId, accessToken: _token),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('호실 등록'), findsOneWidget);
    await tester.tap(find.text('호실 등록'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '717-2');
    await tester.tap(find.text('호실 등록하고 계속하기'));
    await tester.pumpAndSettle();

    expect(find.text('기숙사 인증 관리'), findsOneWidget);
    expect(find.text('위치 인증 화면 열기'), findsOneWidget);
  });
}
