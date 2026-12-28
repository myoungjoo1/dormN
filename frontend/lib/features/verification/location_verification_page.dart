import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/api/api_exception.dart';
import '../../core/api/dormn_api.dart';
import '../../models/user_profile.dart';
import '../onboarding/room_registration_page.dart';

const _blue = Color(0xFF3156D9);
const _pageBackground = Color(0xFFF7F8FC);

typedef VerificationIdentity = ({String userId, String accessToken});
typedef VerificationIdentityProvider = VerificationIdentity? Function();

class LocationMeasurement {
  const LocationMeasurement({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
  });

  final double latitude;
  final double longitude;
  final double accuracyMeters;
}

abstract interface class LocationDevice {
  Future<bool> isLocationServiceEnabled();
  Future<LocationPermission> checkPermission();
  Future<LocationPermission> requestPermission();
  Future<LocationAccuracyStatus> getAccuracyStatus();
  Future<LocationMeasurement> getCurrentLocation();
  Future<bool> openAppSettings();
  Future<bool> openLocationSettings();
}

class GeolocatorLocationDevice implements LocationDevice {
  const GeolocatorLocationDevice();

  @override
  Future<bool> isLocationServiceEnabled() =>
      Geolocator.isLocationServiceEnabled();

  @override
  Future<LocationPermission> checkPermission() => Geolocator.checkPermission();

  @override
  Future<LocationPermission> requestPermission() =>
      Geolocator.requestPermission();

  @override
  Future<LocationAccuracyStatus> getAccuracyStatus() =>
      Geolocator.getLocationAccuracy();

  @override
  Future<LocationMeasurement> getCurrentLocation() async {
    final position = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 15),
      ),
    );
    return LocationMeasurement(
      latitude: position.latitude,
      longitude: position.longitude,
      accuracyMeters: position.accuracy,
    );
  }

  @override
  Future<bool> openAppSettings() => Geolocator.openAppSettings();

  @override
  Future<bool> openLocationSettings() => Geolocator.openLocationSettings();
}

class LocationVerificationPage extends StatefulWidget {
  const LocationVerificationPage({
    super.key,
    this.api,
    this.locationDevice,
    this.identityProvider,
  });

  final DormNApi? api;
  final LocationDevice? locationDevice;
  final VerificationIdentityProvider? identityProvider;

  @override
  State<LocationVerificationPage> createState() =>
      _LocationVerificationPageState();
}

