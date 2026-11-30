import 'dart:convert';
import 'dart:io';

import '../models/book.dart';
import 'shelf_service.dart';

/// index.json 里的一条书目记录：Book 的全部字段 + 云端字段 + 删除墓碑。
class IndexEntry {
  final Map<String, dynamic> json;
  const IndexEntry(this.json);

  factory IndexEntry.fromBook(Book book, {bool deleted = false}) {
    final map = book.toJson();
    map['deleted'] = deleted;
    return IndexEntry(map);
  }

  bool get deleted => json['deleted'] == true;
  String get driveItemId => json['driveItemId'] as String? ?? '';
  String get title => json['title'] as String? ?? '';
  int get fileSize => (json['fileSize'] as num?)?.toInt() ?? -1;
  String get remoteName => json['remoteName'] as String? ?? '';
  DateTime get updatedAt =>
      DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0);

  /// 读到哪里的时间；老索引没有这个字段时退回整体更新时间。
  DateTime get progressUpdatedAt =>
      DateTime.tryParse(json['progressUpdatedAt'] as String? ?? '') ??
      updatedAt;

  /// 跨设备身份：优先 driveItemId；没有云端 ID 时退化为「书名+大小」。
  String get key => driveItemId.isNotEmpty
      ? driveItemId
      : 't:${title.toLowerCase()}|$fileSize';

  Map<String, dynamic> toJson() => json;
}

/// 存放在坚果云同步目录里的书架索引。
class DriveIndex {
  int version;
  DateTime updatedAt;
  String updatedBy;
  List<IndexEntry> entries;
  List<Map<String, dynamic>> shelves;

  DriveIndex({
    this.version = 1,
    DateTime? updatedAt,
    this.updatedBy = '',
    List<IndexEntry>? entries,
    List<Map<String, dynamic>>? shelves,
  }) : updatedAt = updatedAt ?? DateTime.now(),
       entries = entries ?? [],
       shelves = shelves ?? [];

  static DriveIndex? tryParse(String text) {
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      final rawEntries = json['books'];
      final rawShelves = json['shelves'];
      return DriveIndex(
        version: (json['version'] as num?)?.toInt() ?? 1,
        updatedAt:
            DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
            DateTime.now(),
        updatedBy: json['updatedBy'] as String? ?? '',
        entries: rawEntries is List
            ? rawEntries
                  .whereType<Map<String, dynamic>>()
                  .map(IndexEntry.new)
                  .toList()
            : [],
        shelves: rawShelves is List
            ? rawShelves.whereType<Map<String, dynamic>>().toList()
            : [],
      );
    } catch (_) {
      return null;
    }
  }

  String encode() {
    return const JsonEncoder.withIndent('  ').convert({
      'version': version,
      'updatedAt': updatedAt.toIso8601String(),
      'updatedBy': updatedBy,
      'books': entries.map((e) => e.toJson()).toList(),
      'shelves': shelves,
    });
  }
}

String bookKey(Book book) => book.driveItemId.isNotEmpty
    ? book.driveItemId
    : 't:${book.title.toLowerCase()}|${book.fileSize}';

/// 合并结果：远端索引应用到本地书库时需要做的改动。
class MergeOutcome {
  final List<Book> adopted = [];
  final List<Book> updated = [];
  final List<String> removedIds = [];
  final List<Shelf> newShelves = [];

  bool get changed =>
      adopted.isNotEmpty ||
      updated.isNotEmpty ||
      removedIds.isNotEmpty ||
      newShelves.isNotEmpty;
}

/// 把云端条目里的「读到哪里」写进本地书（章节 / 章内字符偏移 / 百分比）。
void applyProgressFromEntry(Book book, IndexEntry entry) {
  book
    ..lastChapter =
        (entry.json['lastChapter'] as num?)?.toInt() ?? book.lastChapter
    ..lastCharOffset =
        (entry.json['lastCharOffset'] as num?)?.toInt() ?? book.lastCharOffset
    ..progress = (entry.json['progress'] as num?)?.toDouble() ?? book.progress
    ..progressUpdatedAt = entry.progressUpdatedAt
    ..lastOpenedAt =
        DateTime.tryParse(entry.json['lastOpenedAt'] as String? ?? '') ??
        book.lastOpenedAt;
}

