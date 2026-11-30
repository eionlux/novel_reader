import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/models/book.dart';
import 'package:novel_reader/services/one_drive_index.dart';
import 'package:novel_reader/services/shelf_service.dart';

Book makeBook({
  String id = 'b1',
  String title = '测试书',
  int size = 100,
  String driveItemId = '',
  double progress = 0,
  int lastChapter = 0,
  int lastCharOffset = 0,
  DateTime? updatedAt,
  DateTime? progressUpdatedAt,
  bool trashed = false,
}) {
  final base = DateTime(2026, 1, 1);
  return Book(
    id: id,
    title: title,
    author: '作者',
    filePath: 'C:\\books\\$id.txt',
    charCount: 10,
    chapterCount: 1,
    addedAt: base,
    lastOpenedAt: base,
    fileSize: size,
    progress: progress,
    lastChapter: lastChapter,
    lastCharOffset: lastCharOffset,
    driveItemId: driveItemId,
    trashed: trashed,
    updatedAt: updatedAt ?? base,
    progressUpdatedAt: progressUpdatedAt ?? updatedAt ?? base,
  );
}

IndexEntry remoteEntry(
  Book book, {
  DateTime? updatedAt,
  bool deleted = false,
  String remoteName = 'a.epub',
}) {
  final json = book.toJson();
  json['remoteName'] = remoteName;
  json['deleted'] = deleted;
  if (updatedAt != null) json['updatedAt'] = updatedAt.toIso8601String();
  return IndexEntry(json);
}

