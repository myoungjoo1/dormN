import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/api/api_exception.dart';
import '../../core/api/dormn_api.dart';
import '../../models/user_profile.dart';

const _blue = Color(0xFF3156D9);
const _pageBackground = Color(0xFFF7F8FC);

typedef RoomRegistrationAccessTokenProvider = String? Function();

class RoomRegistrationPage extends StatefulWidget {
  const RoomRegistrationPage({
    this.api,
    this.accessTokenProvider,
    this.onRegistered,
    super.key,
  });

  final DormNApi? api;
  final RoomRegistrationAccessTokenProvider? accessTokenProvider;
  final ValueChanged<UserProfile>? onRegistered;

  @override
  State<RoomRegistrationPage> createState() => _RoomRegistrationPageState();
}

class _RoomRegistrationPageState extends State<RoomRegistrationPage> {
  final _formKey = GlobalKey<FormState>();
  final _roomNumberController = TextEditingController();
  bool _isSaving = false;
  String? _error;

  DormNApi get _api => widget.api ?? const DormNApi();

  String? _accessToken() {
    final provider = widget.accessTokenProvider;
    if (provider != null) return provider();
    try {
      final session = Supabase.instance.client.auth.currentSession;
      return session?.accessToken.isNotEmpty == true
          ? session!.accessToken
          : null;
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    _roomNumberController.dispose();
    super.dispose();
  }

  String? _validateRoomNumber(String? value) {
    final roomNumber = value?.trim() ?? '';
    if (roomNumber.isEmpty) return '호실 번호를 입력해주세요.';
    if (!RegExp(r'^[0-9]{3,4}-[1-9][0-9]*$').hasMatch(roomNumber)) {
      return '호실 번호를 확인해주세요. 예: 717-2';
    }
    return null;
  }

  Future<void> _saveRoomNumber() async {
    if (_isSaving || !_formKey.currentState!.validate()) return;
    final accessToken = _accessToken();
    if (accessToken == null || accessToken.isEmpty) {
      setState(() => _error = '로그인이 필요합니다. 다시 로그인해주세요.');
      return;
    }

    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      final profile = await _api.updateMyProfile(
        roomNumber: _roomNumberController.text.trim(),
        accessToken: accessToken,
      );
      if (!mounted) return;
      final onRegistered = widget.onRegistered;
      if (onRegistered != null) {
        onRegistered(profile);
      } else {
        Navigator.of(context).pop(profile);
      }
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = _errorMessage(error));
    } catch (_) {
      if (mounted) setState(() => _error = '호실을 등록하지 못했습니다. 다시 시도해주세요.');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  String _errorMessage(ApiException error) {
    switch (error.code) {
      case 'ROOM_NUMBER_ALREADY_REGISTERED':
        return '이미 다른 사용자가 등록한 호실입니다. 호실 번호를 확인해주세요.';
      case 'INVALID_ROOM_NUMBER':
        return '호실 번호를 확인해주세요. 예: 717-2';
      case 'AUTH_REQUIRED':
      case 'INVALID_ACCESS_TOKEN':
        return '로그인이 필요합니다. 다시 로그인해주세요.';
      default:
        return '호실을 등록하지 못했습니다. 잠시 후 다시 시도해주세요.';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageBackground,
      appBar: AppBar(
        backgroundColor: _pageBackground,
        elevation: 0,
        title: const Text(
          '호실 등록',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '기숙사 호실을 등록해주세요',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  SizedBox(height: 8),
                  Text(
                    '호실 등록 후 GPS 위치 인증을 진행합니다. 등록된 호실은 DormN 안에서 사용자 이름으로 표시됩니다.',
                    style: TextStyle(
                      color: Color(0xFF526079),
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '호실 번호',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: _roomNumberController,
                      enabled: !_isSaving,
                      textInputAction: TextInputAction.done,
                      keyboardType: TextInputType.text,
                      textCapitalization: TextCapitalization.none,
                      decoration: InputDecoration(
                        hintText: '예: 717-2',
                        filled: true,
                        fillColor: const Color(0xFFF7F8FC),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      validator: _validateRoomNumber,
                      onFieldSubmitted: (_) => _saveRoomNumber(),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        style: const TextStyle(
                          color: Color(0xFFD14343),
                          fontSize: 13,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: FilledButton(
                        onPressed: _isSaving ? null : _saveRoomNumber,
                        style: FilledButton.styleFrom(
                          backgroundColor: _blue,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        child: _isSaving
                            ? const SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text(
                                '호실 등록하고 계속하기',
                                style: TextStyle(fontWeight: FontWeight.w800),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
