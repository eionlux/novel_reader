import 'package:novel_reader/services/book_parser.dart';

Future<void> main(List<String> args) async {
  final parsed = await parseBookFile(args.first);
  if (parsed == null) {
    print('解析失败');
    return;
  }
  print('title=${parsed.title} author=${parsed.author} chapters=${parsed.chapters.length}');
  for (final c in parsed.chapters) {
    if (c.text.trim().isEmpty) continue;
    print('---- ${c.title} 前 700 字 ----');
    final text = c.text;
    print(text.substring(0, text.length > 700 ? 700 : text.length));
    break;
  }
  var best = parsed.chapters.first;
  for (final c in parsed.chapters) {
    if (c.text.length > best.text.length) best = c;
  }
  print('---- 最长章节 ${best.title}（${best.text.length} 字）前 900 字 ----');
  print(best.text.substring(0, best.text.length > 900 ? 900 : best.text.length));
}
