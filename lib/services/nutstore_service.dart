import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/book.dart';
import 'app_paths.dart';
import 'app_settings.dart';
import 'book_parser.dart';
import 'chapter_parser.dart';
import 'cloud_account_service.dart';
import 'cover_service.dart';
import 'library_service.dart';
import 'one_drive_index.dart';
import 'shelf_service.dart';
import 'webdav_client.dart';

/// 云端安全的文件名：去掉路径分隔与保留字符，限制长度。
String sanitizeRemoteName(String name) {
  var value = name.replaceAll('\\', '/').split('/').last.trim();
  value = value.replaceAll(RegExp(r'[<>:"|?*\x00-\x1F]'), '_');
  value = value.replaceAll(RegExp(r'^(\.+)'), '_');
  if (value.length > 160) {
    final dot = value.lastIndexOf('.');
    final ext = dot > 0 && value.length - dot <= 8 ? value.substring(dot) : '';
    value = value.substring(0, 160 - ext.length) + ext;
  }
  return value.isEmpty ? 'untitled' : value;
}

/// 云端导入列表里的一本书。
class DriveFile {
  const DriveFile({
    required this.id,
    required this.name,
    required this.size,
    required this.modified,
  });

  /// 相对同步根的路径，例如 `books/青崖记.txt`。
  final String id;
  final String name;
  final int size;
  final DateTime modified;
}

/// 坚果云网盘挂载（WebDAV，无服务器）。
///
/// 目录结构（默认挂在坚果云根目录下）：
/// ```
/// Wisebook/
///   index.json     书架索引：书目、封面引用、云端路径、etag、更新时间、墓碑
///   books/         书籍正文，一文件一本，文件名即书名
///   covers/        封面图，与书籍同名
/// ```
/// 同步流程与原来一致：启动拉索引合并 → 校验云端文件 → 上传本地新增 →
/// 写回索引；本地增删、阅读进度先落本地，再防抖推回。
class NutstoreService extends ChangeNotifier {
  NutstoreService._();
  static final NutstoreService instance = NutstoreService._();

  static const String defaultRoot = 'Wisebook';
  static const String booksFolder = 'books';
  static const String coversFolder = 'covers';
  static const String indexFileName = 'index.json';

  String _email = '';
  String _password = '';
  String _root = defaultRoot;
  WebDavClient? _client;
  String _deviceId = '';
  String _indexETag = '';
  bool _verified = false;
  String _ownerAccountId = '';
  bool _loaded = false;
  bool _syncing = false;
  bool _pushing = false;
  bool _dirtyDuringSync = false;
  bool _structureReady = false;
  bool _autoConnectAllowed = true;
  String? _lastError;
  DateTime? _blockedUntil;
  DateTime? _lastSyncAt;
  Timer? _debounce;
  DateTime? _firstDirty;
  Set<String> _remoteKeys = {};
  List<IndexEntry> _tombstones = [];
  List<Map<String, String>> _pendingDeletes = [];

  bool get connected => _verified && _email.isNotEmpty && _password.isNotEmpty;
  bool get available => connected;
  bool get loaded => _loaded;
  bool get syncing => _syncing || _pushing;
  bool get needsRelogin => false;
  String? get lastError => _lastError;
  DateTime? get lastSyncAt => _lastSyncAt;
  String get accountLabel => _email;

  /// 本机是否存着坚果云账号/应用密码（不一定已通过服务器校验）。
  bool get hasCredentials => _email.trim().isNotEmpty && _password.isNotEmpty;

  /// 用户手动「断开连接」后为 false，避免会员账号自动又把它连回来。
  bool get autoConnectAllowed => _autoConnectAllowed;

  /// 坚果云 503 限流冷却中。
  bool get temporarilyBlocked => _coolingDown;

  bool get _coolingDown =>
      _blockedUntil != null && DateTime.now().isBefore(_blockedUntil!);

  void _markBlocked() {
    _blockedUntil = DateTime.now().add(const Duration(minutes: 10));
    _lastError = '坚果云暂时限制了请求频率，请过几分钟再同步';
  }

  /// 当前保存的坚果云凭据（仅供账号同步服务读写，不对外展示）。
  String get credentialEmail => _email;
  String get credentialPassword => _password;