void main() {
  final t0 = DateTime(2026, 1, 1);
  final t1 = DateTime(2026, 2, 1);
  final t2 = DateTime(2026, 3, 1);

  group('云端索引合并', () {
    test('云端有本地没有：领养为云端书目，不立刻要求本地文件', () {
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(driveItemId: 'd1', progress: 0.4, updatedAt: t1),
            remoteName: '远端书.epub',
          ),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.adopted.length, 1);
      final adopted = outcome.adopted.first;
      expect(adopted.driveItemId, 'd1');
      expect(adopted.progress, 0.4);
      expect(adopted.filePath.endsWith('远端书.epub'), isTrue);
      expect(adopted.cloudMissing, isFalse);
    });

    test('两边都有：远端更新则覆盖进度，保留本地文件路径', () {
      final local = makeBook(driveItemId: 'd1', progress: 0.2, updatedAt: t1);
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(driveItemId: 'd1', progress: 0.6, updatedAt: t2),
          ),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [local],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.updated, contains(local));
      expect(local.progress, 0.6);
      expect(local.filePath, 'C:\\books\\b1.txt');
    });

    test('两边都有：远端更旧则不覆盖本地进度', () {
      final local = makeBook(driveItemId: 'd1', progress: 0.7, updatedAt: t2);
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(driveItemId: 'd1', progress: 0.1, updatedAt: t0),
          ),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [local],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.changed, isFalse);
      expect(local.progress, 0.7);
    });

    test('云端墓碑比本地新：移除本地记录', () {
      final local = makeBook(driveItemId: 'd1', updatedAt: t1);
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(driveItemId: 'd1', updatedAt: t2),
            deleted: true,
          ),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [local],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.removedIds, ['b1']);
    });

    test('本地比墓碑新：保留本地记录（重新加入优先）', () {
      final local = makeBook(driveItemId: 'd1', updatedAt: t2);
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(driveItemId: 'd1', updatedAt: t1),
            deleted: true,
          ),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [local],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.removedIds, isEmpty);
    });

    test('本地独有的书保留，等待上传', () {
      final local = makeBook(id: 'local-only');
      final outcome = mergeRemoteIntoLocal(
        localBooks: [local],
        localShelves: [],
        remote: DriveIndex(),
        booksDir: 'C:\\books',
      );
      expect(outcome.removedIds, isEmpty);
      expect(outcome.adopted, isEmpty);
    });

    test('书架按 id 合并，不重复', () {
      final localShelf = Shelf(id: 's1', name: '本地书架', createdAt: t0);
      final remote = DriveIndex(
        shelves: [
          Shelf(id: 's1', name: '远端名字', createdAt: t0).toJson(),
          Shelf(id: 's2', name: '云端书架', createdAt: t1).toJson(),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [],
        localShelves: [localShelf],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.newShelves.length, 1);
      expect(outcome.newShelves.first.id, 's2');
    });
  });

  group('索引序列化与墓碑', () {
    test('encode / tryParse 往返一致', () {
      final index = buildLocalIndex(
        books: [makeBook(driveItemId: 'd1')],
        shelves: [Shelf(id: 's1', name: '书架', createdAt: t0)],
        deviceId: 'dev1',
        previousRemoteKeys: {},
        previousTombstones: [],
      );
      final parsed = DriveIndex.tryParse(index.encode());
      expect(parsed, isNotNull);
      expect(parsed!.entries.length, 1);
      expect(parsed.entries.first.driveItemId, 'd1');
      expect(parsed.shelves.length, 1);
      expect(parsed.updatedBy, 'dev1');
    });

    test('上一版云端里被本地删除的书生成墓碑', () {
      final index = buildLocalIndex(
        books: [makeBook(driveItemId: 'd1')],
        shelves: [],
        deviceId: 'dev1',
        previousRemoteKeys: {'d1', 'd2'},
        previousTombstones: [],
      );
      final tombstones = index.entries.where((e) => e.deleted).toList();
      expect(tombstones.length, 1);
      expect(tombstones.first.driveItemId, 'd2');
      expect(index.entries.where((e) => !e.deleted).length, 1);
    });

    test('本机待删登记即使没拉到云端索引也写墓碑', () {
      final index = buildLocalIndex(
        books: [],
        shelves: [],
        deviceId: 'dev1',
        previousRemoteKeys: {},
        previousTombstones: [],
        extraDeletedKeys: {'d2'},
      );
      final tombstones = index.entries.where((e) => e.deleted).toList();
      expect(tombstones.length, 1);
      expect(tombstones.first.driveItemId, 'd2');
    });

    test('损坏的 index.json 返回 null 而不是抛异常', () {
      expect(DriveIndex.tryParse('{broken'), isNull);
      expect(DriveIndex.tryParse('[]'), isNull);
    });
  });

  group('阅读进度跨设备同步', () {
    test('远端读得更晚：即使本地刚改过收藏，也采用远端的章节与位置', () {
      final local = makeBook(
        driveItemId: 'd1',
        progress: 0.2,
        lastChapter: 1,
        lastCharOffset: 100,
        updatedAt: t2,
        progressUpdatedAt: t0,
      );
      local.favorite = true; // 本地后来只改了收藏
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(
              driveItemId: 'd1',
              progress: 0.58,
              lastChapter: 3,
              lastCharOffset: 1200,
              updatedAt: t1,
              progressUpdatedAt: t1,
            ),
          ),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [local],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.updated, contains(local));
      expect(local.progress, 0.58);
      expect(local.lastChapter, 3);
      expect(local.lastCharOffset, 1200);
      // 收藏这类本地改动仍然保留。
      expect(local.favorite, isTrue);
    });

    test('远端进度更旧：不覆盖本地新位置', () {
      final local = makeBook(
        driveItemId: 'd1',
        progress: 0.72,
        lastChapter: 8,
        lastCharOffset: 900,
        updatedAt: t2,
        progressUpdatedAt: t2,
      );
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(
              driveItemId: 'd1',
              progress: 0.3,
              lastChapter: 2,
              lastCharOffset: 50,
              updatedAt: t0,
              progressUpdatedAt: t0,
            ),
          ),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [local],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.changed, isFalse);
      expect(local.progress, 0.72);
      expect(local.lastChapter, 8);
      expect(local.lastCharOffset, 900);
    });

    test('远端整体更新但进度更旧：本地阅读位置不被覆盖', () {
      final local = makeBook(
        driveItemId: 'd1',
        progress: 0.72,
        lastChapter: 8,
        lastCharOffset: 900,
        updatedAt: t1,
        progressUpdatedAt: t2,
      );
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(
              driveItemId: 'd1',
              progress: 0.3,
              lastChapter: 2,
              lastCharOffset: 50,
              updatedAt: t2,
              progressUpdatedAt: t1,
            ),
          ),
        ],
      );
      remote.entries.first.json['favorite'] = true;
      final outcome = mergeRemoteIntoLocal(
        localBooks: [local],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      expect(outcome.updated, contains(local));
      // 远端改过收藏，收藏被同步；但进度仍是本地更晚的那次阅读。
      expect(local.favorite, isTrue);
      expect(local.progress, 0.72);
      expect(local.lastChapter, 8);
      expect(local.lastCharOffset, 900);
      expect(local.progressUpdatedAt, t2);
    });

    test('领养云端书目时连同阅读位置一起带过来', () {
      final remote = DriveIndex(
        entries: [
          remoteEntry(
            makeBook(
              driveItemId: 'd1',
              progress: 0.58,
              lastChapter: 3,
              lastCharOffset: 1200,
              updatedAt: t1,
              progressUpdatedAt: t1,
            ),
          ),
        ],
      );
      final outcome = mergeRemoteIntoLocal(
        localBooks: [],
        localShelves: [],
        remote: remote,
        booksDir: 'C:\\books',
      );
      final adopted = outcome.adopted.single;
      expect(adopted.lastChapter, 3);
      expect(adopted.lastCharOffset, 1200);
      expect(adopted.progress, 0.58);
      expect(adopted.progressUpdatedAt, t1);
    });

    test('progressUpdatedAt 随索引往返保留', () {
      final book = makeBook(
        driveItemId: 'd1',
        progress: 0.58,
        lastChapter: 3,
        lastCharOffset: 1200,
        updatedAt: t0,
        progressUpdatedAt: t1,
      );
      final index = buildLocalIndex(
        books: [book],
        shelves: [],
        deviceId: 'dev1',
        previousRemoteKeys: {},
        previousTombstones: [],
      );
      final parsed = DriveIndex.tryParse(index.encode())!;
      expect(parsed.entries.single.progressUpdatedAt, t1);
      expect(parsed.entries.single.json['lastChapter'], 3);
      expect(parsed.entries.single.json['lastCharOffset'], 1200);
    });
  });
}
