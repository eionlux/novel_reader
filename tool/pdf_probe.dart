// 开发期探针：dart run tool/pdf_probe.dart <pdf 路径>
import 'dart:io';

import 'package:novel_reader/services/pdf_text_parser.dart';

void main(List<String> args) {
  final bytes = File(args.first).readAsBytesSync();
  final sw = Stopwatch()..start();
  final r = extractPdfText(bytes, log: (m) => print('[log] $m'));
  print('耗时 ${sw.elapsedMilliseconds}ms');
  if (r == null) {
    print('解析失败');
    return;
  }
  print('标题: ${r.title} | 作者: ${r.author}');
  print('页数: ${r.pages.length} | 书签: ${r.outline.length}');
  for (final o in r.outline.take(12)) {
    print('  ${'  ' * o.level}${o.title} -> p${o.page + 1}');
  }
  final show = args.length > 1 ? int.parse(args[1]) : 2;
  for (var i = 0; i < r.pages.length && i < show; i++) {
    print('--- 第 ${i + 1} 页 (${r.pages[i].length} 字) ---');
    print(r.pages[i].substring(0, r.pages[i].length > 1200 ? 1200 : r.pages[i].length));
  }
}
