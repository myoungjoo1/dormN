import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/api/api_exception.dart';
import 'core/api/dormn_api.dart';
import 'models/user_profile.dart';
import 'features/auth/login_page.dart';
import 'features/chat/chat_route_observer.dart';
import 'features/onboarding/room_registration_page.dart';
import 'features/posts/post_list_page.dart';
import 'features/verification/location_verification_page.dart';

const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const supabasePublishableKey = String.fromEnvironment(
  'SUPABASE_PUBLISHABLE_KEY',
);

final RouteObserver<ModalRoute<dynamic>> authGateRouteObserver =
    RouteObserver<ModalRoute<dynamic>>();

typedef AuthGateIdentity = ({String userId, String accessToken});
typedef AuthGateIdentityProvider = AuthGateIdentity? Function();

bool get isSupabaseConfigured =>
    supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (isSupabaseConfigured) {
    await Supabase.initialize(
      url: supabaseUrl,
      publishableKey: supabasePublishableKey,
    );
  }

  runApp(const DormNApp());
}

class DormNApp extends StatelessWidget {
  const DormNApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DormN',
      navigatorObservers: [authGateRouteObserver, chatRouteObserver],
      theme: ThemeData(
        colorScheme: .fromSeed(seedColor: const Color(0xFF3156D9)),
        scaffoldBackgroundColor: const Color(0xFFF7F8FC),
      ),
      home: isSupabaseConfigured ? const AuthGate() : const ConfigurationPage(),
    );
  }
}