/// 把云端索引合并进本地书库（按 updatedAt 新者胜，墓碑传播删除）。
///
/// - 云端有、本地没有：领养为云端书目（文件按需下载，不立刻拉全文）。
/// - 两边都有：远端更新则覆盖进度 / 收藏 / 书架等字段，保留本地文件路径。
/// - 云端墓碑比本地新：移除本地记录。
/// - 本地有、云端没有：保留，等待上传后写进索引。
MergeOutcome mergeRemoteIntoLocal({
  required List<Book> localBooks,
  required List<Shelf> localShelves,
  required DriveIndex remote,
  required String booksDir,
}) {
  final outcome = MergeOutcome();
  final localByKey = <String, Book>{};
  for (final book in localBooks) {
    localByKey.putIfAbsent(bookKey(book), () => book);
  }

  for (final entry in remote.entries) {
    final local = localByKey[entry.key];
    if (entry.deleted) {
      if (local != null && !local.updatedAt.isAfter(entry.updatedAt)) {
        outcome.removedIds.add(local.id);
      }
      continue;
    }
    if (local == null) {
      final book = Book.fromJson(entry.json);
      final name = entry.remoteName.isNotEmpty
          ? entry.remoteName
          : (book.filePath.replaceAll('\\', '/').split('/').last);
      book.filePath = '$booksDir${Platform.pathSeparator}$name';
      book.coverPath = '';
      book.cloudMissing = false;
      outcome.adopted.add(book);
      continue;
    }
    final remoteProgressNewer = entry.progressUpdatedAt.isAfter(
      local.progressUpdatedAt,
    );
    var changed = false;
    if (entry.updatedAt.isAfter(local.updatedAt)) {
      local
        ..title = entry.title.isEmpty ? local.title : entry.title
        ..author = entry.json['author'] as String? ?? local.author
        ..favorite = entry.json['favorite'] == true
        ..trashed = entry.json['trashed'] == true
        ..inShelf = entry.json['inShelf'] == true
        ..shelfId = entry.json['shelfId'] as String? ?? local.shelfId
        ..driveItemId = entry.driveItemId
        ..driveETag = entry.json['driveETag'] as String? ?? local.driveETag
        ..coverDriveItemId =
            entry.json['coverDriveItemId'] as String? ?? local.coverDriveItemId
        ..remoteName = entry.remoteName
        ..cloudMissing = entry.json['cloudMissing'] == true
        ..updatedAt = entry.updatedAt;
      changed = true;
    } else if (local.driveItemId.isEmpty && entry.driveItemId.isNotEmpty) {
      // 本地是同一本书的旧记录（没有云端 ID），补上云端身份。
      local
        ..driveItemId = entry.driveItemId
        ..driveETag = entry.json['driveETag'] as String? ?? ''
        ..coverDriveItemId =
            entry.json['coverDriveItemId'] as String? ?? local.coverDriveItemId
        ..remoteName = entry.remoteName;
      changed = true;
    }

    // 阅读位置单独按时间比较：另一台设备读得更晚就采纳它的章节与字符位置，
    // 哪怕本地刚改过收藏、书架这类字段，也不会把新进度盖掉。
    if (remoteProgressNewer) {
      applyProgressFromEntry(local, entry);
      changed = true;
    }
    if (changed) outcome.updated.add(local);
  }

  final shelfIds = localShelves.map((s) => s.id).toSet();
  for (final raw in remote.shelves) {
    final shelf = Shelf.fromJson(raw);
    if (shelf.id.isEmpty || shelfIds.contains(shelf.id)) continue;
    shelfIds.add(shelf.id);
    outcome.newShelves.add(shelf);
  }
  return outcome;
}

/// 用本地书库生成要上传的索引；上一版云端里已被本地删除的书生成墓碑。
DriveIndex buildLocalIndex({
  required List<Book> books,
  required List<Shelf> shelves,
  required String deviceId,
  required Set<String> previousRemoteKeys,
  required List<IndexEntry> previousTombstones,
  Set<String> extraDeletedKeys = const {},
}) {
  final entries = <IndexEntry>[];
  final localKeys = <String>{};
  for (final book in books) {
    entries.add(IndexEntry.fromBook(book));
    localKeys.add(bookKey(book));
  }
  final tombstones = <IndexEntry>[];
  final now = DateTime.now();
  for (final key in previousRemoteKeys) {
    if (localKeys.contains(key)) continue;
    tombstones.add(
      IndexEntry({
        'deleted': true,
        'driveItemId': key.startsWith('t:') ? '' : key,
        'title': key.startsWith('t:') ? key.substring(2).split('|').first : '',
        'fileSize': key.startsWith('t:')
            ? int.tryParse(key.split('|').last) ?? -1
            : -1,
        'updatedAt': now.toIso8601String(),
      }),
    );
  }
  // 本机明确删过的书：即使这次没成功拉到云端索引，也必须写墓碑，
  // 否则下一次同步会把旧书重新领养回回收站。
  for (final key in extraDeletedKeys) {
    if (key.isEmpty || localKeys.contains(key)) continue;
    if (tombstones.any((t) => t.key == key)) continue;
    tombstones.add(
      IndexEntry({
        'deleted': true,
        'driveItemId': key,
        'title': '',
        'fileSize': -1,
        'updatedAt': now.toIso8601String(),
      }),
    );
  }
  for (final old in previousTombstones) {
    if (localKeys.contains(old.key)) continue;
    if (tombstones.any((t) => t.key == old.key)) continue;
    tombstones.add(old);
  }
  // 墓碑只保留最近 500 条，避免索引无限膨胀。
  tombstones.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  entries.addAll(tombstones.take(500));
  return DriveIndex(
    updatedAt: now,
    updatedBy: deviceId,
    entries: entries,
    shelves: shelves.map((s) => s.toJson()).toList(),
  );
}
