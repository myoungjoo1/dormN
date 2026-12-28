import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

import 'package:frontend/core/api/api_exception.dart';
import 'package:frontend/core/api/dormn_api.dart';
import 'package:frontend/features/verification/location_verification_page.dart';
import 'package:frontend/models/user_profile.dart';

UserProfile profile({required bool verified}) => UserProfile(
  id: '00000000-0000-0000-0000-000000000001',
  roomNumber: '717-1',
  dormVerified: verified,
  dormVerifiedAt: verified ? DateTime.utc(2026, 12, 1) : null,
  createdAt: DateTime.utc(2026, 11, 1),
);

class FakeLocationDevice implements LocationDevice {
  bool serviceEnabled = true;
  LocationPermission permission = LocationPermission.whileInUse;
  LocationPermission requestedPermission = LocationPermission.whileInUse;
  LocationAccuracyStatus accuracyStatus = LocationAccuracyStatus.precise;
  LocationMeasurement measurement = const LocationMeasurement(
    latitude: 37.5,
    longitude: 126.9,
    accuracyMeters: 5,
  );
  Completer<LocationMeasurement>? pendingMeasurement;
  int permissionRequests = 0;
  int locationRequests = 0;
  int appSettingsRequests = 0;
  int locationSettingsRequests = 0;

  @override
  Future<bool> isLocationServiceEnabled() async => serviceEnabled;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<LocationPermission> requestPermission() async {
    permissionRequests += 1;
    permission = requestedPermission;
    return permission;
  }

  @override
  Future<LocationAccuracyStatus> getAccuracyStatus() async => accuracyStatus;

  @override
  Future<LocationMeasurement> getCurrentLocation() async {
    locationRequests += 1;
    final completer = pendingMeasurement;
    if (completer != null) return completer.future;
    return measurement;
  }

  @override
  Future<bool> openAppSettings() async {
    appSettingsRequests += 1;
    return true;
  }

  @override
  Future<bool> openLocationSettings() async {
    locationSettingsRequests += 1;
    return true;
  }
}

class FakeDormNApi extends DormNApi {
  FakeDormNApi({required this.currentProfile, List<Object>? locationResults})
    : locationResults = List<Object>.from(locationResults ?? []);

  UserProfile currentProfile;
  final List<Object> locationResults;
  int profileCalls = 0;
  int locationCheckCalls = 0;

  @override
  Future<UserProfile> getMyProfile(
    String accessToken, {
    Duration? timeout,
    bool debugLog = false,
  }) async {
    profileCalls += 1;
    return currentProfile;
  }

  @override
  Future<UserProfile> submitLocationCheck({
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required String accessToken,
  }) async {
    locationCheckCalls += 1;
    if (locationResults.isNotEmpty) {
      final result = locationResults.removeAt(0);
      if (result is ApiException) throw result;
      currentProfile = result as UserProfile;
    }
    return currentProfile;
  }
}

