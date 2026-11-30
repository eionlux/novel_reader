import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/models/book.dart';
import 'package:novel_reader/services/reading_stats_service.dart';

Book _book(String id, String title) => Book(
  id: id,
  title: title,
  author: '作者',
  filePath: '/tmp/$id.txt',
  charCount: 1000,
  chapterCount: 10,
  addedAt: DateTime.now(),
  lastOpenedAt: DateTime.now(),
);

String _dayKey(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

void main() {
  final service = ReadingStatsService.instance;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wb_stats_test');
    ReadingStatsService.debugFilePath = '${temp.path}/reading_stats.json';
    service.resetForTest();
  });

  tearDown(() async {
    service.resetForTest();
    ReadingStatsService.debugFilePath = null;
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('加载每日时长并计算今日、连续天数、7 天分布', () async {
    final now = DateTime.now();
    final file = File(ReadingStatsService.debugFilePath!);
    await file.writeAsString(
      jsonEncode({
        'books': {
          'a': {
            'bookId': 'a',
            'title': '书 A',
            'author': '',
            'seconds': 900,
            'sessions': 3,
            'firstReadAt': now.toIso8601String(),
            'lastReadAt': now.toIso8601String(),
          },
        },
        'daily': {
          _dayKey(now): 600,
          _dayKey(now.subtract(const Duration(days: 1))): 300,
          _dayKey(now.subtract(const Duration(days: 3))): 120,
        },
      }),
    );

    await service.load();

    expect(service.todaySeconds, 600);
    expect(service.streakDays, 2);
    expect(service.totalSeconds, 900);
    expect(service.readBookCount, 1);
    expect(service.booksByTime.single.title, '书 A');
    final days = service.lastDays(7);
    expect(days.length, 7);
    expect(days.last.seconds, 600);
    expect(days[days.length - 2].seconds, 300);
  });

  test('连续天数在当天未读时从昨天开始计算', () async {
    final now = DateTime.now();
    final file = File(ReadingStatsService.debugFilePath!);
    await file.writeAsString(
      jsonEncode({
        'daily': {
          _dayKey(now.subtract(const Duration(days: 1))): 120,
          _dayKey(now.subtract(const Duration(days: 2))): 60,
        },
      }),
    );

    await service.load();
    expect(service.todaySeconds, 0);
    expect(service.streakDays, 2);
  });

  test('打开书籍开始计时，退出时累计秒数与阅读次数', () async {
    final book = _book('b1', '书 B');
    service.startSession(book);
    expect(service.activeBookId, 'b1');
    expect(service.statFor('b1')!.sessions, 1);

    await Future<void>.delayed(const Duration(milliseconds: 1100));
    service.endSession();

    final stat = service.statFor('b1')!;
    expect(stat.seconds, greaterThanOrEqualTo(1));
    expect(stat.title, '书 B');
    expect(service.todaySeconds, stat.seconds);
    expect(service.activeBookId, isEmpty);
    expect(service.totalSeconds, stat.seconds);
  });
}
