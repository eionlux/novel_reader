import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Supabase 登录和会员状态。应用用户只登录这一套账号。
///
/// 项目地址和 publishable/anon key 通过构建参数注入，不在应用里要求用户配置。
/// 卡密在服务端核销；客户端不能读取卡密清单或直接修改会员状态。
class CloudAccountService extends ChangeNotifier {
  CloudAccountService._();
  static final CloudAccountService instance = CloudAccountService._();

  static const String _configuredUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _configuredKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
  );

  String _url = '';
  String _anonKey = '';
  bool _ready = false;
  bool _loaded = false;
  bool _busy = false;
  String? _lastError;

  Session? _session;
  Map<String, dynamic>? _membership;
  DateTime? _membershipCheckedAt;
  String _membershipUserId = '';

  StreamSubscription<AuthState>? _authSub;

  bool get configured => _url.isNotEmpty && _anonKey.isNotEmpty;
  bool get ready => _ready;
  bool get loaded => _loaded;
  bool get busy => _busy;
  String? get lastError => _lastError;
  String get projectUrl => _url;

  bool get signedIn => _session?.user != null;
  String get email => _session?.user.email ?? '';
  String get userId => _session?.user.id ?? '';
  String get libraryAccount => signedIn ? userId : 'guest';

  String get displayName {
    if (!signedIn) return '未登录';
    final name = _session?.user.userMetadata?['display_name'] as String?;
    if (name != null && name.trim().isNotEmpty) return name.trim();
    final mail = email;
    final at = mail.indexOf('@');
    return at > 0 ? mail.substring(0, at) : mail;
  }

  bool get isMember {
    final row = _membership;
    if (!signedIn || row == null || _membershipUserId != userId) return false;
    if (row['is_member'] != true) return false;
    final raw = row['expires_at'];
    if (raw == null || (raw is String && raw.isEmpty)) return true;
    final expires = DateTime.tryParse(raw as String);
    return expires != null && expires.isAfter(DateTime.now());
  }

  bool get isPermanentMember =>
      isMember &&
      (_membership?['expires_at'] == null || _membership?['expires_at'] == '');

  String get membershipLabel {
    if (!signedIn) return '未登录';
    if (!isMember) return '未开通会员';
    final raw = _membership?['expires_at'];
    if (raw == null || (raw is String && raw.isEmpty)) return '永久会员';
    final expires = DateTime.tryParse(raw as String)?.toLocal();
    if (expires == null) return '会员有效';
    final y = expires.year.toString().padLeft(4, '0');
    final m = expires.month.toString().padLeft(2, '0');
    final d = expires.day.toString().padLeft(2, '0');
    return '$y-$m-$d 到期';
  }

  String get checkedAtText {
    final at = _membershipCheckedAt;
    if (at == null) return '';
    return '${at.month}-${at.day} ${at.hour.toString().padLeft(2, '0')}:'
        '${at.minute.toString().padLeft(2, '0')}';
  }

  /// 云同步准入提示；null 表示允许。
  String? get cloudBlockReason {
    if (!configured || !_ready) {
      return '登录服务暂不可用，请稍后重试';
    }
    if (!signedIn) return '云备份与同步需要先登录账号';
    if (!isMember) return '云备份与同步是会员功能，请先激活会员';
    return null;
  }

  Future<void> load() async {
    if (_loaded) return;
    _url = _configuredUrl.trim().replaceAll(RegExp(r'/+$'), '');
    _anonKey = _configuredKey.trim();
    if (configured) {
      await _initialize();
    } else {
      _lastError = '此版本未连接登录服务';
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _initialize() async {
    try {
      await Supabase.initialize(url: _url, publishableKey: _anonKey);
      _ready = true;
      _lastError = null;
      _session = Supabase.instance.client.auth.currentSession;
      _authSub?.cancel();
      _authSub = Supabase.instance.client.auth.onAuthStateChange.listen(
        (state) {
          final previousUserId = _session?.user.id;
          _session = state.session;
          final nextUserId = _session?.user.id;
          if (state.event == AuthChangeEvent.signedOut ||
              previousUserId != nextUserId) {
            _membership = null;
            _membershipUserId = '';
            _membershipCheckedAt = null;
          }
          if (nextUserId != null && previousUserId != nextUserId) {
            unawaited(refreshMembership(silent: true));
          }
          notifyListeners();
        },
        onError: (Object error) {
          _lastError = '登录状态同步失败：$error';
          notifyListeners();
        },
      );
      if (_session != null) {
        unawaited(refreshMembership(silent: true));
      }
    } catch (error) {
      _ready = false;
      _lastError = '登录服务初始化失败：$error';
    }
  }

  Future<String?> signIn(String email, String password) async {
    if (!_ready) return '登录服务暂不可用，请稍后重试';
    if (_busy) return null;
    _busy = true;
    notifyListeners();
    try {
      final res = await Supabase.instance.client.auth
          .signInWithPassword(email: email.trim(), password: password)
          .timeout(const Duration(seconds: 12));
      _session = res.session;
      await refreshMembership(silent: true);
      return null;
    } on AuthException catch (e) {
      return _authMessage(e);
    } catch (e) {
      return '登录失败：$e';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<String?> signUp(String email, String password) async {
    if (!_ready) return '登录服务暂不可用，请稍后重试';
    if (_busy) return null;
    _busy = true;
    notifyListeners();
    try {
      final res = await Supabase.instance.client.auth
          .signUp(email: email.trim(), password: password)
          .timeout(const Duration(seconds: 12));
      if (res.session == null) {
        return '注册成功，请到邮箱完成确认后再登录';
      }
      _session = res.session;
      await refreshMembership(silent: true);
      return null;
    } on AuthException catch (e) {
      return _authMessage(e);
    } catch (e) {
      return '注册失败：$e';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> signOut() async {
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (_) {}
    _session = null;
    _membership = null;
    _membershipUserId = '';
    _membershipCheckedAt = null;
    notifyListeners();
  }

  Future<void> ensureFresh({
    Duration ttl = const Duration(minutes: 10),
    Duration max = const Duration(seconds: 3),
  }) async {
    if (!_ready || !signedIn) return;
    final checked = _membershipCheckedAt;
    if (checked != null && DateTime.now().difference(checked) < ttl) return;
    await refreshMembership(silent: true).timeout(max, onTimeout: () {});
  }

  /// 只读取当前用户的会员行；客户端没有更新会员状态的权限。
  Future<void> refreshMembership({bool silent = false}) async {
    if (!_ready || !signedIn) return;
    final checkedUserId = userId;
    try {
      final row = await Supabase.instance.client
          .from('app_accounts')
          .select('is_member, expires_at, updated_at')
          .eq('user_id', checkedUserId)
          .maybeSingle()
          .timeout(const Duration(seconds: 8));
      if (userId != checkedUserId) return;
      _membership = row == null ? null : Map<String, dynamic>.from(row);
      _membershipUserId = checkedUserId;
      _membershipCheckedAt = DateTime.now();
      _lastError = null;
    } catch (error) {
      if (!silent) _lastError = '读取会员状态失败：$error';
    }
    notifyListeners();
  }

  Future<String?> redeemMembershipCard(String code) async {
    if (!_ready || !signedIn) return '请先登录账号';
    if (_busy) return '操作正在进行，请稍后再试';
    final cardCode = code.trim().toUpperCase();
    if (cardCode.isEmpty) return '请输入会员卡密';

    _busy = true;
    notifyListeners();
    try {
      final response = await Supabase.instance.client
          .rpc('redeem_membership_card', params: {'p_code': cardCode})
          .timeout(const Duration(seconds: 15));
      final result = response is Map
          ? Map<String, dynamic>.from(response)
          : <String, dynamic>{'ok': false, 'error': 'bad_response'};
      if (result['ok'] != true) {
        return _cardMessage(result['error']?.toString() ?? 'unknown');
      }

      _membership = {'is_member': true, 'expires_at': result['expires_at']};
      _membershipUserId = userId;
      _membershipCheckedAt = DateTime.now();
      _lastError = null;
      unawaited(refreshMembership(silent: true));
      return null;
    } catch (error) {
      return '卡密激活失败：$error';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  String _cardMessage(String code) {
    switch (code) {
      case 'not_authenticated':
        return '请先登录账号';
      case 'invalid_card':
        return '卡密无效，请检查后重试';
      case 'card_expired':
        return '这张会员卡密已过激活期限';
      case 'card_used':
        return '这张会员卡密已经使用过';
      case 'already_permanent':
        return '当前账号是永久会员，无需再激活卡密';
      case 'account_missing':
        return '账号资料尚未建立，请刷新后重试';
      default:
        return '卡密激活失败：$code';
    }
  }

  String _authMessage(AuthException e) {
    final message = e.message.toLowerCase();
    if (message.contains('invalid login credentials')) return '邮箱或密码不对';
    if (message.contains('email not confirmed')) return '邮箱还未确认，请先到邮箱点确认链接';
    if (message.contains('user already registered')) return '这个邮箱已经注册过了，直接登录即可';
    if (message.contains('password should be at least')) return '密码太短，至少 6 位';
    if (message.contains('rate limit')) return '操作太频繁，请稍后再试';
    if (e.statusCode == '400') return '请求无效：${e.message}';
    return '登录服务返回：${e.message}';
  }
}
