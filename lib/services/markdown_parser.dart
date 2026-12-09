import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../reader/rich_doc.dart';
import 'chapter_parser.dart' show cleanChapterTitle;

/// 一个 md 章节：标题 + 块化后的正文。
class MdChapter {
  final String title;
  final RichDoc doc;
  const MdChapter(this.title, this.doc);
}

final _atxHeading = RegExp(r'^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$');
final _hrLine = RegExp(r'^\s{0,3}([-*_])\1{2,}\s*$');
final _fence = RegExp(r'^\s{0,3}(```|~~~)(.*)$');
final _bulletItem = RegExp(r'^\s{0,3}[-*+]\s+(.*)$');
final _orderedItem = RegExp(r'^\s{0,3}(\d{1,3})[.)]\s+(.*)$');
final _standaloneImage = RegExp(r'^\s*!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)\s*$');
final _quoteLine = RegExp(r'^\s{0,3}>\s?(.*)$');

/// 解析 md 全文，按一级/二级标题切章。没有标题时整篇一章。
Future<List<MdChapter>> parseMarkdownChapters(
  String raw, {
  String? baseDir,
  String fallbackTitle = '未命名',
}) async {
  var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  text = text.replaceAll('\uFEFF', '');
  // YAML front matter
  if (text.startsWith('---\n')) {
    final end = text.indexOf('\n---', 4);
    if (end > 0 && end < 6000) text = text.substring(end + 4);
  }

  final lines = text.split('\n');
  final starts = <int>[];
  final titles = <String>[];
  var inCode = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (_fence.hasMatch(line)) {
      inCode = !inCode;
      continue;
    }
    if (inCode) continue;
    final h = _atxHeading.firstMatch(line);
    if (h == null) continue;
    final level = h.group(1)!.length;
    if (level > 2) continue;
    final title = _plainInline(h.group(2)!).trim();
    if (title.isEmpty) continue;
    starts.add(i);
    titles.add(title);
  }

  final chapters = <MdChapter>[];
  if (starts.length < 2) {
    final doc = await buildRichDoc(lines, baseDir: baseDir);
    if (doc.blocks.isEmpty) return const [];
    final title = _firstHeadingTitle(lines) ?? fallbackTitle;
    return [MdChapter(cleanChapterTitle(title, fallbackIndex: 0), doc)];
  }

  // 第一个标题之前的内容算「序」
  if (starts.first > 0) {
    final headDoc = await buildRichDoc(
      lines.sublist(0, starts.first),
      baseDir: baseDir,
    );
    if (headDoc.blocks.isNotEmpty && headDoc.plainText.trim().isNotEmpty) {
      chapters.add(MdChapter('序', headDoc));
    }
  }
  for (var i = 0; i < starts.length; i++) {
    final from = starts[i];
    final to = i + 1 < starts.length ? starts[i + 1] : lines.length;
    // 章节正文去掉标题行本身（标题已经在阅读页顶部单独显示）
    final doc = await buildRichDoc(
      lines.sublist(from + 1, to),
      baseDir: baseDir,
    );
    chapters.add(
      MdChapter(
        cleanChapterTitle(titles[i], fallbackIndex: chapters.length),
        doc,
      ),
    );
  }
  return chapters;
}

String? _firstHeadingTitle(List<String> lines) {
  for (final line in lines) {
    final h = _atxHeading.firstMatch(line);
    if (h != null) {
      final t = _plainInline(h.group(2)!).trim();
      if (t.isNotEmpty) return t;
    }
  }
  return null;
}

