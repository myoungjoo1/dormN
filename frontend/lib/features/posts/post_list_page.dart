import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/api/api_exception.dart';
import '../../core/api/dormn_api.dart';
import '../../models/post.dart';
import '../chat/chat_unread_controller.dart';
import '../auth/login_page.dart';
import '../chat/chat_room_list_page.dart';
import '../mypage/mypage_page.dart';
import '../mypage/purchase_history_page.dart';
import 'post_create_page.dart';
import 'post_detail_page.dart';

const _blue = Color(0xFF3156D9);
const _pageBackground = Color(0xFFF7F8FC);

typedef FeedIdentity = ({String userId, String accessToken});
typedef FeedIdentityProvider = FeedIdentity? Function();

class PostListPage extends StatefulWidget {
  const PostListPage({
    this.api,
    this.identityProvider,
    this.identityChanges,
    super.key,
  });

  final DormNApi? api;
  final FeedIdentityProvider? identityProvider;
  final Stream<FeedIdentity?>? identityChanges;

  @override
  State<PostListPage> createState() => _PostListPageState();
}

class _PostListPageState extends State<PostListPage>
    with WidgetsBindingObserver {
  DormNApi get _api => widget.api ?? const DormNApi();
  List<Post> _posts = [];
  String? _roomNumber;
  bool? _dormVerified;
  String? _postsError;
  bool _isPostsLoading = true;
  Set<int>? _joinedPostIds;
  Set<int> _removedPostIds = {};
  String? _participationError;
  int _selectedFilter = 0;
  String? _activeUserId;
  int _profileRequestVersion = 0;
  int _postsRequestVersion = 0;
  int _participationRequestVersion = 0;
  StreamSubscription<AuthState>? _authSubscription;
  StreamSubscription<FeedIdentity?>? _identitySubscription;
  Timer? _deadlineRefreshTimer;

  SupabaseClient get _supabase => Supabase.instance.client;

  FeedIdentity? _currentIdentity() {
    final provider = widget.identityProvider;
    if (provider != null) return provider();
    try {
      final session = _supabase.auth.currentSession;
      if (session == null || session.accessToken.isEmpty) return null;
      return (userId: session.user.id, accessToken: session.accessToken);
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenToAuthState();
    _loadMyProfile();
    _loadPosts();
    _loadMyParticipations(_currentIdentity());
  }

  void _listenToAuthState() {
    final identityChanges = widget.identityChanges;
    if (identityChanges != null) {
      _identitySubscription = identityChanges.listen(_handleIdentityChange);
      return;
    }
    if (widget.identityProvider != null) return;
    _authSubscription = _supabase.auth.onAuthStateChange.listen((state) {
      final session = state.session;
      _handleIdentityChange(
        session == null || session.accessToken.isEmpty
            ? null
            : (userId: session.user.id, accessToken: session.accessToken),
      );
    });
  }

  void _handleIdentityChange(FeedIdentity? identity) {
    if (!mounted) return;
    final nextUserId = identity?.userId;
    if (_activeUserId == nextUserId &&
        (identity != null || _joinedPostIds != null)) {
      return;
    }

    _profileRequestVersion += 1;
    _participationRequestVersion += 1;
    _activeUserId = nextUserId;
    setState(() {
      _roomNumber = null;
      _dormVerified = null;
      _joinedPostIds = identity == null ? <int>{} : null;
      _removedPostIds = {};
      _participationError = null;
    });

    if (identity == null) {
      unawaited(_loadPosts());
      return;
    }
    unawaited(_loadMyProfile());
    unawaited(_loadPosts());
    unawaited(_loadMyParticipations(identity));
  }

  Future<void> _loadMyProfile() async {
    final identity = _currentIdentity();
    if (identity == null) return;
    final requestVersion = ++_profileRequestVersion;
    _activeUserId = identity.userId;

    try {
      final profile = await _api.getMyProfile(identity.accessToken);
      if (!mounted ||
          requestVersion != _profileRequestVersion ||
          _currentIdentity()?.userId != identity.userId) {
        return;
      }
      setState(() {
        _roomNumber = profile.roomNumber;
        _dormVerified = profile.dormVerified;
      });
    } catch (_) {
      // The feed remains usable even when the optional room label fails to load.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _deadlineRefreshTimer?.cancel();
    _authSubscription?.cancel();
    _identitySubscription?.cancel();
    super.dispose();
  }

  Future<void> _loadPosts() async {
    final requestVersion = ++_postsRequestVersion;
    setState(() {
      _isPostsLoading = true;
      _postsError = null;
    });

    try {
      final posts = await _api.getPosts();
      if (!mounted || requestVersion != _postsRequestVersion) return;
      setState(() {
        _isPostsLoading = false;
        _posts = posts;
      });
      _scheduleDeadlineRefresh();
    } on ApiException catch (error) {
      if (!mounted || requestVersion != _postsRequestVersion) return;
      setState(() {
        _isPostsLoading = false;
        _postsError = error.message;
      });
      _scheduleDeadlineRefresh();
    } catch (error) {
      if (!mounted || requestVersion != _postsRequestVersion) return;
      setState(() {
        _isPostsLoading = false;
        _postsError = '공동구매 목록 연결 실패\n$error';
      });
      _scheduleDeadlineRefresh();
    }
  }

  void _scheduleDeadlineRefresh() {
    _deadlineRefreshTimer?.cancel();
    final now = DateTime.now();
    final recruiting = _posts
        .where((post) => post.status == 'RECRUITING')
        .toList();
    if (recruiting.isEmpty) return;

    final expired = recruiting.where((post) => !post.deadline.isAfter(now));
    final delay = expired.isNotEmpty
        ? const Duration(seconds: 10)
        : recruiting
                  .map((post) => post.deadline)
                  .reduce((a, b) => a.isBefore(b) ? a : b)
                  .difference(now) +
              const Duration(milliseconds: 100);
    _deadlineRefreshTimer = Timer(delay, () {
      if (!mounted) return;
      setState(() {});
      unawaited(_loadPosts());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refreshFeed());
  }

  Future<void> _loadMyParticipations(FeedIdentity? identity) async {
    if (!mounted) return;
    final requestVersion = ++_participationRequestVersion;
    if (identity == null) {
      if (!mounted) return;
      setState(() {
        _joinedPostIds = <int>{};
        _removedPostIds = {};
        _participationError = null;
      });
      return;
    }

    setState(() {
      _joinedPostIds = null;
      _participationError = null;
    });
    try {
      final participations = await _api.getMyParticipations(
        accessToken: identity.accessToken,
      );
      if (!mounted ||
          requestVersion != _participationRequestVersion ||
          _currentIdentity()?.userId != identity.userId) {
        return;
      }
      setState(() {
        _joinedPostIds = participations
            .where((item) => !item.wasRemoved)
            .map((item) => item.post.id)
            .toSet();
        _removedPostIds = participations
            .where((item) => item.wasRemoved)
            .map((item) => item.post.id)
            .toSet();
        _participationError = null;
      });
    } catch (error) {
      if (!mounted ||
          requestVersion != _participationRequestVersion ||
          _currentIdentity()?.userId != identity.userId) {
        return;
      }
      // Keep the state unknown. A failed request must never enable a duplicate join.
      setState(() => _participationError = error.toString());
    }
  }

  Future<void> _refreshFeed() async {
    final identity = _currentIdentity();
    await Future.wait([_loadPosts(), _loadMyParticipations(identity)]);
  }

  _PostAction _actionFor(Post post) {
    final identity = _currentIdentity();
    final isAuthor = identity?.userId == post.authorId;
    final isJoined = _joinedPostIds?.contains(post.id) == true;
    final wasRemoved = _removedPostIds.contains(post.id);

    switch (post.status) {
      case 'COMPLETED':
      case 'CANCELLED':
        return wasRemoved ? _PostAction.removed : _PostAction.detail;
      case 'RECRUITING':
        if (isAuthor) return _PostAction.manage;
        if (_joinedPostIds == null) return _PostAction.unknown;
        if (isJoined) return _PostAction.joined;
        if (wasRemoved) return _PostAction.removed;
        return post.deadline.isAfter(DateTime.now())
            ? _PostAction.join
            : _PostAction.detail;
      case 'CLOSED':
      case 'ORDERED':
      case 'ARRIVED':
      case 'PICKUP':
        if (isAuthor) return _PostAction.manage;
        if (_joinedPostIds == null) return _PostAction.unknown;
        if (isJoined) return _PostAction.joined;
        return wasRemoved ? _PostAction.removed : _PostAction.detail;
      default:
        return _PostAction.detail;
    }
  }

  Future<void> _openPostCreate() async {
    if (_roomNumber?.trim().isNotEmpty != true) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('공동구매를 등록하려면 먼저 호실을 등록해주세요.')),
        );
      return;
    }
    if (_dormVerified != true) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('기숙사 인증을 완료한 사용자만 공동구매를 등록할 수 있어요.')),
        );
      return;
    }
    final result = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(builder: (_) => const PostCreatePage()),
    );
    if (!mounted || result == null) return;

    setState(() => _selectedFilter = 0);
    await _loadPosts();
    if (mounted && _postsError == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('공동구매가 등록되었습니다.')));
    }
  }

  Future<void> _openChat() async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const ChatRoomListPage()));
    if (mounted) await _refreshFeed();
  }

  Future<void> _openMypage() async {
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => const MypagePage()));
    if (mounted) await _loadMyProfile();
    if (mounted) await _refreshFeed();
  }

  Future<void> _openParticipationHistory() async {
    var identity = _currentIdentity();
    if (identity == null) {
      final signedIn = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => const LoginPage(returnAfterSignIn: true),
        ),
      );
      if (!mounted || signedIn != true) return;
      identity = _currentIdentity();
      if (identity == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('로그인 상태를 확인하지 못했습니다. 다시 시도해주세요.')),
        );
        return;
      }
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        settings: const RouteSettings(name: PurchaseHistoryPage.routeName),
        builder: (_) => PurchaseHistoryPage(
          initialTab: PurchaseHistoryTab.participated,
          api: _api,
          accessTokenProvider: () => _currentIdentity()?.accessToken,
        ),
      ),
    );
    if (mounted) await _refreshFeed();
  }

  List<Post> get _visiblePosts {
    final now = DateTime.now();
    if (_selectedFilter == 1) {
      return _posts.where((post) => post.status == 'RECRUITING').toList();
    }
    if (_selectedFilter == 2) {
      return _posts.where((post) {
        final remaining = post.deadline.difference(now);
        return post.status == 'RECRUITING' &&
            remaining.inHours >= 0 &&
            remaining.inHours <= 24;
      }).toList();
    }
    return _posts;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageBackground,
      floatingActionButton: FloatingActionButton(
        backgroundColor: _blue,
        foregroundColor: Colors.white,
        onPressed: _openPostCreate,
        child: const Icon(Icons.add, size: 32),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: 0,
        onDestinationSelected: (index) {
          if (index == 1) _openParticipationHistory();
          if (index == 2) _openChat();
          if (index == 3) _openMypage();
        },
        indicatorColor: const Color(0xFFE5EAFE),
        destinations: [
          NavigationDestination(
            icon: Icon(Icons.shopping_bag_outlined),
            selectedIcon: Icon(Icons.shopping_bag),
            label: '공구피드',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long),
            label: '참여내역',
          ),
          NavigationDestination(
            icon: ChatUnreadBadge(child: Icon(Icons.chat_bubble_outline)),
            selectedIcon: ChatUnreadBadge(child: Icon(Icons.chat_bubble)),
            label: '기숙사톡',
          ),
          NavigationDestination(
            icon: Icon(Icons.account_circle_outlined),
            selectedIcon: Icon(Icons.account_circle),
            label: '내정보',
          ),
        ],
      ),
      body: SafeArea(child: _buildFeed()),
    );
  }

  Widget _buildFeed() {
    if (_isPostsLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_postsError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_postsError!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _loadPosts, child: const Text('다시 시도')),
          ],
        ),
      );
    }

    final posts = _visiblePosts;
    return RefreshIndicator(
      onRefresh: _refreshFeed,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 104),
        children: [
          _FeedTitle(roomNumber: _roomNumber),
          const SizedBox(height: 16),
          const _TogetherBanner(),
          const SizedBox(height: 16),
          _FilterRow(
            selectedFilter: _selectedFilter,
            onSelected: (filter) => setState(() => _selectedFilter = filter),
          ),
          if (_participationError != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '참여 상태를 확인하지 못했습니다. 다시 시도해 주세요.',
                    style: TextStyle(color: Color(0xFF8A5A00), fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () => _loadMyParticipations(_currentIdentity()),
                  child: const Text('다시 시도'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          if (posts.isEmpty)
            const _EmptyFeed()
          else
            ...posts.map(
              (post) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _PostCard(
                  post: post,
                  action: _actionFor(post),
                  onTap: () => _openPostDetail(post),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openPostDetail(Post post) async {
    await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => PostDetailPage(
          postId: post.id,
          api: _api,
          onOpenParticipationHistory: _openParticipationHistory,
        ),
      ),
    );
    if (mounted) await _refreshFeed();
  }
}

class _FeedTitle extends StatelessWidget {
  const _FeedTitle({required this.roomNumber});

  final String? roomNumber;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Text(
          'DormN',
          style: TextStyle(
            color: _blue,
            fontSize: 22,
            fontWeight: FontWeight.w800,
          ),
        ),
        const Padding(
          padding: EdgeInsets.only(top: 12),
          child: Icon(Icons.circle, size: 7, color: Color(0xFF3BE07E)),
        ),
        const Spacer(),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: const Color(0xFFE2E8FF),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            '▣ ${roomNumber ?? '호실 미등록'}',
            style: const TextStyle(
              color: _blue,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
        ),
      ],
    );
  }
}

