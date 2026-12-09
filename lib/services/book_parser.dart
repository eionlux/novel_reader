import 'dart:io';
import 'dart:math' as math;

import '../models/book.dart';
import 'chapter_parser.dart';
import 'epub_parser.dart';
import 'markdown_parser.dart';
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
    'TXT / Markdown / EPUB / MOBI / AZW3 / PDF / DOCX / ODT / FB2 / RTF / HTML';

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
      return await _fromMarkdownFile(
        decoded.text,
        path: path,
        baseName: baseName,
      );
    case 'txt':
      final decoded = decodeTextBytes(bytes);
      // 有些导入路径会把 .md 存成 .txt（系统 MIME 只报 text/plain），
      // 这里按内容补判一次，避免 Markdown 被当纯文本压平。
      if (looksLikeMarkdown(decoded.text)) {
        final md = await _fromMarkdownFile(
          decoded.text,
          path: path,
          baseName: baseName,
        );
        if (md != null) return md;
      }
      return parseBookText(decoded.text, fallbackTitle: baseName);
    case 'epub':
      try {
        final epub = await EpubParser.parse(bytes);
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

/// 判断一段纯文本是不是 Markdown：标题行、代码围栏、图片语法、引用等特征加权。
/// 只在导入时用来纠偏 `.txt` 后缀的 Markdown 文件，普通小说不会被误判。
bool looksLikeMarkdown(String text) {
  final sample = text.length > 20000 ? text.substring(0, 20000) : text;
  var headings = 0;
  var fences = 0;
  var images = 0;
  var quotes = 0;
  for (final line in sample.split('\n')) {
    if (RegExp(r'^\s{0,3}#{1,6}\s+\S').hasMatch(line)) {
      headings++;
    } else if (RegExp(r'^\s{0,3}(```|~~~)').hasMatch(line)) {
      fences++;
    } else if (RegExp(r'^\s*!\[[^\]]*\]\([^)]+\)').hasMatch(line)) {
      images++;
    } else if (RegExp(r'^\s{0,3}>\s?\S').hasMatch(line)) {
      quotes++;
    }
  }
  if (headings >= 2) return true;
  if (headings >= 1 && (fences >= 2 || images >= 1 || quotes >= 1)) return true;
  if (images >= 1 && text.contains('**')) return true;
  return false;
}

/// Markdown 书籍：按标题切章，正文保留成块（标题 / 列表 / 引用 / 代码 / 插图），
/// 阅读页按块排版，图片会真正画出来，不再用 alt 文字占位。
Future<ParsedBook?> _fromMarkdownFile(
  String raw, {
  required String path,
  required String baseName,
}) async {
  final dir = File(path).parent.path;
  final mdChapters = await parseMarkdownChapters(
    raw,
    baseDir: dir,
    fallbackTitle: baseName,
  );
  if (mdChapters.isEmpty) return null;

  final chapters = <Chapter>[];
  var acc = 0;
  for (final c in mdChapters) {
    final doc = c.doc;
    final hasImage = doc.blocks.any((b) => b.isImage);
    if (doc.plainText.trim().isEmpty && !hasImage) continue;
    chapters.add(
      Chapter(
        index: chapters.length,
        title: c.title,
        charStart: acc,
        text: doc.plainText,
        rich: doc,
      ),
    );
    acc += doc.plainText.length;
  }
  if (chapters.isEmpty) return null;

  final h1 = RegExp(r'^#\s+(.+)$', multiLine: true).firstMatch(raw);
  var title = baseName;
  if (h1 != null) {
    final t = h1.group(1)!.trim();
    if (t.isNotEmpty && t.length <= 60) title = t;
  }

  return ParsedBook(
    title: title,
    author: '佚名',
    chapters: chapters,
    charCount: acc,
  );
}

ParsedBook _fromDocument(ParsedDocument doc, String baseName) {
  final title = doc.title.isEmpty ? baseName : doc.title;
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
    final rich = raw[i].rich;
    if (rich != null && rich.blocks.isNotEmpty) {
      final text = rich.plainText;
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
          rich: rich,
        ),
      );
      acc += text.length;
      continue;
    }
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

