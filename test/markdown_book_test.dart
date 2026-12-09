import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/reader/md_layout.dart';
import 'package:novel_reader/reader/paginator.dart';
import 'package:novel_reader/reader/rich_doc.dart';
import 'package:novel_reader/services/book_parser.dart';
import 'package:novel_reader/services/markdown_parser.dart';

const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('wb_md_test');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('图片语法不再吐出 alt 文字，插图真正成为图片块', () async {
    final img = File('${tmp.path}${Platform.pathSeparator}cover.png');
    await img.writeAsBytes(base64Decode(_pngBase64));
    final md = File('${tmp.path}${Platform.pathSeparator}book.md');
    await md.writeAsString('''# 我的笔记

第一段有 **粗体** 和 `代码`。

![cover](cover.png)

## 第二章

- 条目一
- 条目二

> 引用一句

```
print(1);
```
''');

    final book = await parseBookFile(md.path);
    expect(book, isNotNull);
    expect(book!.chapters.length, greaterThanOrEqualTo(2));
    for (final chapter in book.chapters) {
      expect(chapter.text.contains('cover'), isFalse);
      expect(chapter.rich, isNotNull);
    }
    final images = book.chapters
        .expand((c) => c.rich!.blocks)
        .where((b) => b.isImage)
        .toList();
    expect(images, hasLength(1));
    expect(images.first.imagePath.endsWith('cover.png'), isTrue);
    expect(images.first.imageAspect, closeTo(1.0, 0.01));
  });

  test('块排版能把图片与文字装进页面', () async {
    final doc = await buildRichDoc(
      [
        '# 标题',
        '',
        '正文一段。' * 20,
        '',
        '![图](missing.png)',
        '',
        '结尾段落。',
      ],
      baseDir: tmp.path,
    );
    expect(doc.blocks.any((b) => b.isImage), isFalse);

    final pages = paginateRich(
      doc: doc,
      base: const TextStyle(fontSize: 19, height: 1.9),
      width: 320,
      height: 480,
    );
    expect(pages, isNotEmpty);
    // 页码区间必须单调且覆盖整章
    var last = -1;
    for (final p in pages) {
      expect(p.start, greaterThanOrEqualTo(last));
      last = p.start;
      expect(p.segs, isNotNull);
    }
    expect(pages.last.end, greaterThanOrEqualTo(doc.plainText.length - 1));
  });

  test('markdown 行内样式解析', () {
    final runs = parseInline('普通 **加粗** 与 *斜体* 与 `code` 与 ~~删~~');
    final joined = runs.map((r) => r.text).join();
    expect(joined, '普通 加粗 与 斜体 与 code 与 删');
    expect(runs.any((r) => r.bold), isTrue);
    expect(runs.any((r) => r.italic), isTrue);
    expect(runs.any((r) => r.code), isTrue);
    expect(runs.any((r) => r.strike), isTrue);
  });

  test('块样式表对每种块都有定义', () {
    const base = TextStyle(fontSize: 19, height: 1.9);
    for (final kind in MdKind.values) {
      final block = MdBlock(kind: kind, plainStart: 0, imagePath: '');
      expect(mdBlockStyle(block, base).fontSize, greaterThan(0));
      expect(mdBlockGap(kind), greaterThan(0));
    }
  });
}