class _TogetherBanner extends StatelessWidget {
  const _TogetherBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 100,
      padding: const EdgeInsets.fromLTRB(16, 13, 14, 13),
      decoration: BoxDecoration(
        color: const Color(0xFFE9EEFF),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.whatshot_outlined, size: 13, color: _blue),
                    SizedBox(width: 4),
                    Text(
                      '실시간 룸메이트 나눔',
                      style: TextStyle(color: _blue, fontSize: 11),
                    ),
                  ],
                ),
                SizedBox(height: 4),
                Text(
                  '오늘 같이 살 사람?',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                ),
                SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: FittedBox(
                    alignment: Alignment.centerLeft,
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '수경재 공동구매 배송비 아끼고 날거로 득템해요',
                      style: TextStyle(color: _blue, fontSize: 11),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            width: 58,
            height: 58,
            decoration: const BoxDecoration(
              color: Color(0xFFDDE5FF),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.group_outlined, color: _blue, size: 30),
          ),
        ],
      ),
    );
  }
}

class _FilterRow extends StatelessWidget {
  const _FilterRow({required this.selectedFilter, required this.onSelected});

  final int selectedFilter;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    const filters = ['전체', '모집중', '마감임박'];
    return Row(
      children: [
        for (var index = 0; index < filters.length; index++) ...[
          ChoiceChip(
            label: Text(filters[index]),
            selected: selectedFilter == index,
            selectedColor: _blue,
            showCheckmark: false,
            labelStyle: TextStyle(
              color: selectedFilter == index
                  ? Colors.white
                  : const Color(0xFF4E5568),
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
            side: BorderSide.none,
            shape: const StadiumBorder(),
            onSelected: (_) => onSelected(index),
          ),
          if (index != filters.length - 1) const SizedBox(width: 8),
        ],
        const Spacer(),
        Container(
          padding: const EdgeInsets.all(8),
          decoration: const BoxDecoration(
            color: Color(0xFFF0F2F8),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.tune, size: 18, color: Color(0xFF4E5568)),
        ),
      ],
    );
  }
}

