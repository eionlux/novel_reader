// 开发期探针：dart run tool/format_probe.dart <文件路径> [显示章节数]
import 'dart:io';

import 'package:novel_reader/services/book_parser.dart';
import 'package:novel_reader/services/office_parser.dart';
import 'package:novel_reader/services/pdf_text_parser.dart';

Future<void> main(List<String> args) async {
  final path = args.first;
  final show = args.length > 1 ? int.parse(args[1]) : 2;
  final bytes = File(path).readAsBytesSync();
  final ext = extensionOf(path);
  final sw = Stopwatch()..start();
  final doc = switch (ext) {
    'docx' => DocxParser.parse(bytes),
    'odt' => OdtParser.parse(bytes),
    'fb2' => Fb2Parser.parse(bytes),
    'rtf' => RtfParser.parse(bytes),
    'html' || 'htm' => HtmlBookParser.parse(bytes),
    _ => null,
  };
  if (doc != null) {
    print('解析 ${sw.elapsedMilliseconds}ms | 标题: ${doc.title} | 作者: ${doc.author}');
    if (doc.chapters != null) {
      print('章节 ${doc.chapters!.length}');
      for (final c in doc.chapters!.take(show)) {
        print('  [${c.title}] ${c.text.length} 字');
        print('  ${c.text.substring(0, c.text.length > 200 ? 200 : c.text.length).replaceAll('\n', '⏎')}');
      }
    } else {
      print('正文 ${doc.text.length} 字');
      print(doc.text.substring(0, doc.text.length > 600 ? 600 : doc.text.length));
    }
  }
  final book = await parseBookFile(path);
  if (book == null) {
    print('parseBookFile => null');
    return;
  }
  print('=== ParsedBook: ${book.title} / ${book.author} | ${book.chapters.length} 章 | ${book.charCount} 字 | ${sw.elapsedMilliseconds}ms');
  for (final c in book.chapters.take(show)) {
    print('  [${c.title}] ${c.text.length} 字');
    print('  ${c.text.substring(0, c.text.length > 200 ? 200 : c.text.length).replaceAll('\n', '⏎')}');
  }
  if (ext == 'pdf') {
    final pdf = extractPdfText(bytes, log: (m) => print('[log] $m'));
    print('pdf pages=${pdf?.pages.length} outline=${pdf?.outline.length}');
  }
}
