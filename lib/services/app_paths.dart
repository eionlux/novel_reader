import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 应用数据目录与书库目录（Windows / Android）
class AppPaths {
  static const MethodChannel _androidPaths = MethodChannel(
    'com.danqing.novel_reader/app_paths',
  );

  /// Android 私有目录由系统 API 提供，避免直接操作受限的共享存储路径。
  static String? _androidRoot;

  /// 仅测试用：把数据目录 / 书库目录重定向到临时目录，避免读写真实用户数据。
  static String? debugDataRoot;
  static String? debugBooksRoot;

  static String get _androidDataRoot {
    final root = _androidRoot;
    if (root == null) {
      throw StateError('Android app data directory has not been initialized');
    }
    return root;
  }

  static String get _home =>
      Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      '.';

  static String get appData {
    final debug = debugDataRoot;
    if (debug != null && debug.isNotEmpty) return debug;
    if (Platform.isAndroid) return _androidDataRoot;
    final appDataEnv = Platform.environment['APPDATA'];
    if (appDataEnv != null && appDataEnv.isNotEmpty) {
      return '$appDataEnv\\DanQingReader';
    }
    return '$_home\\.danqing_reader';
  }

  static String get booksDir {
    final debug = debugBooksRoot;
    if (debug != null && debug.isNotEmpty) return debug;
    return Platform.isAndroid
        ? '$_androidDataRoot/books'
        : '$_home\\Documents\\丹青阅读\\书库';
  }

  static String get libraryFile =>
      Platform.isAndroid ? '$appData/library.json' : '$appData\\library.json';

  /// 仅用于迁移旧版本地账户数据。
  static String libraryFileFor(String account) => Platform.isAndroid
      ? '$appData/library_$account.json'
      : '$appData\\library_$account.json';

  /// 旧版本地账户名单，首次升级时把它们的书库合并进唯一书库。
  static Future<List<String>> legacyLocalAccounts() async {
    final accounts = <String>[];
    try {
      final session = File(sessionFile);
      if (await session.exists()) {
        final json = jsonDecode(await session.readAsString());
        final current = json is Map ? json['username'] : null;
        if (current is String && current.trim().isNotEmpty) {
          accounts.add(current.trim());
        }
      }
    } catch (_) {}
    try {
      final users = File(usersFile);
      if (await users.exists()) {
        final json = jsonDecode(await users.readAsString());
        if (json is List) {
          for (final value in json) {
            if (value is Map && value['username'] is String) {
              final name = (value['username'] as String).trim();
              if (name.isNotEmpty) accounts.add(name);
            }
          }
        }
      }
    } catch (_) {}
    accounts.add('guest');
    return accounts.toSet().toList();
  }

  static String get usersFile =>
      Platform.isAndroid ? '$appData/users.json' : '$appData\\users.json';

  static String get sessionFile =>
      Platform.isAndroid ? '$appData/session.json' : '$appData\\session.json';

  static String get settingsFile =>
      Platform.isAndroid ? '$appData/settings.json' : '$appData\\settings.json';

  static String get appSettingsFile => Platform.isAndroid
      ? '$appData/app_settings.json'
      : '$appData\\app_settings.json';

  static String get shelvesFile =>
      Platform.isAndroid ? '$appData/shelves.json' : '$appData\\shelves.json';

  /// 坚果云 WebDAV 挂载配置：账号、应用密码、同步根目录。
  static String get nutstoreFile =>
      Platform.isAndroid ? '$appData/nutstore.json' : '$appData\\nutstore.json';

  /// 每个账户独立的书签文件。
  static String bookmarksFileFor(String account) => Platform.isAndroid
      ? '$appData/bookmarks_$account.json'
      : '$appData\\bookmarks_$account.json';

  /// 封面图缓存目录（从 EPUB/MOBI 提取，或同名 sidecar 图片）。
  static String get coversDir =>
      Platform.isAndroid ? '$appData/covers' : '$appData\\covers';

  /// 书内插图缓存目录（EPUB 等格式解包出来的图片）。
  static String get assetsDir =>
      Platform.isAndroid ? '$appData/assets' : '$appData\\assets';

  /// 阅读历史统计：每本书累计时长、次数、最近阅读，以及每日时长。
  static String get readingStatsFile => Platform.isAndroid
      ? '$appData/reading_stats.json'
      : '$appData\\reading_stats.json';

  static Future<void> ensureDirs() async {
    if (Platform.isAndroid && _androidRoot == null) {
      final root = await _androidPaths.invokeMethod<String>('appDataDirectory');
      if (root == null || root.isEmpty) {
        throw StateError('Android did not provide an app data directory');
      }
      _androidRoot = root;
    }

    for (final d in [appData, booksDir, coversDir, assetsDir]) {
      final dir = Directory(d);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
    }
  }
}