class ConfigurationPage extends StatelessWidget {
  const ConfigurationPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Supabase 설정이 없습니다.\n\n'
            'SUPABASE_URL과 SUPABASE_PUBLISHABLE_KEY를\n'
            '--dart-define으로 전달해 주세요.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({
    this.api,
    this.locationDevice,
    this.identityProvider,
    this.identityChanges,
    super.key,
  });

  final DormNApi? api;
  final LocationDevice? locationDevice;
  final AuthGateIdentityProvider? identityProvider;
  final Stream<AuthGateIdentity?>? identityChanges;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> with RouteAware {
  DormNApi get _api => widget.api ?? const DormNApi();

  AuthGateIdentity? _identity;
  UserProfile? _profile;
  String? _profileError;
  bool _isProfileLoading = false;
  bool _deferProfileGate = false;
  bool _isOpeningOnboardingVerification = false;
  int _profileRequestVersion = 0;
  StreamSubscription<AuthState>? _authSubscription;
  StreamSubscription<AuthGateIdentity?>? _identitySubscription;
  ModalRoute<dynamic>? _subscribedRoute;

  @override
  void initState() {
    super.initState();
    _identity = _currentIdentity();
    if (_identity != null) unawaited(_loadProfile());

    if (widget.identityChanges != null) {
      _identitySubscription = widget.identityChanges!.listen(_handleIdentity);
    } else if (widget.identityProvider == null) {
      try {
        _authSubscription = Supabase.instance.client.auth.onAuthStateChange
            .listen(
              (state) => _handleIdentity(_identityFromSession(state.session)),
            );
      } catch (_) {
        // DormNApp shows ConfigurationPage until Supabase is initialized.
      }
    }
  }

  AuthGateIdentity? _identityFromSession(Session? session) {
    if (session == null || session.accessToken.isEmpty) return null;
    return (userId: session.user.id, accessToken: session.accessToken);
  }

  AuthGateIdentity? _currentIdentity() {
    final provider = widget.identityProvider;
    if (provider != null) return provider();
    try {
      return _identityFromSession(Supabase.instance.client.auth.currentSession);
    } catch (_) {
      return null;
    }
  }

  void _handleIdentity(AuthGateIdentity? identity) {
    if (!mounted) return;
    final routeIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    setState(() {
      _identity = identity;
      _profile = null;
      _profileError = null;
      _isProfileLoading = identity != null;
      _deferProfileGate = identity != null && !routeIsCurrent;
      _profileRequestVersion += 1;
    });
    if (identity != null) {
      unawaited(_loadProfile());
    }
  }

  Future<void> _loadProfile({bool preserveCurrentProfile = false}) async {
    final identity = _currentIdentity() ?? _identity;
    final requestVersion = ++_profileRequestVersion;
    if (identity == null) {
      if (!mounted) return;
      setState(() {
        _identity = null;
        _profile = null;
        _profileError = null;
        _isProfileLoading = false;
      });
      return;
    }
    if (mounted) {
      final keepCurrentProfile = preserveCurrentProfile && _profile != null;
      setState(() {
        _identity = identity;
        if (!keepCurrentProfile) _profile = null;
        _profileError = null;
        _isProfileLoading = !keepCurrentProfile;
      });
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
      final keepCurrentProfile = preserveCurrentProfile && _profile != null;
      setState(() {
        if (!keepCurrentProfile) _profileError = error.message;
        _isProfileLoading = false;
      });
    } catch (_) {
      if (!mounted || requestVersion != _profileRequestVersion) return;
      final keepCurrentProfile = preserveCurrentProfile && _profile != null;
      setState(() {
        if (!keepCurrentProfile) {
          _profileError = '사용자 정보를 불러오지 못했습니다. 다시 시도해주세요.';
        }
        _isProfileLoading = false;
      });
    }
  }

  void _acceptProfile(UserProfile profile) {
    if (!mounted || profile.id != _identity?.userId) return;
    setState(() {
      _profile = profile;
      _profileError = null;
      _isProfileLoading = false;
    });
  }

  void _handleRoomRegistered(UserProfile profile) {
    _acceptProfile(profile);
    if (profile.roomNumber?.trim().isNotEmpty != true ||
        profile.dormVerified ||
        _isOpeningOnboardingVerification) {
      return;
    }

    _isOpeningOnboardingVerification = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final identity = _currentIdentity() ?? _identity;
      if (!mounted || identity == null || identity.userId != profile.id) {
        _isOpeningOnboardingVerification = false;
        return;
      }
      unawaited(
        Navigator.of(context)
            .push<bool>(
              MaterialPageRoute(
                builder: (_) => LocationVerificationPage(
                  api: _api,
                  locationDevice: widget.locationDevice,
                  identityProvider: () {
                    final current = _currentIdentity() ?? _identity;
                    if (current == null) return null;
                    return (
                      userId: current.userId,
                      accessToken: current.accessToken,
                    );
                  },
                ),
              ),
            )
            .then((_) => _isOpeningOnboardingVerification = false),
      );
    });
  }

  PostListPage _buildFeed() => PostListPage(
    api: _api,
    identityProvider: () {
      final identity = _currentIdentity() ?? _identity;
      if (identity == null) return null;
      return (userId: identity.userId, accessToken: identity.accessToken);
    },
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _subscribedRoute) {
      if (_subscribedRoute != null) {
        authGateRouteObserver.unsubscribe(this);
      }
      _subscribedRoute = route;
      authGateRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPopNext() {
    _deferProfileGate = false;
    unawaited(_loadProfile(preserveCurrentProfile: true));
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _identitySubscription?.cancel();
    authGateRouteObserver.unsubscribe(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final identity = _identity;
    if (identity == null) {
      return LoginPage(
        onBrowseAsGuest: () {
          Navigator.of(
            context,
          ).push<void>(MaterialPageRoute(builder: (_) => const PostListPage()));
        },
      );
    }
    if (_deferProfileGate) return _buildFeed();
    if (_isProfileLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_profileError != null || _profile == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_profileError ?? '사용자 정보를 찾을 수 없습니다.'),
              const SizedBox(height: 12),
              FilledButton(onPressed: _loadProfile, child: const Text('다시 시도')),
            ],
          ),
        ),
      );
    }

    final profile = _profile!;
    if (profile.roomNumber?.trim().isNotEmpty != true) {
      return RoomRegistrationPage(
        api: _api,
        accessTokenProvider: () => _currentIdentity()?.accessToken,
        onRegistered: _handleRoomRegistered,
      );
    }
    return _buildFeed();
  }
}
