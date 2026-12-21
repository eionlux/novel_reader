import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/models/book.dart';
import 'package:novel_reader/services/app_paths.dart';
import 'package:novel_reader/services/library_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  final lib = LibraryService.instance;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wb_sample_test');
    AppPaths.debugDataRoot = '${temp.path}${Platform.pathSeparator}data';
    AppPaths.debugBooksRoot = '${temp.path}${Platform.pathSeparator}books';
    await AppPaths.ensureDirs();
    lib.books.clear();
  });

  tearDown(() async {
    AppPaths.debugDataRoot = null;
    AppPaths.debugBooksRoot = null;
    lib.books.clear();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('首次安装会植入示例书《青崖记》', () async {
    await lib.load();
    final samples = lib.books
        .where((b) => b.filePath == LibraryService.sampleBookPath)
        .toList();
    expect(samples.length, 1);
    expect(samples.first.title, '青崖记');
    expect(samples.first.inShelf, isTrue);
    expect(await File(LibraryService.sampleBookPath).exists(), isTrue);
  });

  test('永久删除《青崖记》后再次 load 不会复活', () async {
    await lib.load();
    final sample = lib.books.firstWhere(
      (b) => b.filePath == LibraryService.sampleBookPath,
    );
    await lib.purge(sample);
    expect(lib.books.any((b) => b.title == '青崖记'), isFalse);
    // 示例书副本也被清掉，避免「扫描书库目录」把它捡回来
    expect(await File(LibraryService.sampleBookPath).exists(), isFalse);

    // 模拟重启 / 书架刷新
    await lib.load();
    expect(lib.books.any((b) => b.title == '青崖记'), isFalse);
  });

  test('已有 library.json 的安装不会在启动时被重新塞回《青崖记》', () async {
    final now = DateTime.now();
    final other = Book(
      id: 'other-1',
      title: '别的书',
      author: '佚名',
      filePath: '${AppPaths.booksDir}${Platform.pathSeparator}别的书.txt',
      charCount: 100,
      chapterCount: 1,
      addedAt: now,
      lastOpenedAt: now,
    );
    await File(
      AppPaths.libraryFile,
    ).writeAsString(jsonEncode([other.toJson()]));
    // 书库目录里残留着示例书文件
    await File(LibraryService.sampleBookPath).writeAsString('# 青崖记');

    await lib.load();
    expect(lib.books.any((b) => b.title == '青崖记'), isFalse);
    expect(lib.books.length, 1);
    expect(lib.books.first.title, '别的书');
  });

  test('书已被删掉时，书库里残留的示例副本会在启动加载时清掉', () async {
    final now = DateTime.now();
    final other = Book(
      id: 'other-1',
      title: '别的书',
      author: '佚名',
      filePath: '${AppPaths.booksDir}${Platform.pathSeparator}别的书.txt',
      charCount: 100,
      chapterCount: 1,
      addedAt: now,
      lastOpenedAt: now,
    );
    await File(
      AppPaths.libraryFile,
    ).writeAsString(jsonEncode([other.toJson()]));
    // 残留的是应用自带的示例文件
    final asset = await rootBundle.load('assets/sample/qingya.txt');
    await File(LibraryService.sampleBookPath).writeAsBytes(
      asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
    );

    await lib.load();
    expect(await File(LibraryService.sampleBookPath).exists(), isFalse);

    // 之后「扫描书库目录」也捡不回《青崖记》
    await lib.scanBooksFolder();
    expect(lib.books.any((b) => b.title == '青崖记'), isFalse);
  });

  test('用户自己放的同名文件不会被当成示例副本删掉', () async {
    final now = DateTime.now();
    final other = Book(
      id: 'other-1',
      title: '别的书',
      author: '佚名',
      filePath: '${AppPaths.booksDir}${Platform.pathSeparator}别的书.txt',
      charCount: 100,
      chapterCount: 1,
      addedAt: now,
      lastOpenedAt: now,
    );
    await File(
      AppPaths.libraryFile,
    ).writeAsString(jsonEncode([other.toJson()]));
    await File(LibraryService.sampleBookPath).writeAsString('我自己的青崖记内容');

    await lib.load();
    expect(await File(LibraryService.sampleBookPath).exists(), isTrue);
    expect(lib.books.any((b) => b.title == '青崖记'), isFalse);
  });
}