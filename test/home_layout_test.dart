import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:novel_reader/models/book.dart';
import 'package:novel_reader/services/library_service.dart';
import 'package:novel_reader/ui/app_theme.dart';
import 'package:novel_reader/ui/home_page.dart';

void main() {
  testWidgets('home drawer hugs the recent reading card', (tester) async {
    await tester.binding.setSurfaceSize(const Size(423, 1066));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final now = DateTime(2026, 11, 25, 12);
    LibraryService.instance.books
      ..clear()
      ..addAll([
        Book(
          id: 'probe-1',
          title: '山茶文具店',
          author: '小川糸',
          filePath: '',
          charCount: 120000,
          chapterCount: 12,
          lastChapter: 3,
          progress: 0.42,
          addedAt: now.subtract(const Duration(days: 7)),
          lastOpenedAt: now,
          inShelf: true,
        ),
        for (var i = 2; i <= 4; i++)
          Book(
            id: 'probe-$i',
            title: '测试书 $i',
            author: '佚名',
            filePath: '',
            charCount: 80000,
            chapterCount: 10,
            addedAt: now.subtract(Duration(days: 2 * i)),
            lastOpenedAt: now.subtract(Duration(days: i)),
          ),
      ]);

    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.light, home: HomePage()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final card = tester.getRect(
      find.byKey(const ValueKey('recent-reading-card')),
    );
    final quick = tester.getRect(
      find.byKey(const ValueKey('quick-entry-card')),
    );
    final drawer = tester.getRect(find.byKey(const ValueKey('library-drawer')));

    // 顶部 → 快捷入口 → 继续阅读 → 全部书籍，三段留白都是 18。
    expect(quick.top, closeTo(74, 0.5));
    expect(card.top - quick.bottom, closeTo(18, 0.8));
    expect(drawer.top - card.bottom, closeTo(18, 0.8));
  });
}
