// 批量体检：解析每个支持的电子书，输出成功/失败原因
// dart run tool/batch_probe.dart <目录>
import 'dart:io';

import 'package:novel_reader/services/book_parser.dart';

Future<void> main(List<String> args) async {
  final dir = Directory(args.isEmpty ? '.' : args.first);
  final files = <File>[];
  await for (final e in dir.list(recursive: true)) {
    if (e is File && isSupportedBookFile(e.path)) files.add(e);
  }
  files.sort((a, b) => a.path.compareTo(b.path));
  var ok = 0;
  final fails = <String>[];
  final sw = Stopwatch()..start();
  for (final f in files) {
    final one = Stopwatch()..start();
    String why = '';
    try {
      final parsed = await parseBookFile(f.path);
      if (parsed == null || parsed.chapters.isEmpty) {
        why = 'null/empty';
      } else if (parsed.scannedPdf) {
        // 扫描版 PDF 走原页渲染，解析层只给占位章节，算成功
      } else {
        final chars = parsed.chapters.fold<int>(
          0,
          (s, c) => s + c.text.length,
        );
        if (chars < 50) why = 'too-short($chars)';
      }
    } catch (e) {
      why = 'throw: $e';
    }
    if (why.isEmpty) {
      ok++;
    } else {
      fails.add('${f.path.split(Platform.pathSeparator).last}  [$why]');
    }
    if (one.elapsedMilliseconds > 1500) {
      fail('慢', '${f.path.split(Platform.pathSeparator).last} ${one.elapsedMilliseconds}ms');
    }
  }
  print('\n总 ${files.length}，成功 $ok，失败 ${fails.length}，'
      '用时 ${sw.elapsedMilliseconds ~/ 1000}s');
  for (final f in fails) {
    print('  $f');
  }
}

void fail(String tag, String msg) => print('[$tag] $msg');