  /// 这份凭据属于哪个 Wisebook 账号；空表示还没绑定过。
  String get ownerAccountId => _ownerAccountId;
  String get displayPath => '/$_root';
  String get remoteRootPath => connected ? '/$_root' : '';

  String get _booksPath => '$_root/$booksFolder';
  String get _coversPath => '$_root/$coversFolder';
  String get _indexPath => '$_root/$indexFileName';

  WebDavClient? get _dav => _client;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = File(AppPaths.nutstoreFile);
      if (await file.exists()) {
        final json =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        _email = json['email'] as String? ?? '';
        _password = json['password'] as String? ?? '';
        _root = _normalise(json['root'] as String? ?? defaultRoot);
        _deviceId = json['deviceId'] as String? ?? '';
        _indexETag = json['indexEtag'] as String? ?? '';
        _verified = json['verified'] == true;
        _structureReady = json['structureReady'] == true;
        _autoConnectAllowed = json['autoConnect'] != false;
        _ownerAccountId = json['ownerAccountId'] as String? ?? '';
        final pending = json['pendingDeletes'];
        if (pending is List) {
          _pendingDeletes = pending
              .whereType<Map>()
              .map(
                (row) => {
                  for (final entry in row.entries)
                    if (entry.value is String)
                      '${entry.key}': entry.value as String,
                },
              )
              .where((row) => (row['path'] ?? '').isNotEmpty)
              .toList();
        }
        if (_email.isNotEmpty && _password.isNotEmpty) {
          _client = WebDavClient(username: _email, password: _password);
        }
      }
    } catch (_) {}
    if (_deviceId.isEmpty) {
      _deviceId = Random.secure()
          .nextInt(0x7fffffff)
          .toRadixString(16)
          .padLeft(8, '0');
    }
    notifyListeners();
  }

  /// 用坚果云的邮箱与应用密码连接，并在云端建好 Wisebook/books/covers。
  /// 返回 null 表示成功，否则是可直接展示的错误。
  Future<String?> connect({
    required String email,
    required String password,
  }) async {
    if (!await _checkCloudAccess()) return _lastError;
    final trimmedEmail = email.trim();
    final trimmedPassword = password.trim();
    if (trimmedEmail.isEmpty || trimmedPassword.isEmpty) {
      return '请填写坚果云账号与应用密码';
    }
    final dav = WebDavClient(username: trimmedEmail, password: trimmedPassword);
    final target = _normalise(defaultRoot);
    final changedAccount = trimmedEmail != _email;
    if (changedAccount) {
      // 换了一个坚果云账号，旧账号待删除的文件不能再动。
      _pendingDeletes.clear();
      _indexETag = '';
      _remoteKeys = {};
      _tombstones = [];
    }
    // 先把凭据保存在本机：即使坚果云正在限流，也不用用户重新输入。
    _email = trimmedEmail;
    _password = trimmedPassword;
    _root = target;
    _client = dav;
    _verified = false;
    _structureReady = false;
    _autoConnectAllowed = true;
    _lastError = null;
    await _saveConfig();
    notifyListeners();

    if (_coolingDown) {
      _lastError = '坚果云暂时限制了请求频率，App 会自动重连';
      notifyListeners();
      return _lastError;
    }

    try {
      await dav.ensureDir(target);
      await dav.ensureDir('$target/$booksFolder');
      await dav.ensureDir('$target/$coversFolder');
      if (await dav.stat(target) == null) {
        _lastError = '无法访问 /$target，请检查账号或目录名';
        await _saveConfig();
        notifyListeners();
        return _lastError;
      }
    } on WebDavException catch (e) {
      if (e.unauthorised) {
        _lastError = '坚果云拒绝了登录：请确认账号是邮箱，密码是「应用密码」而不是登录密码';
      } else {
        if (e.blocked) _markBlocked();
        _lastError = e.blocked
            ? '坚果云暂时限制了请求频率，请过几分钟再自动重连'
            : '连接坚果云失败：${e.message}';
      }
      await _saveConfig();
      notifyListeners();
      return _lastError;
    } catch (e) {
      _lastError = '连接坚果云失败：$e';
      await _saveConfig();
      notifyListeners();
      return _lastError;
    }
    _verified = true;
    _structureReady = true;
    _indexETag = '';
    _remoteKeys = {};
    _tombstones = [];
    _blockedUntil = null;
    _lastError = null;
    await _saveConfig();
    notifyListeners();
    return null;
  }

  Future<void> signOut() => unmount();

  /// 手动断开：清掉本机凭据并记住「不要再自动连」。云端文件不动。
  Future<void> unmount({bool manual = true}) async {
    _debounce?.cancel();
    _email = '';
    _password = '';
    _client = null;
    _verified = false;
    _structureReady = false;
    _indexETag = '';
    _remoteKeys = {};
    _tombstones = [];
    _lastError = null;
    _blockedUntil = null;
    _lastSyncAt = null;
    _root = defaultRoot;
    if (manual) _autoConnectAllowed = false;
    await _saveConfig();
    notifyListeners();
  }

  /// 一次完整同步：拉索引 → 合并 → 校验云端文件 → 上传本地新增 → 推索引。
  Future<void> syncNow() async {
    if (!connected || _syncing) return;
    if (_coolingDown) {
      _lastError = '坚果云暂时限制了请求频率，请过几分钟再同步';
      notifyListeners();
      return;
    }
    if (!await _checkCloudAccess()) return;
    _syncing = true;
    _lastError = null;
    notifyListeners();
    try {
      await _ensureStructure();
      final remote = await _pullIndex();
      if (remote != null) {
        await _applyMerge(remote);
      } else {
        await _recoverFromCloudFiles();
      }
      await _verifyCloudBooks();
      await uploadBooks();
      await _pushIndex();
      await _flushPendingDeletes();
      _lastSyncAt = DateTime.now();
      _blockedUntil = null;
      _lastError = null;
    } on WebDavException catch (e) {
      if (e.blocked) {
        _markBlocked();
      } else {
        _lastError = e.unauthorised
            ? '坚果云登录已失效，请重新填写应用密码'
            : '坚果云同步失败：${e.message}';
      }
      if (e.unauthorised) _verified = false;
    } catch (e) {
      _lastError = '坚果云同步失败：$e';
    } finally {
      _syncing = false;
      notifyListeners();
      if (_dirtyDuringSync) {
        _dirtyDuringSync = false;
        markDirty();
      }
    }
  }

  Future<void> _ensureStructure() async {
    final dav = _dav;
    if (dav == null) return;
    if (_structureReady) return;
    await dav.ensureDir(_root);
    await dav.ensureDir(_booksPath);
    await dav.ensureDir(_coversPath);
    _structureReady = true;
  }

  Future<DriveIndex?> _pullIndex() async {
    final dav = _dav!;
    final entry = await dav.stat(_indexPath);
    if (entry == null) {
      _indexETag = '';
      _remoteKeys = {};
      _tombstones = [];
      return null;
    }
    _indexETag = entry.etag;
    final bytes = await dav.getBytes(_indexPath);
    final index = DriveIndex.tryParse(utf8.decode(bytes));
    if (index == null) {
      _lastError = '云端 index.json 已损坏，本次以本地书库重建';
      _remoteKeys = {};
      _tombstones = [];
      return null;
    }
    _remoteKeys = index.entries
        .where((e) => !e.deleted)
        .map((e) => e.key)
        .toSet();
    _tombstones = index.entries.where((e) => e.deleted).toList();
    return index;
  }

  Future<void> _applyMerge(DriveIndex remote) async {
    final lib = LibraryService.instance;
    final pending = _pendingDeletes
        .map((row) => row['path'] ?? '')
        .where((path) => path.isNotEmpty)
        .toSet();
    if (pending.isNotEmpty) {
      // 刚永久删除、还没写进云端索引的书，不能被这次拉取又领养回来。
      remote.entries.removeWhere(
        (entry) => !entry.deleted && pending.contains(entry.key),
      );
    }
    final outcome = mergeRemoteIntoLocal(
      localBooks: lib.books,
      localShelves: ShelfService.instance.shelves,
      remote: remote,
      booksDir: AppPaths.booksDir,
    );
    if (!outcome.changed) return;
    lib.books.removeWhere((b) => outcome.removedIds.contains(b.id));
    lib.books.addAll(outcome.adopted);
    if (outcome.newShelves.isNotEmpty) {
      ShelfService.instance.shelves.addAll(outcome.newShelves);
      await ShelfService.instance.save();
    }
    await lib.save();
    lib.refresh();
  }

  /// 索引缺失时的兜底：把云端 books 目录里本地没有的书领养进书架。
  Future<void> _recoverFromCloudFiles() async {
    final lib = LibraryService.instance;
    final rows = await _dav!.list(_booksPath);
    var changed = false;
    final now = DateTime.now();
    for (final row in rows) {
      if (row.folder) continue;
      final name = row.name.trim();
      if (name.isEmpty || !isSupportedBookFile(name)) continue;
      if (_pendingDeletes.any((pending) => pending['path'] == row.path)) {
        continue;
      }
      if (lib.books.any((b) => b.driveItemId == row.path)) continue;
      if (lib.books.any(
        (b) => _baseName(b.filePath).toLowerCase() == name.toLowerCase(),
      )) {
        continue;
      }
      lib.books.add(
        Book(
          id: 'cloud-${row.path.hashCode.toUnsigned(32).toRadixString(16)}',
          title: _baseWithoutExtension(name),
          author: '佚名',
          filePath: _join(AppPaths.booksDir, name),
          charCount: 0,
          chapterCount: 0,
          addedAt: now,
          lastOpenedAt: now,
          fileSize: row.size,
          format: _extension(name).replaceAll('.', ''),
          driveItemId: row.path,
          driveETag: row.etag,
          remoteName: name,
          updatedAt: now,
        ),
      );
      changed = true;
    }
    if (changed) {
      await lib.save();
      lib.refresh();
    }
  }

  /// 核对云端 books 目录，被删掉的书记成「文件缺失」。
  Future<void> _verifyCloudBooks() async {
    final lib = LibraryService.instance;
    final cloudBooks = lib.books
        .where((b) => b.driveItemId.isNotEmpty)
        .toList();
    if (cloudBooks.isEmpty) return;
    final rows = await _dav!.list(_booksPath);
    final byPath = <String, DavEntry>{
      for (final row in rows)
        if (!row.folder) row.path: row,
    };
    var changed = false;
    for (final book in cloudBooks) {
      final entry = byPath[book.driveItemId];
      final missing = entry == null;
      final etag = entry?.etag ?? book.driveETag;
      if (book.cloudMissing != missing || book.driveETag != etag) {
        book.cloudMissing = missing;
        book.driveETag = etag;
        changed = true;
      }
    }
    if (changed) {
      await lib.save();
      lib.refresh();
    }
  }

  /// 上传本地还没有云端路径的书与封面，返回上传数量。
  Future<int> uploadBooks() async {
    if (!connected || !await _checkCloudAccess()) return 0;
    _dropPendingForLiveBooks();
    final dav = _dav!;
    await _ensureStructure();
    final lib = LibraryService.instance;
    var count = 0;
    for (final book in lib.books) {
      if (book.driveItemId.isNotEmpty) continue;
      final file = File(book.filePath);
      if (!await file.exists()) continue;
      final name = sanitizeRemoteName(
        book.remoteName.isNotEmpty ? book.remoteName : _baseName(book.filePath),
      );
      try {
        final entry = await dav.putFile('$_booksPath/$name', file);
        book
          ..driveItemId = entry.path
          ..driveETag = entry.etag
          ..remoteName = name
          ..fileSize = await file.length()
          ..cloudMissing = false
          ..updatedAt = DateTime.now();
        _cancelPendingDelete(entry.path);
        count++;
      } on WebDavException catch (e) {
        _lastError = '上传《${book.title}》失败：${e.message}';
      }
    }
    count += await _uploadCovers();
    if (count > 0) {
      await lib.save();
      lib.refresh();
    }
    return count;
  }

  Future<int> _uploadCovers() async {
    final dav = _dav;
    if (dav == null) return 0;
    final lib = LibraryService.instance;
    var count = 0;
    for (final book in lib.books) {
      if (book.coverDriveItemId.isNotEmpty || book.driveItemId.isEmpty) {
        continue;
      }
      final source = await _coverSource(book);
      if (source == null) continue;
      final base = _baseWithoutExtension(
        book.remoteName.isNotEmpty ? book.remoteName : book.filePath,
      );
      final ext = _extension(source.path);
      final name = sanitizeRemoteName('$base${ext.isEmpty ? '.jpg' : ext}');
      try {
        final entry = await dav.putFile('$_coversPath/$name', source);
        book.coverDriveItemId = entry.path;
        _cancelPendingDelete(entry.path);
        count++;
      } catch (_) {}
    }
    return count;
  }

  Future<File?> _coverSource(Book book) async {
    if (book.coverPath.isNotEmpty) {
      final cached = File(book.coverPath);
      if (await cached.exists()) return cached;
    }
    final base = _baseWithoutExtension(book.filePath);
    for (final ext in ['.jpg', '.jpeg', '.png', '.webp']) {
      final sidecar = File(_join(AppPaths.booksDir, '$base$ext'));
      if (await sidecar.exists()) return sidecar;
    }
    return null;
  }

  /// 本地永久删除一本书时调用：记下云端文件路径，等下次同步真正删除。
  Future<void> noteDeleted(Book book) async {
    if (book.driveItemId.isEmpty) return;
    _pendingDeletes.removeWhere((row) => row['path'] == book.driveItemId);
    _pendingDeletes.add({
      'path': book.driveItemId,
      'title': book.title,
      if (book.coverDriveItemId.isNotEmpty) 'cover': book.coverDriveItemId,
    });
    await _saveConfig();
    markDirty();
  }

  /// 书又回到书库（重新导入或从回收站恢复）时，撤销对应的云端删除。
  void _dropPendingForLiveBooks() {
    final live = LibraryService.instance.books
        .where((book) => !book.trashed)
        .map((book) => book.driveItemId)
        .where((id) => id.isNotEmpty)
        .toSet();
    _pendingDeletes.removeWhere((row) => live.contains(row['path']));
  }

  void _cancelPendingDelete(String path) {
    _pendingDeletes.removeWhere(
      (row) => row['path'] == path || row['cover'] == path,
    );
  }

  /// 索引墓碑写成功后，再删云端正文文件，避免索引先丢、文件删一半。
  Future<void> _flushPendingDeletes() async {
    final dav = _dav;
    if (dav == null || _pendingDeletes.isEmpty) return;
    _dropPendingForLiveBooks();
    final remain = <Map<String, String>>[];
    var changed = false;
    for (final row in _pendingDeletes) {
      final path = row['path'] ?? '';
      final cover = row['cover'] ?? '';
      final title = row['title'] ?? path;
      try {
        await dav.delete(path);
        if (cover.isNotEmpty) await dav.delete(cover);
        changed = true;
      } on WebDavException catch (e) {
        if (e.notFound) {
          changed = true;
          continue;
        }
        remain.add(row);
        _lastError = '云端删除《$title》失败：${e.message}';
      } catch (_) {
        remain.add(row);
      }
    }
    _pendingDeletes = remain;
    if (changed) await _saveConfig();
  }

  /// 把本地索引写回云端 index.json；If-Match 冲突时重新合并再推。
  Future<void> _pushIndex() async {
    final dav = _dav!;
    final lib = LibraryService.instance;
    for (var attempt = 0; attempt < 3; attempt++) {
      final index = buildLocalIndex(
        books: lib.books,
        shelves: ShelfService.instance.shelves,
        deviceId: _deviceId,
        previousRemoteKeys: _remoteKeys,
        previousTombstones: _tombstones,
        extraDeletedKeys: _pendingDeletes
            .map((row) => row['path'] ?? '')
            .where((path) => path.isNotEmpty)
            .toSet(),
      );
      try {
        final entry = await dav.putBytes(
          _indexPath,
          utf8.encode(index.encode()),
          ifMatch: attempt == 2 ? null : _indexETag,
        );
        _indexETag = entry.etag;
        _remoteKeys = index.entries
            .where((e) => !e.deleted)
            .map((e) => e.key)
            .toSet();
        _tombstones = index.entries.where((e) => e.deleted).toList();
        await _saveConfig();
        return;
      } on WebDavException catch (e) {
        if (!e.conflict || attempt == 2) rethrow;
        final remote = await _pullIndex();
        if (remote != null) await _applyMerge(remote);
      }
    }
  }

  /// 本地书库有任何保存动作时调用：防抖把索引与新增书籍推上云端。
  void markDirty() {
    if (!connected) return;
    if (CloudAccountService.instance.cloudBlockReason != null) return;
    if (!AppSettings.instance.autoSync) return;
    if (_syncing || _pushing) {
      _dirtyDuringSync = true;
      return;
    }
    final now = DateTime.now();
    _firstDirty ??= now;
    _debounce?.cancel();
    if (now.difference(_firstDirty!) > const Duration(seconds: 45)) {
      unawaited(_backgroundPush());
      return;
    }
    _debounce = Timer(const Duration(seconds: 4), () {
      unawaited(_backgroundPush());
    });
  }

  /// 立即把本地索引推上云端，不等 4 秒防抖（离开阅读页 / 切后台时用），
  /// 让另一台设备的「继续阅读」尽快看到最新位置。
  Future<void> pushNow() async {
    if (!connected || !AppSettings.instance.autoSync) return;
    if (!await _checkCloudAccess()) return;
    if (_pushing || _syncing) {
      _dirtyDuringSync = true;
      return;
    }
    _debounce?.cancel();
    _firstDirty = null;
    await _backgroundPush();
  }

  Future<void> _backgroundPush() async {
    if (!connected || _syncing || _pushing) return;
    if (_coolingDown) return;
    if (!await _checkCloudAccess()) return;
    _pushing = true;
    _firstDirty = null;
    notifyListeners();
    try {
      await _ensureStructure();
      await uploadBooks();
      await _pushIndex();
      await _flushPendingDeletes();
      _lastSyncAt = DateTime.now();
      _blockedUntil = null;
      _lastError = null;
    } on WebDavException catch (e) {
      if (e.blocked) {
        _markBlocked();
      } else {
        _lastError = '写回坚果云索引失败：${e.message}';
      }
      if (e.unauthorised) _verified = false;
    } catch (e) {
      _lastError = '写回坚果云索引失败：$e';
    } finally {
      _pushing = false;
      notifyListeners();
    }
  }

  /// 打开书之前确保本地有文件；云端书按需下载。
  /// 返回 null 表示可以阅读，否则为可展示的错误。
  /// 打开某本书之前先拉一次云端索引：如果另一台设备读得更晚，
  /// 就把章节 / 章内字符位置校正到这本书上（跨设备接着读的关键）。
  Future<void> refreshProgress(Book book) async {
    if (!connected || !AppSettings.instance.autoSync) return;
    if (_coolingDown) return;
    if (!await _checkCloudAccess()) return;
    if (_syncing || _pushing) {
      // 启动后的自动同步可能还没跑完，等它结束再用云端位置覆盖。
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while ((_syncing || _pushing) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      if (_syncing || _pushing) return;
    }
    try {
      final remote = await _pullIndex();
      if (remote == null) return;
      IndexEntry? entry;
      for (final item in remote.entries) {
        if (item.key == bookKey(book)) {
          entry = item;
          break;
        }
      }
      if (entry == null || entry.deleted) return;
      if (!entry.progressUpdatedAt.isAfter(book.progressUpdatedAt)) return;
      book
        ..lastChapter =
            (entry.json['lastChapter'] as num?)?.toInt() ?? book.lastChapter
        ..lastCharOffset =
            (entry.json['lastCharOffset'] as num?)?.toInt() ??
            book.lastCharOffset
        ..progress =
            (entry.json['progress'] as num?)?.toDouble() ?? book.progress
        ..progressUpdatedAt = entry.progressUpdatedAt;
      await LibraryService.instance.save();
      LibraryService.instance.refresh();
    } catch (_) {
      // 离线或网络异常时按本地位置打开，不影响阅读。
    }
  }

  Future<String?> prepareForReading(Book book) async {
    if (await File(book.filePath).exists()) return null;
    if (book.driveItemId.isEmpty) {
      return '本地文件不存在，这本书也没有云端备份';
    }
    if (!await _checkCloudAccess()) return _lastError;
    if (!connected) return '本地文件不存在，请先在设置里连接坚果云';
    try {
      final name = sanitizeRemoteName(
        book.remoteName.isNotEmpty ? book.remoteName : _baseName(book.filePath),
      );
      final target = File(_join(AppPaths.booksDir, name));
      await _dav!.download(book.driveItemId, target);
      book.filePath = target.path;
      book.cloudMissing = false;
      book.remoteName = name;
      final parsed = await parseBookFile(target.path);
      if (parsed != null && parsed.chapters.isNotEmpty) {
        book
          ..title = parsed.title
          ..author = parsed.author
          ..charCount = parsed.charCount
          ..chapterCount = parsed.chapters.length
          ..fileSize = await target.length()
          ..parserVersion = kParserVersion
          ..format = _extension(target.path).replaceAll('.', '');
      }
      if (book.coverDriveItemId.isNotEmpty && book.coverPath.isEmpty) {
        await _downloadCover(book);
      }
      await LibraryService.instance.save();
      LibraryService.instance.refresh();
      unawaited(CoverService.instance.ensureCovers());
      return null;
    } on WebDavException catch (e) {
      if (e.notFound) {
        book.cloudMissing = true;
        await LibraryService.instance.save();
        LibraryService.instance.refresh();
        notifyListeners();
        return '这本书在坚果云里已被删除（文件缺失）';
      }
      return '从坚果云下载失败：${e.message}';
    } catch (e) {
      return '从坚果云下载失败：$e';
    }
  }

  Future<void> _downloadCover(Book book) async {
    try {
      final base = _baseWithoutExtension(book.filePath);
      final target = File(_join(AppPaths.booksDir, '$base.jpg'));
      await _dav!.download(book.coverDriveItemId, target);
      book.coverPath = target.path;
    } catch (_) {}
  }

  /// 列出云端 books 目录里的书（云端导入用）。
  Future<List<DriveFile>> listFiles() async {
    if (!connected || !await _checkCloudAccess()) return const [];
    await _ensureStructure();
    final rows = await _dav!.list(_booksPath);
    final files = <DriveFile>[];
    for (final row in rows) {
      if (row.folder) continue;
      final name = row.name.trim();
      if (name.isEmpty || !isSupportedBookFile(name)) continue;
      files.add(
        DriveFile(
          id: row.path,
          name: name,
          size: row.size,
          modified: row.modified ?? DateTime.now(),
        ),
      );
    }
    files.sort((a, b) => a.name.compareTo(b.name));
    return files;
  }

  /// 把云端单个文件下载到指定目录（云书库导入用）。
  Future<String?> downloadTo(DriveFile file, String destDir) async {
    if (!connected || !await _checkCloudAccess()) return null;
    final target = File(_join(destDir, sanitizeRemoteName(file.name)));
    try {
      if (await target.exists() &&
          file.size > 0 &&
          await target.length() == file.size) {
        return target.path;
      }
      await _dav!.download(file.id, target);
      return target.path;
    } catch (_) {
      return null;
    }
  }

  Future<int> downloadMissing() async {
    if (!connected || !await _checkCloudAccess()) return 0;
    final lib = LibraryService.instance;
    var count = 0;
    for (final book in lib.books.toList()) {
      if (book.driveItemId.isEmpty || book.cloudMissing) continue;
      if (await File(book.filePath).exists()) continue;
      final error = await prepareForReading(book);
      if (error == null) count++;
    }
    return count;
  }

  String _normalise(String path) {
    var value = path.trim().replaceAll('\\', '/');
    value = value.replaceAll(RegExp(r'^/+|/+$'), '');
    final segments = value
        .split('/')
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    if (segments.isEmpty) return defaultRoot;
    return segments.join('/');
  }

  Future<bool> _checkCloudAccess() async {
    final account = CloudAccountService.instance;
    await account.ensureFresh();
    final block = account.cloudBlockReason;
    if (block == null) return true;
    _lastError = block;
    notifyListeners();
    return false;
  }

  /// 把当前坚果云凭据绑定到某个 Wisebook 账号（用于判断能不能跨账号同步）。
  Future<void> bindOwner(String accountId) async {
    if (_ownerAccountId == accountId) return;
    _ownerAccountId = accountId;
    await _saveConfig();
  }

  Future<void> _saveConfig() async {
    try {
      await AppPaths.ensureDirs();
      await File(AppPaths.nutstoreFile).writeAsString(
        jsonEncode({
          'email': _email,
          'password': _password,
          'root': _root,
          'deviceId': _deviceId,
          'indexEtag': _indexETag,
          'verified': _verified,
          'structureReady': _structureReady,
          'autoConnect': _autoConnectAllowed,
          'ownerAccountId': _ownerAccountId,
          'pendingDeletes': _pendingDeletes,
        }),
      );
    } catch (_) {}
  }

  String _join(String a, String b) {
    if (a.endsWith('/') || a.endsWith('\\')) return '$a$b';
    return '$a${Platform.pathSeparator}$b';
  }

  String _baseName(String path) => path.replaceAll('\\', '/').split('/').last;

  String _baseWithoutExtension(String path) {
    final name = _baseName(path);
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  String _extension(String path) {
    final name = _baseName(path);
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(dot).toLowerCase() : '';
  }
}