/// 把若干行 md 变成块序列。
Future<RichDoc> buildRichDoc(
  List<String> lines, {
  String? baseDir,
}) async {
  final blocks = <MdBlock>[];
  final plain = StringBuffer();
  final paragraph = <String>[];

  int plainCursor = 0;

  void flushParagraph() {
    if (paragraph.isEmpty) return;
    final source = paragraph.join('\n');
    paragraph.clear();
    final runs = parseInline(source);
    final text = runs.map((r) => r.text).join();
    if (text.trim().isEmpty) {
      plainCursor += text.length + 1;
      return;
    }
    blocks.add(
      MdBlock(
        kind: MdKind.paragraph,
        runs: runs,
        text: text,
        plainStart: plainCursor,
      ),
    );
    plain.write(text);
    plain.write('\n');
    plainCursor += text.length + 1;
  }

  void addBlock(MdBlock block, String text) {
    blocks.add(block);
    plain.write(text);
    plain.write('\n');
    plainCursor += block.text.length + 1;
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];

    // 代码块
    final fence = _fence.firstMatch(line);
    if (fence != null) {
      flushParagraph();
      final marker = fence.group(1)!;
      final lang = fence.group(2)!.trim();
      final buf = <String>[];
      i++;
      while (i < lines.length && !lines[i].trimLeft().startsWith(marker)) {
        buf.add(lines[i]);
        i++;
      }
      i++; // 跳过收尾的 fence
      final code = buf.join('\n');
      final runs = [
        MdRun(code.isEmpty ? ' ' : code, code: true),
      ];
      addBlock(
        MdBlock(
          kind: MdKind.code,
          runs: runs,
          text: code.isEmpty ? ' ' : code,
          plainStart: plainCursor,
        ),
        code,
      );
      if (lang.isNotEmpty) {
        // 语言标记不参与正文，只是给代码块一个提示
      }
      continue;
    }

    if (line.trim().isEmpty) {
      flushParagraph();
      i++;
      continue;
    }

    final heading = _atxHeading.firstMatch(line);
    if (heading != null) {
      flushParagraph();
      final level = heading.group(1)!.length;
      final runs = parseInline(heading.group(2)!);
      final text = runs.map((r) => r.text).join().trim();
      if (text.isNotEmpty) {
        addBlock(
          MdBlock(
            kind: switch (level) {
              1 => MdKind.h1,
              2 => MdKind.h2,
              3 => MdKind.h3,
              _ => MdKind.h4,
            },
            runs: runs,
            text: text,
            plainStart: plainCursor,
          ),
          text,
        );
      }
      i++;
      continue;
    }

    if (_hrLine.hasMatch(line)) {
      flushParagraph();
      addBlock(
        MdBlock(kind: MdKind.divider, plainStart: plainCursor),
        '',
      );
      i++;
      continue;
    }

    // 独占一行的图片
    final img = _standaloneImage.firstMatch(line);
    if (img != null) {
      flushParagraph();
      final path = await _resolveImage(img.group(2)!, baseDir);
      if (path != null) {
        final aspect = await _imageAspect(path);
        addBlock(
          MdBlock(
            kind: MdKind.image,
            imagePath: path,
            imageAspect: aspect,
            plainStart: plainCursor,
          ),
          '',
        );
      }
      // 图片找不到就不显示任何替代文字（以前会显示 "cover" 这类 alt）
      i++;
      continue;
    }

    final bullet = _bulletItem.firstMatch(line);
    if (bullet != null) {
      flushParagraph();
      final runs = <MdRun>[
        const MdRun('· '),
        ...parseInline(bullet.group(1)!),
      ];
      final text = runs.map((r) => r.text).join();
      addBlock(
        MdBlock(
          kind: MdKind.bullet,
          runs: runs,
          text: text,
          plainStart: plainCursor,
        ),
        text,
      );
      i++;
      continue;
    }

    final ordered = _orderedItem.firstMatch(line);
    if (ordered != null) {
      flushParagraph();
      final number = int.tryParse(ordered.group(1)!) ?? 1;
      final runs = <MdRun>[
        MdRun('$number. '),
        ...parseInline(ordered.group(2)!),
      ];
      final text = runs.map((r) => r.text).join();
      addBlock(
        MdBlock(
          kind: MdKind.ordered,
          runs: runs,
          text: text,
          number: number,
          plainStart: plainCursor,
        ),
        text,
      );
      i++;
      continue;
    }

    final quote = _quoteLine.firstMatch(line);
    if (quote != null) {
      flushParagraph();
      final buf = <String>[quote.group(1)!];
      i++;
      while (i < lines.length) {
        final q = _quoteLine.firstMatch(lines[i]);
        if (q == null) break;
        buf.add(q.group(1)!);
        i++;
      }
      final runs = parseInline(buf.join('\n'));
      final text = runs.map((r) => r.text).join();
      if (text.trim().isNotEmpty) {
        addBlock(
          MdBlock(
            kind: MdKind.quote,
            runs: runs,
            text: text,
            plainStart: plainCursor,
          ),
          text,
        );
      }
      continue;
    }

    paragraph.add(line);
    i++;
  }
  flushParagraph();

  // 图片块不产生文字，但换行仍计入纯文本长度，保证进度换算单调
  return RichDoc(blocks: blocks, plainText: plain.toString());
}

