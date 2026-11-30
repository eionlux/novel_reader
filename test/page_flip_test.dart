import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:novel_reader/ui/page_flip.dart';

Widget _host({
  required String pageId,
  required String text,
  String style = 'fade',
  bool animate = true,
}) {
  return MaterialApp(
    home: Scaffold(
      body: PageFlipTransition(
        pageId: pageId,
        style: style,
        forward: true,
        duration: const Duration(milliseconds: 300),
        backgroundColor: Colors.white,
        animate: animate,
        child: Center(child: Text(text)),
      ),
    ),
  );
}

void main() {
  testWidgets('翻转期间旧页与新页同时在树上，结束后只保留新页', (tester) async {
    await tester.pumpWidget(_host(pageId: 'a', text: 'OLD_PAGE'));
    expect(find.text('OLD_PAGE'), findsOneWidget);

    await tester.pumpWidget(_host(pageId: 'b', text: 'NEW_PAGE'));
    await tester.pump();

    // 动画进行中：旧页必须保留（视觉上淡出/滑出），新页已就位。
    expect(find.text('OLD_PAGE'), findsOneWidget);
    expect(find.text('NEW_PAGE'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    // 动画结束：旧页必须被移除，避免叠两层文字/继续参与布局。
    expect(find.text('OLD_PAGE'), findsNothing);
    expect(find.text('NEW_PAGE'), findsOneWidget);
  });

  testWidgets('无动画风格立即切换到新页', (tester) async {
    await tester.pumpWidget(_host(pageId: 'a', text: 'OLD_PAGE', style: 'none'));
    await tester.pumpWidget(_host(pageId: 'b', text: 'NEW_PAGE', style: 'none'));
    await tester.pump();

    expect(find.text('OLD_PAGE'), findsNothing);
    expect(find.text('NEW_PAGE'), findsOneWidget);
  });

  testWidgets('同一 pageId 不触发翻转、不重复渲染旧页', (tester) async {
    await tester.pumpWidget(_host(pageId: 'a', text: 'ONLY_PAGE'));
    await tester.pumpWidget(_host(pageId: 'a', text: 'ONLY_PAGE'));
    await tester.pump();

    expect(find.text('ONLY_PAGE'), findsOneWidget);
  });

  testWidgets('animate=false 时设置/布局变化立即切页，不播放旧页动画', (tester) async {
    await tester.pumpWidget(_host(pageId: 'a', text: 'OLD_PAGE'));
    await tester.pumpWidget(
      _host(pageId: 'b', text: 'NEW_PAGE', animate: false),
    );
    await tester.pump();

    expect(find.text('OLD_PAGE'), findsNothing);
    expect(find.text('NEW_PAGE'), findsOneWidget);
  });
}
