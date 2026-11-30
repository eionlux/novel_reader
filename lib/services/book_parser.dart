import 'dart:io';
import 'dart:math' as math;

import '../models/book.dart';
import 'chapter_parser.dart';
import 'epub_parser.dart';
import 'mobi_parser.dart';
import 'office_parser.dart';
import 'pdf_text_parser.dart';
import 'text_codec.dart';

/// 支持的电子书格式
const List<String> kSupportedExtensions = [
  'txt',
  'md',
  'epub',
  'mobi',
  'azw3',
  'azw',
  'pdf',
  'docx',
  'odt',
  'fb2',
  'rtf',
  'html',
  'htm',
];

const String kFormatDescription =
    'TXT / EPUB / MOBI / AZW3 / PDF / DOCX / ODT / FB2 / RTF / HTML';

const String kFormatHint = '扫描版 PDF 以原页模式阅读；旧版 DOC 请另存为 DOCX';

String extensionOf(String path) {
  final name = path.replaceAll('\\', '/').split('/').last;
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

bool isSupportedBookFile(String path) =>
    kSupportedExtensions.contains(extensionOf(path));

/// 统一解析入口：按扩展名分派到对应解析器，产出统一的 ParsedBook。
Future<ParsedBook?> parseBookFile(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;
  final ext = extensionOf(path);
  final baseName = file.uri.pathSegments.last.replaceAll(
    RegExp(r'\.[^.]+$'),
    '',
  );
  final bytes = await file.readAsBytes();

  switch (ext) {
    case 'md':
      final decoded = decodeTextBytes(bytes);
      return parseBookText(
        _markdownToText(decoded.text),
        fallbackTitle: baseName,
      );
    case 'txt':
      final decoded = decodeTextBytes(bytes);
      return parseBookText(decoded.text, fallbackTitle: baseName);
    case 'epub':
      try {
        final epub = EpubParser.parse(bytes);
        if (epub == null) return null;
        return _fromRawChapters(
          epub.title == '未命名' ? baseName : epub.title,
          epub.author,
          epub.chapters,
        );
      } catch (_) {
        return null;
      }
    case 'mobi':
    case 'azw3':
    case 'azw':
      try {
        final mobi = MobiParser.parse(bytes);
        if (mobi == null) return null;
        return parseBookText(
          mobi.text,
          fallbackTitle: mobi.title == '未命名' ? baseName : mobi.title,
          fallbackAuthor: mobi.author,
        );
      } catch (_) {
        return null;
      }
    case 'pdf':
      try {
        final pdf = extractPdfText(bytes);
        if (pdf != null) return _fromPdf(pdf, baseName);
        // 扫描版或带加密标记的 PDF：文字层读不出来，交给安卓原生渲染原页；
        // 页数拿不到时先记 0，阅读页会再问一次原生渲染器。
        final pages = countPdfPages(bytes) ?? 0;
        final hint = pages > 0 ? '共 $pages 页' : '页数待读取';
        return ParsedBook(
          title: baseName,
          author: '佚名',
          chapters: [
            Chapter(
              index: 0,
              title: '原页模式 PDF',
              charStart: 0,
              text: '这个 PDF 没有可提取的文字层（$hint）。\n\n阅读时逐页显示原页图片。',
            ),
          ],
          charCount: 0,
          scannedPdf: true,
          pdfPages: pages,
        );
      } catch (_) {
        return null;
      }
    case 'docx':
    case 'odt':
    case 'fb2':
    case 'rtf':
    case 'html':
    case 'htm':
      try {
        final doc = switch (ext) {
          'docx' => DocxParser.parse(bytes),
          'odt' => OdtParser.parse(bytes),
          'fb2' => Fb2Parser.parse(bytes),
          'rtf' => RtfParser.parse(bytes),
          _ => HtmlBookParser.parse(bytes),
        };
        if (doc == null) return null;
        return _fromDocument(doc, baseName);
      } catch (_) {
        return null;
      }
    default:
      return null;
  }
}

ParsedBook _fromDocument(ParsedDocument doc, String baseName) {  final title = doc.title.isEmpty ? baseName : doc.title;
  final author = doc.author.isEmpty ? '佚名' : doc.author;
  final chapters = doc.chapters;
  if (chapters != null && chapters.isNotEmpty) {
    return _fromRawChapters(title, author, chapters);
  }
  return parseBookText(doc.text, fallbackTitle: title, fallbackAuthor: author);
}

/// PDF：按书签切章，没有书签时每 20 页一章
ParsedBook _fromPdf(PdfTextResult pdf, String baseName) {
  final pages = pdf.pages;
  final marks = pdf.outline.where((o) => o.page >= 0).toList();
  var tops = marks.where((o) => o.level == 0).toList();
  if (tops.length < 2) tops = marks;
  final starts = <({int page, String title})>[];
  for (final m in tops) {
    if (starts.isNotEmpty && starts.last.page >= m.page) continue;
    starts.add((page: m.page, title: m.title));
  }
  if (starts.length < 2) {
    starts.clear();
    const per = 20;
    for (var s = 0; s < pages.length; s += per) {
      final end = math.min(s + per, pages.length);
      starts.add((
        page: s,
        title: pages.length <= per
            ? '正文'
            : '第 ${s + 1}–$end 页',
      ));
    }
  }

  String join(int from, int to) => pages
      .sublist(from, math.min(to, pages.length))
      .where((t) => t.trim().isNotEmpty)
      .join('\n\n');

  final raw = <RawChapter>[];
  final first = starts.first.page;
  if (first > 0) {
    final head = join(0, first);
    if (head.trim().isNotEmpty) raw.add(RawChapter('前言', head));
  }
  for (var i = 0; i < starts.length; i++) {
    final end = i + 1 < starts.length ? starts[i + 1].page : pages.length;
    raw.add(RawChapter(starts[i].title, join(starts[i].page, end)));
  }
  return _fromRawChapters(
    pdf.title.isEmpty ? baseName : pdf.title,
    pdf.author.isEmpty ? '佚名' : pdf.author,
    raw,
  );
}

ParsedBook _fromRawChapters(String title, String author, List<RawChapter> raw) {
  final chapters = <Chapter>[];
  var acc = 0;
  for (var i = 0; i < raw.length; i++) {
    final text = indentParagraphs(normalizeText(raw[i].text));
    if (text.trim().isEmpty) continue;
    chapters.add(
      Chapter(
        index: chapters.length,
        title: cleanChapterTitle(
          raw[i].title,
          fallbackIndex: chapters.length,
          sourcePath: raw[i].sourcePath,
        ),
        charStart: acc,
        text: text,
      ),
    );
    acc += text.length;
  }
  if (chapters.isEmpty) {
    return ParsedBook(
      title: title,
      author: author,
      chapters: const [],
      charCount: 0,
    );
  }
  return ParsedBook(
    title: title,
    author: author,
    chapters: chapters,
    charCount: acc,
  );
}

/// 把 Markdown 转成可读纯文本：去掉链接地址（尤其是网页导出时那种
/// `(#%E7%88%B1%E6%83%85...)` 锚点）、图片语法、标题井号、加粗符号等。
String _markdownToText(String raw) {
  var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  // 去掉 YAML front matter
  if (text.startsWith('---\n')) {
    final end = text.indexOf('\n---', 4);
    if (end > 0 && end < 4000) text = text.substring(end + 4);
  }
  // 代码块围栏只保留内容
  text = text.replaceAll(RegExp(r'^```[^\n]*$', multiLine: true), '');
  // 图片 ![alt](url) -> alt
  text = text.replaceAllMapped(
    RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  // 链接 [text](url) -> text
  text = text.replaceAllMapped(
    RegExp(r'\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  // 引用式链接 [text][id] 与定义 [id]: url
  text = text.replaceAll(RegExp(r'^\[[^\]]+\]:.*$', multiLine: true), '');
  text = text.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\[[^\]]*\]'),
    (m) => m.group(1) ?? '',
  );
  // 裸 HTML 标签
  text = text.replaceAll(RegExp(r'<[^>\n]{1,80}>'), '');
  // 标题井号
  text = text.replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '');
  // 分隔线
  text = text.replaceAll(RegExp(r'^[ \t]*([-*_])\1{2,}[ \t]*$', multiLine: true), '');
  // 引用符号
  text = text.replaceAll(RegExp(r'^>\s?', multiLine: true), '');
  // 列表符号保留层级感
  text = text.replaceAll(RegExp(r'^[ \t]*[-*+]\s+', multiLine: true), '· ');
  // 加粗 / 斜体 / 删除线
  text = text.replaceAll(RegExp(r'\*\*([^*]+)\*\*'), r'$1');
  text = text.replaceAll(RegExp(r'__([^_]+)__'), r'$1');
  text = text.replaceAll(RegExp(r'~~([^~]+)~~'), r'$1');
  text = text.replaceAll(RegExp(r'(?<![\w*])\*([^*\n]+)\*(?![\w*])'), r'$1');
  text = text.replaceAll(RegExp(r'(?<![\w_])_([^_\n]+)_(?![\w_])'), r'$1');
  // 行内代码反引号
  text = text.replaceAll(RegExp(r'`([^`\n]+)`'), r'$1');
  // 连续空行收敛
  text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return text;
}
