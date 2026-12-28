import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

import 'package:frontend/features/chat/chat_unread_controller.dart';
import 'package:frontend/core/api/api_exception.dart';
import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/posts/post_list_page.dart';
import 'package:frontend/features/verification/location_verification_page.dart';
import 'package:frontend/features/mypage/mypage_page.dart';
import 'package:frontend/features/onboarding/room_registration_page.dart';
import 'package:frontend/main.dart';
import 'package:frontend/models/participation_history.dart';
import 'package:frontend/models/post.dart';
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
  Future<List<Post>> getPosts() async => [];

  @override
  Future<List<ParticipationHistory>> getMyParticipations({
    required String accessToken,
  }) async => [];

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

  @override
  Future<UserProfile> submitLocationCheck({
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required String accessToken,
  }) async {
    profile = makeProfile(roomNumber: profile.roomNumber, dormVerified: true);
    return profile;
  }
}

class FakeOnboardingLocationDevice implements LocationDevice {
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

  testWidgets('room registration opens GPS and skipping returns to the feed', (
    tester,
  ) async {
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
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(api.updateCalls, 1);
    expect(find.byType(LocationVerificationPage), findsOneWidget);
    final laterButton = tester.widget<TextButton>(
      find.ancestor(of: find.text('나중에 하기'), matching: find.byType(TextButton)),
    );
    final locationRoute = ModalRoute.of(
      tester.element(find.byType(LocationVerificationPage)),
    );
    laterButton.onPressed!();
    expect(locationRoute?.isCurrent, isFalse);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(PostListPage), findsOneWidget);
    expect(find.byType(LocationVerificationPage), findsNothing);
    expect(api.profile.dormVerified, isFalse);
    ChatUnreadController.instance.dispose();
  });

  testWidgets(
    'GPS success returns directly to the feed after room registration',
    (tester) async {
      final api = FakeRoomApi(makeProfile());
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [authGateRouteObserver],
          home: AuthGate(
            api: api,
            locationDevice: FakeOnboardingLocationDevice(),
            identityProvider: () => (userId: _userId, accessToken: _token),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField), '717-2');
      await tester.tap(find.text('호실 등록하고 계속하기'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(LocationVerificationPage), findsOneWidget);
      final verifyButton = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('현재 위치 확인'),
          matching: find.byType(FilledButton),
        ),
      );
      final locationRoute = ModalRoute.of(
        tester.element(find.byType(LocationVerificationPage)),
      );
      verifyButton.onPressed!();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(locationRoute?.isCurrent, isFalse);

      expect(api.profile.dormVerified, isTrue);
      expect(find.byType(PostListPage), findsOneWidget);
      expect(find.byType(LocationVerificationPage), findsNothing);
      ChatUnreadController.instance.dispose();
    },
  );

  testWidgets(
    'an unverified user with a room can restart directly into the feed',
    (tester) async {
      final api = FakeRoomApi(makeProfile(roomNumber: '717-2'));
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [authGateRouteObserver],
          home: AuthGate(
            api: api,
            identityProvider: () => (userId: _userId, accessToken: _token),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(PostListPage), findsOneWidget);
      expect(find.byType(LocationVerificationPage), findsNothing);
      ChatUnreadController.instance.dispose();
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('호실 등록'), findsOneWidget);
    await tester.tap(find.text('호실 등록'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextFormField), '717-2');
    await tester.tap(find.text('호실 등록하고 계속하기'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('기숙사 인증 관리'), findsWidgets);
    expect(find.text('위치 인증 화면 열기'), findsOneWidget);
    ChatUnreadController.instance.dispose();
  });
}
