import 'dart:io';
import 'dart:ui' as ui;

import '../reader/rich_doc.dart';
import 'html_text.dart';

/// 把 XHTML 正文转成块文档：文字段落 + 插图块。
/// EPUB 页面里图片以前会被整段剥掉，只剩章节标题，看起来就是「只有封面两个字」。
Future<RichDoc> htmlToRichDoc(
  String html, {
  required Future<String?> Function(String src) resolveImage,
}) async {
  // 1. 先把图片标签换成占位行，记下解析后的本地路径
  final imagePaths = <String?>[];
  final buffer = StringBuffer();
  var i = 0;
  final tagPattern = RegExp(
    r'<(?:img|image)\s[^>]*>',
    caseSensitive: false,
  );
  for (final m in tagPattern.allMatches(html)) {
    buffer.write(html.substring(i, m.start));
    final src = _imageSrc(m.group(0)!);
    String? local;
    if (src != null && src.isNotEmpty) {
      local = await resolveImage(src);
    }
    if (local != null) {
      buffer.write('\n\u0001${imagePaths.length}\u0001\n');
      imagePaths.add(local);
    }
    i = m.end;
  }
  buffer.write(html.substring(i));

  // 2. 转纯文本（token 不含尖括号，不会被当标签剥掉）
  final text = htmlToText(buffer.toString());

  // 3. 按空行切段落，token 行变成图片块
  final blocks = <MdBlock>[];
  final plain = StringBuffer();
  var cursor = 0;
  final lines = text.split('\n');
  final para = <String>[];

  void flush() {
    if (para.isEmpty) return;
    final raw = para.join('\n').replaceAll(RegExp(r'[\s\u200b\uFEFF]+'), ' ').trim();
    para.clear();
    if (raw.isEmpty) return;
    blocks.add(
      MdBlock(
        kind: MdKind.paragraph,
        runs: [MdRun(raw)],
        text: raw,
        plainStart: cursor,
      ),
    );
    plain.write(raw);
    plain.write('\n');
    cursor += raw.length + 1;
  }

  final tokenPattern = RegExp(r'^[\s\u200b]*\u0001(\d+)\u0001[\s\u200b]*$');
  for (final line in lines) {
    final token = tokenPattern.firstMatch(line);
    if (token != null) {
      flush();
      final index = int.tryParse(token.group(1) ?? '');
      if (index == null || index < 0 || index >= imagePaths.length) continue;
      final path = imagePaths[index];
      if (path == null) continue;
      final aspect = await _aspectOf(path);
      blocks.add(
        MdBlock(
          kind: MdKind.image,
          imagePath: path,
          imageAspect: aspect,
          plainStart: cursor,
        ),
      );
      plain.write('\n');
      cursor += 1;
      continue;
    }
    if (line.trim().isEmpty) {
      flush();
    } else {
      para.add(line);
    }
  }
  flush();

  return RichDoc(blocks: blocks, plainText: plain.toString());
}

String? _imageSrc(String tag) {
  for (final name in ['src', 'xlink:href', 'href', 'data-src']) {
    final m =
        RegExp('$name\\s*=\\s*"([^"]*)"', caseSensitive: false).firstMatch(tag) ??
        RegExp("$name\\s*=\\s*'([^']*)'", caseSensitive: false).firstMatch(tag);
    if (m != null && m.group(1)!.trim().isNotEmpty) return m.group(1)!.trim();
  }
  return null;
}

Future<double> _aspectOf(String path) async {
  try {
    final bytes = await File(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final w = frame.image.width;
    final h = frame.image.height;
    frame.image.dispose();
    codec.dispose();
    if (w <= 0) return 0.62;
    return (h / w).clamp(0.15, 3.0);
  } catch (_) {
    return 0.62;
  }
}