class _LocationVerificationPageState extends State<LocationVerificationPage>
    with WidgetsBindingObserver {
  DormNApi get _api => widget.api ?? const DormNApi();
  LocationDevice get _locationDevice =>
      widget.locationDevice ?? const GeolocatorLocationDevice();

  bool _isStatusLoading = true;
  bool _isProfileLoading = true;
  bool _isMeasuring = false;
  bool? _serviceEnabled;
  LocationPermission _permission = LocationPermission.denied;
  LocationAccuracyStatus? _accuracyStatus;
  LocationMeasurement? _measurement;
  UserProfile? _profile;
  String? _error;
  String? _profileError;
  String? _activeUserId;
  int _profileRequestVersion = 0;
  StreamSubscription<AuthState>? _authSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenToAuthState();
    unawaited(_refreshLocationStatus());
    unawaited(_loadProfile());
  }

  VerificationIdentity? _currentIdentity() {
    final provider = widget.identityProvider;
    if (provider != null) return provider();
    try {
      final session = Supabase.instance.client.auth.currentSession;
      if (session == null || session.accessToken.isEmpty) return null;
      return (userId: session.user.id, accessToken: session.accessToken);
    } catch (_) {
      return null;
    }
  }

  void _listenToAuthState() {
    if (widget.identityProvider != null) return;
    try {
      _authSubscription = Supabase.instance.client.auth.onAuthStateChange
          .listen((state) {
            if (!mounted) return;
            final session = state.session;
            if (session == null) {
              _profileRequestVersion += 1;
              _activeUserId = null;
              setState(() {
                _profile = null;
                _profileError = '로그인이 필요합니다. 다시 로그인해 주세요.';
                _isProfileLoading = false;
                _measurement = null;
              });
              return;
            }
            if (_activeUserId != session.user.id) {
              _profileRequestVersion += 1;
              _activeUserId = session.user.id;
              unawaited(_loadProfile());
            }
          });
    } catch (_) {
      // The app's AuthGate remains the source of truth if auth is unavailable.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_isMeasuring) {
      unawaited(_refreshLocationStatus());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _authSubscription?.cancel();
    super.dispose();
  }

  bool _hasPermission(LocationPermission permission) =>
      permission == LocationPermission.whileInUse ||
      permission == LocationPermission.always;

  Future<void> _refreshLocationStatus() async {
    if (!mounted) return;
    setState(() => _isStatusLoading = true);
    try {
      final serviceEnabled = await _locationDevice.isLocationServiceEnabled();
      final permission = await _locationDevice.checkPermission();
      final accuracyStatus = _hasPermission(permission)
          ? await _locationDevice.getAccuracyStatus()
          : null;
      if (!mounted) return;
      setState(() {
        _serviceEnabled = serviceEnabled;
        _permission = permission;
        _accuracyStatus = accuracyStatus;
        _isStatusLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isStatusLoading = false;
        _error = '위치 상태를 확인하지 못했습니다. 다시 시도해 주세요.';
      });
    }
  }

  Future<void> _loadProfile() async {
    final requestVersion = ++_profileRequestVersion;
    final identity = _currentIdentity();
    _activeUserId = identity?.userId;
    if (!mounted) return;
    setState(() {
      _isProfileLoading = true;
      _profileError = null;
      _profile = null;
    });

    if (identity == null) {
      setState(() {
        _isProfileLoading = false;
        _profileError = '로그인이 필요합니다. 다시 로그인해 주세요.';
      });
      return;
    }

    try {
      final profile = await _api.getMyProfile(identity.accessToken);
      if (!mounted ||
          requestVersion != _profileRequestVersion ||
          _currentIdentity()?.userId != identity.userId) {
        return;
      }
      setState(() {
        _profile = profile;
        _isProfileLoading = false;
      });
    } on ApiException catch (error) {
      if (!mounted || requestVersion != _profileRequestVersion) return;
      setState(() {
        _isProfileLoading = false;
        _profileError = _serverErrorMessage(error);
      });
    } catch (_) {
      if (!mounted || requestVersion != _profileRequestVersion) return;
      setState(() {
        _isProfileLoading = false;
        _profileError = '사용자 인증 상태를 확인하지 못했습니다. 다시 시도해 주세요.';
      });
    }
  }

  Future<void> _measureLocation() async {
    if (_isMeasuring) return;
    if (_profile?.roomNumber?.trim().isNotEmpty != true) {
      _showError('GPS 인증 전에 호실을 먼저 등록해 주세요.');
      return;
    }
    if (_profile?.dormVerified == true) return;
    setState(() {
      _isMeasuring = true;
      _error = null;
      _measurement = null;
    });

    try {
      final serviceEnabled = await _locationDevice.isLocationServiceEnabled();
      if (!serviceEnabled) {
        _updateLocationState(serviceEnabled: false);
        _showError('기기의 위치 서비스를 켜고 다시 시도해 주세요.');
        return;
      }

      var permission = await _locationDevice.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await _locationDevice.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        _updateLocationState(serviceEnabled: true, permission: permission);
        _showError('위치 권한이 영구적으로 거부되었습니다. 앱 설정에서 허용해 주세요.');
        return;
      }
      if (!_hasPermission(permission)) {
        _updateLocationState(serviceEnabled: true, permission: permission);
        _showError('현재 위치를 확인하려면 위치 권한이 필요합니다.');
        return;
      }

      final accuracyStatus = await _locationDevice.getAccuracyStatus();
      _updateLocationState(
        serviceEnabled: true,
        permission: permission,
        accuracyStatus: accuracyStatus,
      );
      final measurement = await _locationDevice.getCurrentLocation();
      if (!mounted) return;
      setState(() => _measurement = measurement);

      final identity = _currentIdentity();
      if (identity == null) {
        _showError('로그인이 필요합니다. 다시 로그인해 주세요.');
        return;
      }
      final profile = await _api.submitLocationCheck(
        latitude: measurement.latitude,
        longitude: measurement.longitude,
        accuracyMeters: measurement.accuracyMeters,
        accessToken: identity.accessToken,
      );
      if (!mounted || _currentIdentity()?.userId != identity.userId) return;
      setState(() {
        _profile = profile;
        _profileError = profile.dormVerified
            ? null
            : '서버에서 기숙사 인증 완료 상태를 확인하지 못했습니다. 다시 시도해 주세요.';
      });
      if (profile.dormVerified) {
        Navigator.of(context).pop(true);
      }
    } on ApiException catch (error) {
      _showError(_serverErrorMessage(error));
    } on TimeoutException {
      _showError('현재 위치 확인 시간이 초과되었습니다. 다시 시도해 주세요.');
    } on LocationServiceDisabledException {
      _updateLocationState(serviceEnabled: false);
      _showError('기기의 위치 서비스를 켜고 다시 시도해 주세요.');
    } catch (_) {
      _showError('현재 위치를 확인하지 못했습니다. 위치 상태를 확인한 뒤 다시 시도해 주세요.');
    } finally {
      if (mounted) setState(() => _isMeasuring = false);
    }
  }

  void _updateLocationState({
    required bool serviceEnabled,
    LocationPermission? permission,
    LocationAccuracyStatus? accuracyStatus,
  }) {
    if (!mounted) return;
    setState(() {
      _serviceEnabled = serviceEnabled;
      if (permission != null) _permission = permission;
      if (accuracyStatus != null) _accuracyStatus = accuracyStatus;
    });
  }

  void _showError(String message) {
    if (!mounted) return;
    setState(() => _error = message);
  }

  Future<void> _openAppSettings() async {
    final opened = await _locationDevice.openAppSettings();
    if (!opened && mounted) {
      _showError('앱 설정을 열지 못했습니다. 기기 설정에서 위치 권한을 확인해 주세요.');
    }
  }

  Future<void> _openLocationSettings() async {
    final opened = await _locationDevice.openLocationSettings();
    if (!opened && mounted) {
      _showError('위치 설정을 열지 못했습니다. 기기 설정에서 위치 서비스를 켜 주세요.');
    }
  }

  Future<void> _openRoomRegistration() async {
    final profile = await Navigator.of(context).push<UserProfile>(
      MaterialPageRoute(
        builder: (_) => RoomRegistrationPage(
          api: _api,
          accessTokenProvider: () => _currentIdentity()?.accessToken,
        ),
      ),
    );
    if (!mounted || profile == null) return;
    setState(() {
      _profile = profile;
      _profileError = null;
      _error = null;
    });
  }

  String _permissionLabel() {
    switch (_permission) {
      case LocationPermission.denied:
        return '아직 허용되지 않음';
      case LocationPermission.deniedForever:
        return '영구 거부됨';
      case LocationPermission.whileInUse:
      case LocationPermission.always:
        return _accuracyStatus == LocationAccuracyStatus.reduced
            ? '대략적인 위치 허용'
            : '정확한 위치 허용';
      case LocationPermission.unableToDetermine:
        return '확인할 수 없음';
    }
  }

  String _serverErrorMessage(ApiException error) {
    switch (error.code) {
      case 'AUTH_REQUIRED':
      case 'INVALID_ACCESS_TOKEN':
        return '로그인이 필요합니다. 다시 로그인해 주세요.';
      case 'LOCATION_VERIFICATION_CONFIGURATION_ERROR':
        return 'GPS 인증 설정이 아직 준비되지 않았습니다.';
      case 'LOCATION_VERIFICATION_TIME_WINDOW_CLOSED':
        return '인증 가능 시간이 아닙니다. 한국 시간 00:00~03:00에 다시 시도해 주세요.';
      case 'GPS_ACCURACY_TOO_LOW':
        return '현재 GPS 정확도가 기준을 충족하지 않습니다. 정확한 위치에서 다시 시도해 주세요.';
      case 'LOCATION_OUTSIDE_DORM_RADIUS':
        return '현재 위치가 기숙사 인증 범위 밖입니다. 기숙사 안에서 다시 시도해 주세요.';
      case 'ROOM_NUMBER_REQUIRED':
        return '먼저 호실을 등록해 주세요.';
      case 'USER_PROFILE_NOT_FOUND':
        return '사용자 프로필을 찾을 수 없습니다. 다시 로그인해 주세요.';
      case 'LOCATION_VERIFICATION_UNAVAILABLE':
      case 'DORM_VERIFICATION_UNAVAILABLE':
        return '인증 서버를 일시적으로 사용할 수 없습니다. 잠시 후 다시 시도해 주세요.';
      default:
        return error.message;
    }
  }

  Widget _statusRow({
    required IconData icon,
    required String label,
    required String value,
    Color valueColor = const Color(0xFF25324A),
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Icon(icon, color: _blue, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(label)),
          Text(
            value,
            style: TextStyle(color: valueColor, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _buildAction() {
    if (_isStatusLoading || _isProfileLoading) {
      return const SizedBox(
        width: double.infinity,
        child: OutlinedButton(onPressed: null, child: Text('인증 상태 확인 중...')),
      );
    }
    if (_profile == null) {
      return SizedBox(
        width: double.infinity,
        child: OutlinedButton(
          onPressed: _loadProfile,
          child: const Text('인증 상태 다시 확인'),
        ),
      );
    }
    if (_profile?.roomNumber?.trim().isNotEmpty == true &&
        _profile?.dormVerified == true) {
      return SizedBox(
        width: double.infinity,
        child: FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(backgroundColor: _blue),
          child: const Text('돌아가기'),
        ),
      );
    }
    if (_profile?.roomNumber?.trim().isNotEmpty != true) {
      return SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: _openRoomRegistration,
          icon: const Icon(Icons.apartment_rounded),
          label: const Text('호실 등록하기'),
          style: FilledButton.styleFrom(backgroundColor: _blue),
        ),
      );
    }
    if (_serviceEnabled == false) {
      return SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: _openLocationSettings,
          icon: const Icon(Icons.location_on_outlined),
          label: const Text('위치 서비스 설정 열기'),
          style: FilledButton.styleFrom(backgroundColor: _blue),
        ),
      );
    }
    if (_permission == LocationPermission.deniedForever) {
      return SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: _openAppSettings,
          icon: const Icon(Icons.settings_outlined),
          label: const Text('앱 설정에서 위치 권한 허용'),
          style: FilledButton.styleFrom(backgroundColor: _blue),
        ),
      );
    }
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: _isMeasuring ? null : _measureLocation,
        icon: _isMeasuring
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.gps_fixed_rounded),
        label: Text(_isMeasuring ? '현재 위치 확인 중...' : '현재 위치 확인'),
        style: FilledButton.styleFrom(backgroundColor: _blue),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageBackground,
      appBar: AppBar(
        backgroundColor: _pageBackground,
        elevation: 0,
        title: const Text(
          '기숙사 위치 인증',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
        ),
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            await Future.wait([_refreshLocationStatus(), _loadProfile()]);
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              const _InfoCard(
                icon: Icons.location_searching_rounded,
                title: '기숙사 위치 확인',
                message:
                    '한국 시간 00:00~03:00에 현재 위치를 한 번 확인합니다. '
                    '허용 반경과 GPS 정확도를 서버가 확인한 뒤 인증을 완료합니다.',
              ),
              const SizedBox(height: 14),
              _Card(
                child: Column(
                  children: [
                    _statusRow(
                      icon: Icons.location_on_outlined,
                      label: '위치 서비스',
                      value: _isStatusLoading
                          ? '확인 중'
                          : _serviceEnabled == true
                          ? '켜짐'
                          : '꺼짐',
                      valueColor: _serviceEnabled == true
                          ? const Color(0xFF1D9B55)
                          : const Color(0xFFB57900),
                    ),
                    _statusRow(
                      icon: Icons.security_outlined,
                      label: '위치 권한',
                      value: _isStatusLoading ? '확인 중' : _permissionLabel(),
                      valueColor:
                          _permission == LocationPermission.deniedForever
                          ? const Color(0xFFD14343)
                          : const Color(0xFF25324A),
                    ),
                    _statusRow(
                      icon: Icons.gps_fixed_rounded,
                      label: '최근 GPS 정확도',
                      value: _measurement == null
                          ? '아직 측정하지 않음'
                          : '${_measurement!.accuracyMeters.toStringAsFixed(1)} m',
                    ),
                  ],
                ),
              ),
              if (_profileError != null) ...[
                const SizedBox(height: 12),
                _ErrorCard(message: _profileError!, onRetry: _loadProfile),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                _ErrorCard(message: _error!, onRetry: _measureLocation),
              ],
              if (_profile?.roomNumber?.trim().isNotEmpty == true &&
                  _profile?.dormVerified == true) ...[
                const SizedBox(height: 12),
                const _Card(
                  child: Text(
                    '기숙사 인증이 완료되었습니다.',
                    style: TextStyle(
                      color: Color(0xFF1D9B55),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              _Card(child: _buildAction()),
              const SizedBox(height: 14),
              const _InfoCard(
                icon: Icons.privacy_tip_outlined,
                title: '개인정보 안내',
                message:
                    '위치 정보는 버튼을 누를 때 한 번만 서버에 전달해 인증에 사용합니다. '
                    'GPS 좌표는 화면에 표시하거나 장기간 저장하지 않습니다.',
              ),
              if (_profile?.dormVerified != true) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: TextButton.icon(
                    onPressed: _isMeasuring
                        ? null
                        : () => Navigator.of(context).pop(false),
                    icon: const Icon(Icons.schedule_rounded),
                    label: const Text('나중에 하기'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: child,
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF2FF),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: _blue, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 5),
                Text(
                  message,
                  style: const TextStyle(
                    color: Color(0xFF526079),
                    fontSize: 12,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF3F1),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: Color(0xFFD14343), size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: const TextStyle(color: Color(0xFF7D2D2D), height: 1.4),
                ),
                const SizedBox(height: 7),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: onRetry,
                    child: const Text('다시 시도'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