Widget buildHarness({
  required FakeDormNApi api,
  required FakeLocationDevice device,
  required ValueChanged<bool?> onReturn,
}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: FilledButton(
          onPressed: () async {
            final result = await Navigator.of(context).push<bool>(
              MaterialPageRoute(
                builder: (_) => LocationVerificationPage(
                  api: api,
                  locationDevice: device,
                  identityProvider: () => (
                    userId: '00000000-0000-0000-0000-000000000001',
                    accessToken: 'test-access-token',
                  ),
                ),
              ),
            );
            onReturn(result);
          },
          child: const Text('인증 화면 열기'),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'one valid location request updates profile and returns success',
    (tester) async {
      var returnedValue = false;
      final api = FakeDormNApi(
        currentProfile: profile(verified: false),
        locationResults: [profile(verified: true)],
      );
      final device = FakeLocationDevice();
      await tester.pumpWidget(
        buildHarness(
          api: api,
          device: device,
          onReturn: (value) => returnedValue = value == true,
        ),
      );
      await tester.tap(find.text('인증 화면 열기'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('현재 위치 확인'));
      await tester.pumpAndSettle();

      expect(api.locationCheckCalls, 1);
      expect(api.profileCalls, 1);
      expect(device.locationRequests, 1);
      expect(returnedValue, isTrue);
    },
  );

  testWidgets('later returns without changing the unverified profile', (
    tester,
  ) async {
    bool? returnedValue = true;
    final api = FakeDormNApi(currentProfile: profile(verified: false));
    await tester.pumpWidget(
      buildHarness(
        api: api,
        device: FakeLocationDevice(),
        onReturn: (value) => returnedValue = value,
      ),
    );
    await tester.tap(find.text('인증 화면 열기'));
    await tester.pumpAndSettle();

    expect(find.text('나중에 하기'), findsOneWidget);
    await tester.tap(find.text('나중에 하기'));
    await tester.pumpAndSettle();

    expect(returnedValue, isFalse);
    expect(api.locationCheckCalls, 0);
    expect(api.currentProfile.dormVerified, isFalse);
  });

  testWidgets('location service disabled opens settings with guidance', (
    tester,
  ) async {
    final api = FakeDormNApi(currentProfile: profile(verified: false));
    final device = FakeLocationDevice()..serviceEnabled = false;
    await tester.pumpWidget(
      buildHarness(api: api, device: device, onReturn: (_) {}),
    );
    await tester.tap(find.text('인증 화면 열기'));
    await tester.pumpAndSettle();

    expect(find.text('위치 서비스 설정 열기'), findsOneWidget);
    await tester.tap(find.text('위치 서비스 설정 열기'));
    await tester.pumpAndSettle();

    expect(device.locationSettingsRequests, 1);
    expect(api.locationCheckCalls, 0);
  });

  testWidgets('denied location permission explains how to retry', (
    tester,
  ) async {
    final api = FakeDormNApi(currentProfile: profile(verified: false));
    final device = FakeLocationDevice()
      ..permission = LocationPermission.denied
      ..requestedPermission = LocationPermission.denied;
    await tester.pumpWidget(
      buildHarness(api: api, device: device, onReturn: (_) {}),
    );
    await tester.tap(find.text('인증 화면 열기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('현재 위치 확인'));
    await tester.pumpAndSettle();

    expect(device.permissionRequests, 1);
    expect(find.text('현재 위치를 확인하려면 위치 권한이 필요합니다.'), findsOneWidget);
    expect(api.locationCheckCalls, 0);
  });

  testWidgets('server accuracy failure is shown and location can be retried', (
    tester,
  ) async {
    final api = FakeDormNApi(
      currentProfile: profile(verified: false),
      locationResults: [
        const ApiException(
          422,
          'GPS_ACCURACY_TOO_LOW',
          'GPS accuracy does not meet the verification policy',
        ),
        profile(verified: true),
      ],
    );
    final device = FakeLocationDevice();
    var returnedValue = false;
    await tester.pumpWidget(
      buildHarness(
        api: api,
        device: device,
        onReturn: (value) => returnedValue = value == true,
      ),
    );
    await tester.tap(find.text('인증 화면 열기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('현재 위치 확인'));
    await tester.pumpAndSettle();

    expect(
      find.text('현재 GPS 정확도가 기준을 충족하지 않습니다. 정확한 위치에서 다시 시도해 주세요.'),
      findsOneWidget,
    );
    await tester.tap(find.text('다시 시도'));
    await tester.pumpAndSettle();

    expect(api.locationCheckCalls, 2);
    expect(returnedValue, isTrue);
  });

  testWidgets('duplicate taps do not send multiple location checks', (
    tester,
  ) async {
    final api = FakeDormNApi(
      currentProfile: profile(verified: false),
      locationResults: [profile(verified: true)],
    );
    final device = FakeLocationDevice()
      ..pendingMeasurement = Completer<LocationMeasurement>();
    var returnedValue = false;
    await tester.pumpWidget(
      buildHarness(
        api: api,
        device: device,
        onReturn: (value) => returnedValue = value == true,
      ),
    );
    await tester.tap(find.text('인증 화면 열기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('현재 위치 확인'));
    await tester.pump();
    await tester.tap(find.text('현재 위치 확인 중...'));
    await tester.pump();

    expect(device.locationRequests, 1);
    expect(api.locationCheckCalls, 0);
    device.pendingMeasurement!.complete(device.measurement);
    await tester.pumpAndSettle();

    expect(api.locationCheckCalls, 1);
    expect(returnedValue, isTrue);
  });
}
