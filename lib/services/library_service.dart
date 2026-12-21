import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../models/book.dart';
import 'app_paths.dart';
import 'book_parser.dart';
import 'chapter_parser.dart';
import 'nutstore_service.dart';
import 'text_codec.dart';

class LibraryService extends ChangeNotifier {
  LibraryService._();

  static final LibraryService instance = LibraryService._();

  final List<Book> books = [];
  final Map<String, List<Chapter>> _chapterCache = {};
  String _account = 'library';
  int _loadGeneration = 0;

  String get account => _account;

  List<Book> get shelfBooks =>
      books.where((b) => b.inShelf).toList()
        ..sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));

  /// 最近阅读：打开过的书按时间倒序
  List<Book> get recentBooks {
    final list =
        books
            .where((b) => b.progress > 0 || b.lastOpenedAt.isAfter(b.addedAt))
            .toList()
          ..sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));
    if (list.isEmpty) {
      final fallback = List<Book>.from(books)
        ..sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));
      return fallback.take(8).toList();
    }
    return list.take(8).toList();
  }

  Future<void> load() async {
    final generation = ++_loadGeneration;
    // 本地书库不再按“本地账户”分叉。登录只由 Supabase 管理，书籍仍保存在
    // 当前设备的唯一书库中，退出会员账号不会把本地书籍藏起来。
    _account = 'library';
    await AppPaths.ensureDirs();
    books.clear();
    _chapterCache.clear();
    final file = File(AppPaths.libraryFile);
    final hadLibraryFile = await file.exists();
    if (hadLibraryFile) {
      try {
        final raw = jsonDecode(await file.readAsString());
        books.addAll(
          (raw as List).map((e) => Book.fromJson(e as Map<String, dynamic>)),
        );
      } catch (_) {}
    } else {
      // 一次性合并旧版“本地账户”里的书库，升级后所有书都在一个书库中。
      final seenIds = <String>{};
      for (final oldAccount in await AppPaths.legacyLocalAccounts()) {
        final legacy = File(AppPaths.libraryFileFor(oldAccount));
        if (!await legacy.exists()) continue;
        try {
          final raw = jsonDecode(await legacy.readAsString());
          if (raw is List) {
            for (final value in raw) {
              if (value is! Map<String, dynamic>) continue;
              final book = Book.fromJson(value);
              final key = book.id.isNotEmpty
                  ? book.id
                  : '${book.filePath.toLowerCase()}|${book.title}';
              if (seenIds.add(key)) books.add(book);
            }
          }
        } catch (_) {}
      }
    }
    // 示例书《青崖记》只在首次安装（既没有 library.json，也没有可迁移的旧书库）时
    // 植入。以前每次 load()（启动、书架刷新）都会检查文件并把书补回来，用户从
    // 回收站永久删除后一重启它又出现，表现就是《青崖记》怎么删都删不掉。
    if (!hadLibraryFile && books.isEmpty) {
      await _ensureSampleBook();
    } else {
      await _discardUnusedSampleCopy();
    }
    _sort();
    if (!hadLibraryFile) await save();
    notifyListeners();

    // Parsing every changed book can take a long time on a phone. Show the
    // library first, then refresh stale entries without blocking app startup.
    unawaited(_refreshStale(generation, List<Book>.from(books)));
  }

  Future<void> reload() => load();

  Future<void> _refreshStale(int generation, List<Book> snapshot) async {
    var dirty = false;
    try {
      for (final book in snapshot) {
        if (generation != _loadGeneration) return;
        final file = File(book.filePath);
        if (!await file.exists()) continue;
        final size = await file.length();
        if (size == book.fileSize && book.parserVersion == kParserVersion) {
          continue;
        }

        final parsed = await parseBookFile(book.filePath);
        if (parsed == null || parsed.chapters.isEmpty) continue;
        if (generation != _loadGeneration || account != _account) return;

        book
          ..title = parsed.title
          ..author = parsed.author
          ..charCount = parsed.charCount
          ..chapterCount = parsed.chapters.length
          ..fileSize = size
          ..parserVersion = kParserVersion
          ..format = await _detectFormat(book.filePath)
          ..scannedPdf = parsed.scannedPdf
          ..pdfPages = parsed.pdfPages
          ..updatedAt = DateTime.now();
        _chapterCache[book.filePath] = parsed.chapters;
        dirty = true;
      }
      if (dirty && generation == _loadGeneration && account == _account) {
        _sort();
        await save();
        notifyListeners();
      }
    } catch (error, stackTrace) {
      debugPrint('后台更新书库索引失败: $error\n$stackTrace');
    }
  }

  void _sort() {
    books.sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));
  }

  /// 内置示例书《青崖记》在书库目录里的固定路径。
  static String get sampleBookPath =>
      '${AppPaths.booksDir}${Platform.pathSeparator}青崖记.txt';

  Future<void> _ensureSampleBook() async {
    final path = sampleBookPath;
    final file = File(path);
    if (!await file.exists()) {
      try {
        final data = await rootBundle.load('assets/sample/qingya.txt');
        await file.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
      } catch (_) {
        return;
      }
    }
    if (!books.any((b) => b.filePath.toLowerCase() == path.toLowerCase())) {
      final book = await importFile(path, quiet: true);
      book?.inShelf = true;
    }
  }

  /// 书库里这份《青崖记.txt》是否就是应用自带的那份示例（按内容比对，
  /// 避免误伤用户自己放进来的同名文件）。
  Future<bool> _isBundledSample(File file) async {
    try {
      final data = await rootBundle.load('assets/sample/qingya.txt');
      final bundled = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final bytes = await file.readAsBytes();
      if (bytes.length != bundled.length) return false;
      for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] != bundled[i]) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 示例书已被删掉（永久删除或被云端墓碑移除）时，把书库目录里残留的
  /// 示例副本也清掉，避免「扫描书库目录」又把它捡回来。
  Future<void> _discardUnusedSampleCopy() async {
    final path = sampleBookPath;
    if (books.any((b) => b.filePath.toLowerCase() == path.toLowerCase())) {
      return;
    }
    final file = File(path);
    if (!await file.exists()) return;
    if (await _isBundledSample(file)) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  Future<int> scanBooksFolder() async {
    final dir = Directory(AppPaths.booksDir);
    if (!await dir.exists()) return 0;
    var added = 0;
    await for (final entity in dir.list(recursive: false)) {
      if (entity is File && isSupportedBookFile(entity.path)) {
        final existed = books.any(
          (b) => b.filePath.toLowerCase() == entity.path.toLowerCase(),
        );
        final book = await importFile(entity.path, quiet: true);
        if (book != null && !existed) added++;
      }
    }
    _sort();
    await save();
    notifyListeners();
    return added;
  }

  /// 格式标签：有些 .md 会以 .txt 落盘（系统只报 text/plain），按内容纠偏。
  Future<String> _detectFormat(String path) async {
    final ext = extensionOf(path);
    if (ext != 'txt') return ext;
    try {
      final text = decodeTextBytes(await File(path).readAsBytes()).text;
      if (looksLikeMarkdown(text)) return 'md';
    } catch (_) {}
    return ext;
  }

  Future<Book?> importFile(String path, {bool quiet = false}) async {
    if (!isSupportedBookFile(path)) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    final parsed = await parseBookFile(path);
    if (parsed == null || parsed.chapters.isEmpty) return null;
    final size = await file.length();

    final existing = books.indexWhere(
      (b) => b.filePath.toLowerCase() == path.toLowerCase(),
    );
    final now = DateTime.now();
    final previous = existing >= 0 ? books[existing] : null;
    final book = Book(
      id: '${path.hashCode.toUnsigned(32).toRadixString(16)}-$size',
      title: parsed.title,
      author: parsed.author,
      filePath: path,
      charCount: parsed.charCount,
      chapterCount: parsed.chapters.length,
      addedAt: existing >= 0 ? books[existing].addedAt : now,
      lastOpenedAt: existing >= 0 ? books[existing].lastOpenedAt : now,
      lastChapter: existing >= 0 ? books[existing].lastChapter : 0,
      lastCharOffset: existing >= 0 ? books[existing].lastCharOffset : 0,
      progress: existing >= 0 ? books[existing].progress : 0,
      fileSize: size,
      parserVersion: kParserVersion,
      inShelf: existing >= 0 ? books[existing].inShelf : false,
      format: await _detectFormat(path),
      favorite: existing >= 0 ? books[existing].favorite : false,
      trashed: existing >= 0 ? books[existing].trashed : false,
      shelfId: existing >= 0 ? books[existing].shelfId : '',
      coverPath: existing >= 0 ? books[existing].coverPath : '',
      scannedPdf: parsed.scannedPdf,
      pdfPages: parsed.pdfPages,
      driveItemId: previous?.driveItemId ?? '',
      driveETag: previous?.driveETag ?? '',
      coverDriveItemId: previous?.coverDriveItemId ?? '',
      remoteName: previous?.remoteName ?? '',
      cloudMissing: previous?.cloudMissing ?? false,
      updatedAt: previous != null && previous.fileSize == size
          ? previous.updatedAt
          : now,
    );
    _chapterCache[path] = parsed.chapters;
    if (existing >= 0) {
      books[existing] = book;
    } else {
      books.add(book);
    }
    if (!quiet) {
      _sort();
      await save();
      notifyListeners();
    }
    return book;
  }

  /// 从系统「打开方式」进来的外部文件：先复制进书库目录，再入库
  Future<Book?> importExternal(String path) async {
    if (!isSupportedBookFile(path)) return null;
    final source = File(path);
    if (!await source.exists()) return null;
    final dir = Directory(AppPaths.booksDir);
    if (!await dir.exists()) await dir.create(recursive: true);

    final normalizedDir = dir.path.toLowerCase();
    final normalizedSource = path.toLowerCase();
    if (normalizedSource.startsWith(
      '$normalizedDir${Platform.pathSeparator}',
    )) {
      return importFile(path);
    }

    final fileName = path.split(RegExp(r'[\\/]')).last;
    var target = File('${dir.path}${Platform.pathSeparator}$fileName');
    var index = 2;
    while (await target.exists()) {
      if (await target.length() == await source.length()) break;
      final dot = fileName.lastIndexOf('.');
      final base = dot > 0 ? fileName.substring(0, dot) : fileName;
      final ext = dot > 0 ? fileName.substring(dot) : '';
      target = File('${dir.path}${Platform.pathSeparator}$base ($index)$ext');
      index++;
    }
    if (!await target.exists()) {
      await source.copy(target.path);
    }
    if (extensionOf(target.path) == 'md') {
      await _copyMarkdownImages(source, target);
    }
    return importFile(target.path);
  }

  /// md 外部导入时把正文里引用的本地图片一并复制进书库目录，
  /// 否则换到书库路径后相对路径全部失效，插图就只剩占位文字。
  Future<void> _copyMarkdownImages(File source, File target) async {
    try {
      final bytes = await source.readAsBytes();
      final text = decodeTextBytes(bytes).text;
      final dir = source.parent.path;
      final targetDir = target.parent.path;
      final matches = RegExp(
        r'!\[[^\]]*\]\(([^)\s]+)',
      ).allMatches(text);
      for (final m in matches) {
        final raw = m.group(1)!;
        if (raw.startsWith('http://') || raw.startsWith('https://')) continue;
        final rel = Uri.decodeFull(raw).replaceAll('\\', '/');
        if (rel.startsWith('/') || (rel.length > 2 && rel[1] == ':')) continue;
        final from = File('$dir${Platform.pathSeparator}$rel');
        if (!await from.exists()) continue;
        final to = File('$targetDir${Platform.pathSeparator}$rel');
        if (await to.exists()) continue;
        final parent = to.parent;
        if (!await parent.exists()) await parent.create(recursive: true);
        await from.copy(to.path);
      }
    } catch (error) {
      debugPrint('复制 md 插图失败: $error');
    }
  }

  Future<List<Chapter>> chaptersFor(Book book) async {
    final cached = _chapterCache[book.filePath];
    if (cached != null) return cached;
    final parsed = await parseBookFile(book.filePath);
    if (parsed == null) return const [];
    _chapterCache[book.filePath] = parsed.chapters;
    return parsed.chapters;
  }

  Future<void> toggleShelf(Book book) async {
    book.inShelf = !book.inShelf;
    book.updatedAt = DateTime.now();
    await save();
    notifyListeners();
  }

  Future<void> toggleFavorite(Book book) async {
    book.favorite = !book.favorite;
    book.updatedAt = DateTime.now();
    await save();
    notifyListeners();
  }

  Future<void> setShelfOf(Book book, String shelfId) async {
    book.shelfId = shelfId;
    book.inShelf = true;
    book.updatedAt = DateTime.now();
    await save();
    notifyListeners();
  }

  Future<void> moveToTrash(Book book) async {
    book.trashed = true;
    book.updatedAt = DateTime.now();
    await save();
    notifyListeners();
  }

  Future<void> restoreFromTrash(Book book) async {
    book.trashed = false;
    book.updatedAt = DateTime.now();
    await save();
    notifyListeners();
  }

  Future<void> purge(Book book) async {
    // 先登记云端待删文件：书一旦从本地索引消失，下一次同步会写墓碑，
    // 但云端正文不会自己消失。
    await NutstoreService.instance.noteDeleted(book);
    books.removeWhere((b) => b.id == book.id);
    _chapterCache.remove(book.filePath);
    // 内置示例书是应用自带的文件，不是用户导入的：永久删除时把书库目录里的
    // 副本也一起清掉，免得「扫描书库目录」又把它捡回来。
    if (book.filePath.toLowerCase() == sampleBookPath.toLowerCase()) {
      try {
        final sample = File(sampleBookPath);
        if (await sample.exists() && await _isBundledSample(sample)) {
          await sample.delete();
        }
      } catch (_) {}
    }
    await save();
    notifyListeners();
  }

  /// 批量导入文件路径，返回成功数量
  Future<int> importFiles(Iterable<String> paths) async {
    var added = 0;
    for (final path in paths) {
      final book = await importFile(path, quiet: true);
      if (book != null) added++;
    }
    _sort();
    await save();
    notifyListeners();
    return added;
  }

  /// 扫描一个文件夹（默认递归子目录），导入其中所有支持的电子书
  Future<int> importDirectory(String dirPath, {bool recursive = true}) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return 0;
    final candidates = <String>[];
    await for (final entity in dir.list(
      recursive: recursive,
      followLinks: false,
    )) {
      if (entity is File && isSupportedBookFile(entity.path)) {
        candidates.add(entity.path);
      }
    }
    return importFiles(candidates);
  }

  /// 清理无效图书：文件已不存在的索引记录直接移除，返回移除数量
  Future<int> cleanupInvalid() async {
    final invalid = <Book>[];
    for (final book in books) {
      if (!await File(book.filePath).exists()) invalid.add(book);
    }
    for (final book in invalid) {
      books.removeWhere((b) => b.id == book.id);
      _chapterCache.remove(book.filePath);
    }
    if (invalid.isNotEmpty) {
      await save();
      notifyListeners();
    }
    return invalid.length;
  }

  /// 清理重复图书：同书名同大小视为重复，保留在架/进度最深/最早加入的一本
  Future<int> cleanupDuplicates() async {
    final groups = <String, List<Book>>{};
    for (final book in books) {
      groups.putIfAbsent('${book.title}|${book.fileSize}', () => []).add(book);
    }
    var removed = 0;
    for (final group in groups.values) {
      if (group.length < 2) continue;
      group.sort((a, b) {
        if (a.inShelf != b.inShelf) return a.inShelf ? -1 : 1;
        if (a.progress != b.progress) return b.progress.compareTo(a.progress);
        return a.addedAt.compareTo(b.addedAt);
      });
      for (final duplicate in group.skip(1)) {
        books.removeWhere((b) => b.id == duplicate.id);
        _chapterCache.remove(duplicate.filePath);
        removed++;
      }
    }
    if (removed > 0) {
      await save();
      notifyListeners();
    }
    return removed;
  }

  Future<void> remove(Book book) async {
    books.removeWhere((b) => b.id == book.id);
    _chapterCache.remove(book.filePath);
    await save();
    notifyListeners();
  }

  Future<void> touchOpened(Book book) async {
    book.lastOpenedAt = DateTime.now();
    _sort();
    await save();
    notifyListeners();
  }

  Future<void> updateProgress(
    Book book, {
    required int chapter,
    required int charOffset,
    required double progress,
  }) async {
    book.lastChapter = chapter;
    book.lastCharOffset = charOffset;
    book.progress = progress.clamp(0.0, 1.0);
    final now = DateTime.now();
    book.progressUpdatedAt = now;
    book.updatedAt = now;
    await save();
  }

  /// 供外部修改 Book 字段后通知界面刷新。
  void refresh() => notifyListeners();

  Future<void> save() async {
    try {
      final file = File(AppPaths.libraryFile);
      final payload = const JsonEncoder.withIndent(
        '  ',
      ).convert(books.map((b) => b.toJson()).toList());
      await file.writeAsString(payload);
    } catch (_) {}
    // 本地索引落盘后，防抖写回坚果云的 index.json（未连接时为空操作）。
    NutstoreService.instance.markDirty();
  }
}
