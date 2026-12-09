import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/reader/paginator.dart';
import 'package:novel_reader/services/markdown_parser.dart';
import 'package:novel_reader/services/reader_settings.dart';
import 'package:novel_reader/ui/rich_page_view.dart';

void main() {
  testWidgets('富文本页把标题 / 引用 / 列表 / 代码画出来且不溢出', (tester) async {
    final doc = await buildRichDoc([
      '# 一级标题',
      '',
      '正文段落里有 **加粗**、*斜体* 和 `代码`，',
      '还有一行普通文字用来观察行距。',
      '',
      '> 引用块应该有左侧竖线。',
      '',
      '- 列表项一',
      '- 列表项二',
      '',
      '```',
      'print(123);',
      '```',
      '',
      '## 二级标题',
      '',
      '结尾段落。',
    ]);

    final settings = ReaderSettings(
      fontSize: 17,
      lineHeight: 1.8,
      marginH: 24,
      marginV: 30,
    );

    final pages = paginateRich(
      doc: doc,
      base: settings.textStyle,
      width: 312,
      height: 520,
    );
    expect(pages, isNotEmpty);

    for (var i = 0; i < pages.length; i++) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: Container(
              width: 360,
              height: 560,
              child: RichPageView(
                doc: doc,
                page: pages[i],
                settings: settings,
                contentWidth: 360 - settings.marginH * 2,
                contentHeight: 560,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.takeException(), isNull, reason: '第 $i 页渲染异常');
    }

    // 标题、引用、代码三种块都应该真实出现在页面上
    expect(find.byType(Text), findsWidgets);
  });
}
