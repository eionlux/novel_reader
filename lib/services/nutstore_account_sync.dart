import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'cloud_account_service.dart';
import 'nutstore_service.dart';

/// 会员账号同步坚果云凭据：
/// - 登录且是会员后，从当前账号的 user_metadata 读 `nutstore_email` /
///   `nutstore_password`，换设备登录同一账号即自动连接，不用手输；
/// - 本机连上坚果云后，把凭据写回同一账号的 metadata；
/// - 凭据只跟随绑定它的那个 Wisebook 账号，别的账号登录不会拿到。
class NutstoreAccountSync {
  NutstoreAccountSync._();
  static final NutstoreAccountSync instance = NutstoreAccountSync._();

  static const String _emailKey = 'nutstore_email';
  static const String _passwordKey = 'nutstore_password';

  bool _started = false;
  bool _busy = false;
  Timer? _timer;

  void start() {
    if (_started) return;
    _started = true;
    CloudAccountService.instance.addListener(_schedule);
    NutstoreService.instance.addListener(_schedule);
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 2), _sync);
  }

  Future<void> _sync() async {
    if (_busy) return;
    final account = CloudAccountService.instance;
    if (!account.configured || !account.ready) return;
    if (!account.signedIn || !account.isMember) return;
    final uid = account.userId;
    if (uid.isEmpty) return;

    final nut = NutstoreService.instance;
    await nut.load();
    if (!nut.loaded) return;

    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null || user.id != uid) return;

    _busy = true;
    try {
      final meta = user.userMetadata ?? const <String, dynamic>{};
      final cloudEmail = (meta[_emailKey] as String? ?? '').trim();
      final cloudPassword = (meta[_passwordKey] as String? ?? '').trim();

      if (cloudEmail.isNotEmpty && cloudPassword.isNotEmpty) {
        // 本机已经有可用的坚果云凭据就不再覆盖，避免换书站账号时互相打架
        if (nut.connected) {
          if (nut.ownerAccountId.isEmpty) await nut.bindOwner(uid);
          if (nut.ownerAccountId != uid) return;
          if (nut.credentialEmail != cloudEmail ||
              nut.credentialPassword != cloudPassword) {
            await _upload(uid, nut);
          }
          return;
        }
        final error = await nut.connect(
          email: cloudEmail,
          password: cloudPassword,
        );
        if (error == null) {
          await nut.bindOwner(uid);
          unawaited(nut.syncNow());
          return;
        }
        // 503 限流时凭据已经存在本机；同步到会员账号，换设备也不用重输。
        if (nut.hasCredentials) {
          if (nut.temporarilyBlocked) {
            try {
              await _upload(uid, nut);
            } catch (_) {}
            _retryLater(const Duration(minutes: 10));
          } else {
            _retryLater(const Duration(minutes: 30));
          }
        }
        return;
      }

      // 云端还没有凭据：只有本机凭据属于这个账号（或从未绑定）时才上传
      if (!nut.hasCredentials || !nut.autoConnectAllowed) return;
      if (nut.ownerAccountId.isNotEmpty && nut.ownerAccountId != uid) {
        // 坚果云账号就是当前 Wisebook 登录邮箱时，认作同一个人换了会员账号，
        // 直接把凭据改绑过来，不再让用户重输。
        final sameEmail =
            nut.credentialEmail.trim().toLowerCase() ==
            account.email.trim().toLowerCase();
        if (!sameEmail) {
          // 本机这份坚果云凭据属于另一个 Wisebook 账号：不写进当前账号，
          // 同时断开，避免当前账号用到别人的坚果云。
          await nut.unmount(manual: false);
          return;
        }
        await nut.bindOwner(uid);
      }
      await _upload(uid, nut);
    } catch (_) {
      // 网络失败不打扰阅读，下次登录/连接时再试
    } finally {
      _busy = false;
    }
  }

  void _retryLater(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, _sync);
  }

  Future<void> _upload(String uid, NutstoreService nut) async {
    await Supabase.instance.client.auth.updateUser(
      UserAttributes(
        data: {
          _emailKey: nut.credentialEmail,
          _passwordKey: nut.credentialPassword,
        },
      ),
    );
    await nut.bindOwner(uid);
  }

  /// 退出登录或切换账号后立刻按新账号重新对齐。
  void retry() => _schedule();
}
