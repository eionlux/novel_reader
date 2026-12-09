import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/services/book_parser.dart';
import 'package:novel_reader/services/html_text.dart';

void main() {
  test('被改成 .txt 的 Markdown 仍能识别出来', () {
    const md = '''
# Markdown 阅读测试

这是一本用来验证 **Markdown 渲染** 的测试书。

## 排版细节

> 引用块会带一条左侧竖线。

```dart
void main() {
  print('hello');
}
```

- 列表第一条
- 列表第二条
''';
    expect(looksLikeMarkdown(md), isTrue);
  });

  test('普通小说不会被误判成 Markdown', () {
    const novel = '''
第一章 初雪

　　天将降大任于斯人也，必先苦其心志，劳其筋骨。

第二章 相逢

　　他抬头看了看窗外的雪，没有说话。
''';
    expect(looksLikeMarkdown(novel), isFalse);
  });

  test('HTML 的 head / title 不会混进正文', () {
    const html =
        '<html><head><title>cover</title></head><body><p>正文第一段</p></body></html>';
    final text = htmlToText(html);
    expect(text.contains('cover'), isFalse);
    expect(text.contains('正文第一段'), isTrue);
  });
}
