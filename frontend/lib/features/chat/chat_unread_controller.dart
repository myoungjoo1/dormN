import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/api/api_exception.dart';
import '../../core/api/dormn_api.dart';
import '../../models/chat_room.dart';

typedef ChatUnreadSession = ({String userId, String accessToken});
typedef ChatUnreadSessionProvider = ChatUnreadSession? Function();

class ChatUnreadController with WidgetsBindingObserver {
  ChatUnreadController({
    DormNApi? api,
    this.sessionProvider,
    this.pollInterval = const Duration(seconds: 20),
  }) : _api = api ?? const DormNApi();

  static final ChatUnreadController instance = ChatUnreadController();

  final DormNApi _api;
  final ChatUnreadSessionProvider? sessionProvider;
  final Duration pollInterval;
  final ValueNotifier<Map<int, int>> roomCounts = ValueNotifier({});

  Timer? _timer;
  StreamSubscription<AuthState>? _authSubscription;
  String? _activeUserId;
  int _requestVersion = 0;
  bool _observingLifecycle = false;
  bool _started = false;

  int get totalUnreadCount =>
      roomCounts.value.values.fold(0, (total, count) => total + count);

  void start() {
    if (_started) return;
    _started = true;
    if (!_observingLifecycle) {
      WidgetsBinding.instance.addObserver(this);
      _observingLifecycle = true;
    }
    if (sessionProvider == null && _authSubscription == null) {
      try {
        _authSubscription = Supabase.instance.client.auth.onAuthStateChange
            .listen((state) {
              final nextUserId = state.session?.user.id;
              if (nextUserId == _activeUserId) return;
              _activeUserId = nextUserId;
              _requestVersion += 1;
              _publishCounts(const {});
              if (nextUserId != null) unawaited(refresh());
            });
      } catch (_) {
        // The current session is checked again when refresh runs.
      }
    }
    _timer ??= Timer.periodic(pollInterval, (_) => unawaited(refresh()));
    unawaited(refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void> refresh() async {
    final session = _currentSession();
    if (session == null) {
      _activeUserId = null;
      _requestVersion += 1;
      _publishCounts(const {});
      return;
    }

    if (_activeUserId != null && _activeUserId != session.userId) {
      _publishCounts(const {});
    }
    _activeUserId = session.userId;
    final requestVersion = ++_requestVersion;
    try {
      final rooms = await _api.getChatRooms(accessToken: session.accessToken);
      if (requestVersion != _requestVersion ||
          _currentSession()?.userId != session.userId) {
        return;
      }
      updateRooms(rooms);
    } on ApiException catch (error) {
      if (requestVersion == _requestVersion &&
          (error.code == 'AUTH_REQUIRED' ||
              error.code == 'INVALID_ACCESS_TOKEN' ||
              error.code == 'DORM_VERIFICATION_REQUIRED' ||
              error.code == 'ROOM_NUMBER_REQUIRED')) {
        _publishCounts(const {});
      }
    } catch (_) {
      // Keep the last known counts when the network is temporarily unavailable.
    }
  }

  void updateRooms(List<ChatRoom> rooms) {
    _publishCounts({for (final room in rooms) room.id: room.unreadCount});
  }

  void markRoomReadLocally(int roomId) {
    final next = Map<int, int>.of(roomCounts.value);
    next[roomId] = 0;
    _publishCounts(next);
  }

  ChatUnreadSession? _currentSession() {
    final provider = sessionProvider;
    if (provider != null) return provider();
    try {
      final session = Supabase.instance.client.auth.currentSession;
      if (session == null || session.accessToken.isEmpty) return null;
      return (userId: session.user.id, accessToken: session.accessToken);
    } catch (_) {
      return null;
    }
  }

  void _publishCounts(Map<int, int> counts) {
    roomCounts.value = Map.unmodifiable(counts);
  }

  void dispose() {
    _requestVersion += 1;
    _timer?.cancel();
    _timer = null;
    _authSubscription?.cancel();
    _authSubscription = null;
    if (_observingLifecycle) {
      WidgetsBinding.instance.removeObserver(this);
      _observingLifecycle = false;
    }
    _started = false;
  }
}

class ChatUnreadBadge extends StatefulWidget {
  const ChatUnreadBadge({
    required this.child,
    this.roomId,
    this.controller,
    super.key,
  });

  final Widget child;
  final int? roomId;
  final ChatUnreadController? controller;

  @override
  State<ChatUnreadBadge> createState() => _ChatUnreadBadgeState();
}

class _ChatUnreadBadgeState extends State<ChatUnreadBadge> {
  ChatUnreadController get _controller =>
      widget.controller ?? ChatUnreadController.instance;

  @override
  void initState() {
    super.initState();
    _controller.start();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Map<int, int>>(
      valueListenable: _controller.roomCounts,
      builder: (context, counts, _) {
        final unreadCount = widget.roomId == null
            ? counts.values.fold(0, (total, count) => total + count)
            : counts[widget.roomId] ?? 0;
        return _UnreadCountBadge(count: unreadCount, child: widget.child);
      },
    );
  }
}

class _UnreadCountBadge extends StatelessWidget {
  const _UnreadCountBadge({required this.count, required this.child});

  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        if (count > 0)
          Positioned(
            right: -11,
            top: -8,
            child: Container(
              constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: const BoxDecoration(
                color: Color(0xFFE53935),
                shape: BoxShape.rectangle,
                borderRadius: BorderRadius.all(Radius.circular(10)),
              ),
              alignment: Alignment.center,
              child: Text(
                count >= 100 ? '99+' : '$count',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  height: 1,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