Future<String?> _resolveImage(String target, String? baseDir) async {
  var path = target;
  if (path.startsWith('http://') || path.startsWith('https://')) {
    return null;
  }
  path = Uri.decodeFull(path);
  if (!p2IsAbsolute(path) && baseDir != null && baseDir.isNotEmpty) {
    path = '$baseDir${Platform.pathSeparator}$path';
  }
  final file = File(path);
  if (await file.exists()) return path;
  return null;
}

bool p2IsAbsolute(String path) {
  if (path.length > 2 && path[1] == ':') return true;
  return path.startsWith('/');
}

/// 读图片头拿高宽比；失败时给一个保守的 0.62。
Future<double> _imageAspect(String path) async {
  try {
    final bytes = await File(path).readAsBytes();
    if (bytes.isEmpty) return 0.62;
    Uint8List data = bytes;
    final codec = await ui.instantiateImageCodec(data);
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

/// 行内 md 解析：**粗**、*斜*、`代码`、~~删除~~、[文字](链接)、![图](路径)、HTML 标签。
List<MdRun> parseInline(String source) {
  final runs = <MdRun>[];
  final buffer = StringBuffer();
  var i = 0;

  void flush() {
    if (buffer.isEmpty) return;
    runs.add(MdRun(buffer.toString()));
    buffer.clear();
  }

  while (i < source.length) {
    final rest = source.substring(i);

    // 图片：整段丢弃（插图由独占一行的图片块负责）
    if (rest.startsWith('![')) {
      final close = rest.indexOf('](');
      if (close > 0) {
        final end = rest.indexOf(')', close);
        if (end > 0) {
          i += end + 1;
          continue;
        }
      }
    }

    // 链接 [文字](地址) → 只留文字
    if (rest.startsWith('[')) {
      final close = rest.indexOf('](');
      if (close > 0) {
        final end = rest.indexOf(')', close);
        if (end > 0) {
          flush();
          runs.add(MdRun(rest.substring(1, close)));
          i += end + 1;
          continue;
        }
      }
    }

    // 行内代码
    if (rest.startsWith('`')) {
      final end = rest.indexOf('`', 1);
      if (end > 1) {
        flush();
        runs.add(MdRun(rest.substring(1, end), code: true));
        i += end + 1;
        continue;
      }
    }

    // 粗体
    if (rest.startsWith('**') || rest.startsWith('__')) {
      final marker = rest.substring(0, 2);
      final end = rest.indexOf(marker, 2);
      if (end > 2) {
        flush();
        runs.add(MdRun(rest.substring(2, end), bold: true));
        i += end + 2;
        continue;
      }
    }

    // 删除线
    if (rest.startsWith('~~')) {
      final end = rest.indexOf('~~', 2);
      if (end > 2) {
        flush();
        runs.add(MdRun(rest.substring(2, end), strike: true));
        i += end + 2;
        continue;
      }
    }

    // 斜体
    if (rest.startsWith('*') || rest.startsWith('_')) {
      final marker = rest[0];
      final end = rest.indexOf(marker, 1);
      if (end > 1) {
        flush();
        runs.add(MdRun(rest.substring(1, end), italic: true));
        i += end + 1;
        continue;
      }
    }

    // 裸 HTML 标签
    if (rest.startsWith('<')) {
      final end = rest.indexOf('>');
      if (end > 0 && end < 80) {
        i += end + 1;
        continue;
      }
    }

    // 反斜杠转义
    if (rest.startsWith('\\') && rest.length > 1) {
      buffer.write(rest[1]);
      i += 2;
      continue;
    }

    buffer.write(source[i]);
    i++;
  }
  flush();
  if (runs.isEmpty) return const [];
  return runs;
}

String _plainInline(String source) => parseInline(source).map((r) => r.text).join();