enum _PostAction { join, joined, removed, manage, detail, unknown }

extension on _PostAction {
  String get label => switch (this) {
    _PostAction.join => '참여하기',
    _PostAction.joined => '참여완료',
    _PostAction.removed => '참여 제외',
    _PostAction.manage => '관리하기',
    _PostAction.detail => '상세보기',
    _PostAction.unknown => '상태 확인 필요',
  };
}

class _PostCard extends StatelessWidget {
  const _PostCard({
    required this.post,
    required this.action,
    required this.onTap,
  });

  final Post post;
  final _PostAction action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isExpiredRecruiting =
        post.status == 'RECRUITING' && !post.deadline.isAfter(DateTime.now());
    final isRecruiting = post.status == 'RECRUITING' && !isExpiredRecruiting;
    final actionBackground = switch (action) {
      _PostAction.join => _blue,
      _PostAction.joined => const Color(0xFFE4F6E9),
      _PostAction.removed => const Color(0xFFF0F2F8),
      _PostAction.manage => const Color(0xFFE5EAFE),
      _PostAction.detail => const Color(0xFFF0F2F8),
      _PostAction.unknown => const Color(0xFFFFF2D6),
    };
    final actionForeground = switch (action) {
      _PostAction.join => Colors.white,
      _PostAction.joined => const Color(0xFF23783E),
      _PostAction.removed => const Color(0xFF697386),
      _PostAction.manage => _blue,
      _PostAction.detail => const Color(0xFF4E5568),
      _PostAction.unknown => const Color(0xFF8A5A00),
    };
    final actionIcon = switch (action) {
      _PostAction.join => Icons.add_circle_outline,
      _PostAction.joined => Icons.check_circle,
      _PostAction.removed => Icons.person_off_outlined,
      _PostAction.manage => Icons.tune,
      _PostAction.detail => Icons.chevron_right,
      _PostAction.unknown => Icons.help_outline,
    };
    final statusColor = isRecruiting
        ? const Color(0xFF48D979)
        : const Color(0xFFF5B85B);
    final progress = post.filledQuantity / post.totalQuantity;

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFFE7EAF2)),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0F2FF),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: const Text(
                      '공동구매',
                      style: TextStyle(color: _blue, fontSize: 10),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    _formatDeadline(post.deadline),
                    style: const TextStyle(
                      color: Color(0xFF7B8398),
                      fontSize: 11,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      isExpiredRecruiting
                          ? '● 마감 처리 중'
                          : isRecruiting
                          ? '● 모집중'
                          : '● ${post.status}',
                      style: const TextStyle(
                        color: Color(0xFF123824),
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                post.productName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F5FF),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.location_on_outlined,
                      size: 16,
                      color: _blue,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '${post.authorRoomNumber ?? '호실 미등록'} · ${post.pickupLocation}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF4E5568),
                        ),
                      ),
                    ),
                    Text(
                      '${post.totalPrice}원',
                      style: const TextStyle(
                        color: _blue,
                        fontWeight: FontWeight.w800,
                        fontSize: 20,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Text(
                    '${post.filledQuantity} / ${post.totalQuantity}${post.quantityUnitLabel} 참여',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${(progress * 100).round()}% 달성',
                    style: const TextStyle(color: _blue, fontSize: 11),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 7,
                  color: _blue,
                  backgroundColor: const Color(0xFFE4E8F2),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _SmallInfo(
                    icon: Icons.inventory_2_outlined,
                    text:
                        '${post.remainingQuantity}${post.quantityUnitLabel} 남음',
                  ),
                  const SizedBox(width: 10),
                  _SmallInfo(
                    icon: Icons.schedule,
                    text: _formatDeadline(post.deadline),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: actionBackground,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(actionIcon, size: 15, color: actionForeground),
                        const SizedBox(width: 4),
                        Text(
                          action.label,
                          style: TextStyle(
                            color: actionForeground,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SmallInfo extends StatelessWidget {
  const _SmallInfo({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: const Color(0xFFFFA900)),
        const SizedBox(width: 3),
        Text(
          text,
          style: const TextStyle(fontSize: 10, color: Color(0xFF6C7488)),
        ),
      ],
    );
  }
}

class _EmptyFeed extends StatelessWidget {
  const _EmptyFeed();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.only(top: 96),
      child: Center(
        child: Column(
          children: [
            Icon(
              Icons.shopping_bag_outlined,
              size: 42,
              color: Color(0xFF9BA4BA),
            ),
            SizedBox(height: 12),
            Text('아직 등록된 공동구매가 없어요.'),
            SizedBox(height: 4),
            Text(
              '+ 버튼을 눌러 첫 공동구매를 만들어보세요.',
              style: TextStyle(color: Color(0xFF7B8398), fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

String _formatDeadline(DateTime deadline) {
  final local = deadline.toLocal();
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '${local.month}/${local.day} $hour:$minute';
}
