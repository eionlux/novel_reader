import 'dart:convert';
import 'dart:typed_data';

import 'epub_parser.dart' show RawChapter;
import 'html_text.dart';
import 'text_codec.dart';
import 'zip_reader.dart';

/// DOCX / ODT / FB2 / HTML / RTF 这类"文档型"电子书的统一产出。
/// [chapters] 为空时交给 [parseBookText] 按章节正则切分。
class ParsedDocument {
  final String title;
  final String author;
  final String text;
  final List<RawChapter>? chapters;

  const ParsedDocument({
    required this.title,
    required this.author,
    required this.text,
    this.chapters,
  });
}

String _xmlText(String s) => decodeHtmlEntities(s).trim();

String? _tagText(String xml, String tag) {
  final m = RegExp(
    '<$tag(?:\\s[^>]*)?>([\\s\\S]*?)</$tag>',
    caseSensitive: false,
  ).firstMatch(xml);
  return m == null ? null : _xmlText(m.group(1)!);
}

String _stripTags(String s) => decodeHtmlEntities(
  s.replaceAll(RegExp(r'<[^>]+>'), ''),
).trim();

// ---------------------------------------------------------------------------
// DOCX
// ---------------------------------------------------------------------------

class DocxParser {
  static ParsedDocument? parse(Uint8List bytes) {
    final zip = ZipArchive.open(bytes);
    if (zip == null) return null;
    final docKey = zip.findEntry('word/document.xml');
    if (docKey == null) return null;
    final document = zip.readText(docKey);
    if (document == null) return null;

    var title = '';
    var author = '';
    final coreKey = zip.findEntry('docProps/core.xml');
    final core = coreKey == null ? null : zip.readText(coreKey);
    if (core != null) {
      title = _tagText(core, 'dc:title') ?? '';
      author = _tagText(core, 'dc:creator') ?? _tagText(core, 'cp:lastModifiedBy') ?? '';
    }

    // 样式 ID → 标题级别
    final levels = <String, int>{};
    final stylesKey = zip.findEntry('word/styles.xml');
    final styles = stylesKey == null ? null : zip.readText(stylesKey);
    if (styles != null) {
      for (final m in RegExp(
        r'<w:style\b([^>]*)>([\s\S]*?)</w:style>',
      ).allMatches(styles)) {
        final attrs = m.group(1)!;
        final body = m.group(2)!;
        final id = RegExp(r'w:styleId="([^"]+)"').firstMatch(attrs)?.group(1);
        if (id == null) continue;
        final name =
            RegExp(r'<w:name\s+w:val="([^"]+)"').firstMatch(body)?.group(1) ??
                '';
        final lower = name.toLowerCase();
        final isHeading =
            lower.startsWith('heading') ||
            lower.startsWith('标题') ||
            lower == 'title' ||
            RegExp(r'^\d+$').hasMatch(lower) && body.contains('w:outlineLvl');
        if (!isHeading) continue;
        var level = 1;
        final outline = RegExp(
          r'<w:outlineLvl\s+w:val="(\d)"',
        ).firstMatch(body);
        if (outline != null) {
          level = int.parse(outline.group(1)!) + 1;
        } else {
          final digit = RegExp(r'(\d)\s*$').firstMatch(lower);
          if (digit != null) level = int.parse(digit.group(1)!);
        }
        if (lower == 'title') level = 0;
        levels[id] = level;
      }
    }

    final paras = <({int level, String text})>[];
    final paraPattern = RegExp(
      r'<w:p(?:\s[^>]*)?>([\s\S]*?)</w:p>|<w:p(?:\s[^>]*)?/>',
    );
    for (final m in paraPattern.allMatches(document)) {
      final body = m.group(1) ?? '';
      var level = 0;
      final style = RegExp(r'<w:pStyle\s+w:val="([^"]+)"').firstMatch(body);
      if (style != null) level = levels[style.group(1)!] ?? 0;
      if (level == 0) {
        final outline = RegExp(
          r'<w:outlineLvl\s+w:val="(\d)"',
        ).firstMatch(body);
        if (outline != null) level = int.parse(outline.group(1)!) + 1;
      }
      final text = _docxParagraph(body);
      if (text.isEmpty) continue;
      paras.add((level: level, text: text));
    }
    if (paras.isEmpty) return null;
    return _groupParagraphs(title, author, paras);
  }

  static String _docxParagraph(String body) {
    final out = StringBuffer();
    final token = RegExp(
      r'<w:t(?:\s[^>]*)?>([\s\S]*?)</w:t>|<w:tab/>|<w:br(?:\s[^>]*)?/>|<w:cr/>|<w:noBreakHyphen/>|<w:sym\b[^>]*w:char="([0-9A-Fa-f]+)"',
    );
    // 删除线 / 隐藏文字不进正文
    final visible = body
        .replaceAll(RegExp(r'<w:del\b[\s\S]*?</w:del>'), '')
        .replaceAll(RegExp(r'<w:instrText\b[\s\S]*?</w:instrText>'), '');
    for (final m in token.allMatches(visible)) {
      final t = m.group(0)!;
      if (t.startsWith('<w:t')) {
        out.write(_xmlText(m.group(1) ?? '').replaceAll(RegExp(r'\s+'), ' '));
      } else if (t.startsWith('<w:tab')) {
        out.write('\t');
      } else if (t.startsWith('<w:br') || t.startsWith('<w:cr')) {
        out.write('\n');
      } else if (t.startsWith('<w:noBreakHyphen')) {
        out.write('-');
      } else if (t.startsWith('<w:sym')) {
        final code = int.tryParse(m.group(2) ?? '', radix: 16);
        out.write(code == null ? '' : String.fromCharCode(code));
      }
    }
    var text = out.toString().trim();
    if (text.isNotEmpty && body.contains('<w:numPr')) text = '• $text';
    return text;
  }
}

// ---------------------------------------------------------------------------
// ODT
// ---------------------------------------------------------------------------

class OdtParser {
  static ParsedDocument? parse(Uint8List bytes) {
    final zip = ZipArchive.open(bytes);
    if (zip == null) return null;
    final contentKey = zip.findEntry('content.xml');
    final content = contentKey == null ? null : zip.readText(contentKey);
    if (content == null) return null;

    var title = '';
    var author = '';
    final metaKey = zip.findEntry('meta.xml');
    final meta = metaKey == null ? null : zip.readText(metaKey);
    if (meta != null) {
      title = _tagText(meta, 'dc:title') ?? '';
      author =
          _tagText(meta, 'meta:initial-creator') ??
          _tagText(meta, 'dc:creator') ??
          '';
    }

    final paras = <({int level, String text})>[];
    final pattern = RegExp(
      r'<text:(p|h)\b([^>]*)>([\s\S]*?)</text:\1>',
    );
    for (final m in pattern.allMatches(content)) {
      final isHeading = m.group(1) == 'h';
      var level = 0;
      if (isHeading) {
        final lv = RegExp(r'text:outline-level="(\d)"').firstMatch(m.group(2)!);
        level = lv == null ? 1 : int.parse(lv.group(1)!);
      }
      final text = _odtText(m.group(3)!);
      if (text.isEmpty) continue;
      paras.add((level: level, text: text));
    }
    if (paras.isEmpty) return null;
    return _groupParagraphs(title, author, paras);
  }

  static String _odtText(String inner) {
    var s = inner
        .replaceAll(RegExp(r'<text:note\b[\s\S]*?</text:note>'), '')
        .replaceAll(RegExp(r'<text:line-break\s*/?>'), '\n')
        .replaceAll(RegExp(r'<text:tab\s*/?>'), '\t')
        .replaceAll(RegExp(r'<text:s(?:\s[^>]*)?/>'), ' ')
        .replaceAllMapped(
          RegExp(r'<text:s text:c="(\d+)"\s*/>'),
          (m) => ' ' * (int.parse(m.group(1)!) + 1),
        )
        .replaceAll(RegExp(r'</table:table-cell>'), '\t')
        .replaceAll(RegExp(r'</table:table-row>'), '\n');
    return htmlToText(s).trim();
  }
}

/// 把带标题级别的段落列表切成章节（DOCX / ODT 共用）
ParsedDocument? _groupParagraphs(
  String title,
  String author,
  List<({int level, String text})> paras,
) {
  final headings = paras.where((p) => p.level > 0).toList();
  if (headings.length < 2) {
    return ParsedDocument(
      title: title,
      author: author,
      text: paras.map((p) => p.text).join('\n'),
    );
  }
  final minLevel = headings.map((p) => p.level).reduce((a, b) => a < b ? a : b);
  final chapters = <RawChapter>[];
  final buffer = <String>[];
  var pendingTitle = '';
  for (final p in paras) {
    if (p.level >= minLevel && p.level > 0) {
      if (buffer.isNotEmpty) {
        chapters.add(RawChapter(pendingTitle, buffer.join('\n')));
        buffer.clear();
      }
      pendingTitle = p.text;
    } else {
      buffer.add(p.text);
    }
  }
  if (buffer.isNotEmpty) chapters.add(RawChapter(pendingTitle, buffer.join('\n')));
  if (chapters.isEmpty) return null;
  return ParsedDocument(title: title, author: author, text: '', chapters: chapters);
}

// ---------------------------------------------------------------------------
// FB2
// ---------------------------------------------------------------------------

class Fb2Parser {
  static ParsedDocument? parse(Uint8List bytes) {
    final xml = decodeTextBytes(bytes).text;
    if (!xml.contains('<FictionBook')) return null;

    var title = '';
    var author = '';
    final titleInfo = RegExp(
      r'<title-info>([\s\S]*?)</title-info>',
    ).firstMatch(xml)?.group(1);
    if (titleInfo != null) {
      final bookTitle = RegExp(
        r'<book-title>([\s\S]*?)</book-title>',
      ).firstMatch(titleInfo);
      if (bookTitle != null) title = _stripTags(bookTitle.group(1)!);
      final a = RegExp(r'<author>([\s\S]*?)</author>').firstMatch(titleInfo);
      if (a != null) {
        final first = _tagText(a.group(1)!, 'first-name') ?? '';
        final last = _tagText(a.group(1)!, 'last-name') ?? '';
        author = '$first $last'.trim();
      }
    }

    final bodies = RegExp(
      r'<body\b([^>]*)>([\s\S]*?)</body>',
    ).allMatches(xml).where((m) => !m.group(1)!.contains('name="notes"'));
    final body = bodies.isEmpty ? null : bodies.first.group(2)!;
    if (body == null) return null;

    // 顶层 section → 章节；section 内首个 <title> 为章节名
    final sections = _topLevelSections(body);
    final chapters = <RawChapter>[];
    if (sections.length >= 2) {
      for (final sec in sections) {
        final titleMatch = RegExp(
          r'<title>([\s\S]*?)</title>',
        ).firstMatch(sec);
        var name = titleMatch == null ? '' : _fb2Text(titleMatch.group(1)!);
        name = name.replaceAll('\n', ' ').trim();
        final rest = titleMatch == null
            ? sec
            : sec.replaceFirst(titleMatch.group(0)!, '');
        final text = _fb2Text(rest);
        if (text.trim().isEmpty && name.isEmpty) continue;
        chapters.add(RawChapter(name, text));
      }
    }
    if (chapters.length >= 2) {
      return ParsedDocument(title: title, author: author, text: '', chapters: chapters);
    }
    return ParsedDocument(
      title: title,
      author: author,
      text: _fb2Text(body),
    );
  }

  static List<String> _topLevelSections(String body) {
    final out = <String>[];
    final tag = RegExp(r'<(/?)section\b[^>]*>');
    var depth = 0;
    var start = -1;
    for (final m in tag.allMatches(body)) {
      if (m.group(1) == '/') {
        depth--;
        if (depth == 0 && start >= 0) {
          out.add(body.substring(start, m.start));
          start = -1;
        }
      } else {
        if (depth == 0) start = m.end;
        depth++;
      }
    }
    return out;
  }

  static String _fb2Text(String s) {
    var t = s
        .replaceAll(RegExp(r'<empty-line\s*/?>'), '\n\n')
        .replaceAll(RegExp(r'</title>'), '\n')
        .replaceAll(RegExp(r'</section>'), '\n\n')
        .replaceAll(RegExp(r'</p>'), '\n')
        .replaceAll(RegExp(r'</td>'), '\t')
        .replaceAll(RegExp(r'</tr>'), '\n');
    return htmlToText(t).trim();
  }
}

// ---------------------------------------------------------------------------
// HTML
// ---------------------------------------------------------------------------

class HtmlBookParser {
  static ParsedDocument? parse(Uint8List bytes) {
    final html = decodeTextBytes(bytes).text;
    final title = _tagText(html, 'title') ?? extractHtmlTitle(html) ?? '';
    final text = htmlToText(html).trim();
    if (text.isEmpty) return null;
    return ParsedDocument(title: title, author: '', text: text);
  }
}

// ---------------------------------------------------------------------------
// RTF
// ---------------------------------------------------------------------------

class RtfParser {
  static const _skipDestinations = {
    'fonttbl', 'colortbl', 'stylesheet', 'info', 'pict', 'object', 'themedata',
    'colorschememapping', 'latentstyles', 'datastore', 'xmlnstbl', 'rsidtbl',
    'listtable', 'listoverridetable', 'generator', 'header', 'footer',
    'headerf', 'headerl', 'headerr', 'footerf', 'footerl', 'footerr',
    'footnote', 'annotation', 'fldinst', 'ftnsep', 'ftnsepc', 'aftnsep',
    'aftnsepc', 'pntext', 'pansto', 'pantable', 'nesttableprops', 'bkmkstart',
    'bkmkend', 'wgrffmtfilter', 'shp', 'shpinst', 'sp', 'sn', 'sv', 'template',
    'listtext', 'pictext'
  };

  static const _symbols = {
    '~': ' ', '_': '-', '-': '', '{': '{', '}': '}', '\\': '\\',
  };

  static ParsedDocument? parse(Uint8List bytes) {
    final rtf = latin1.decode(bytes, allowInvalid: true);
    if (!rtf.startsWith('{\\rtf')) return null;
    final text = _convert(rtf);
    if (text.trim().isEmpty) return null;
    final title = RegExp(r'\\title\s+(?:\{\)|\{([^\n}]*)\}|([^\s\\{}]+))')
        .firstMatch(rtf);
    final t = (title?.group(1) ?? title?.group(2) ?? '').trim();
    return ParsedDocument(
      title: t,
      author: '',
      text: text,
    );
  }

  static String _convert(String rtf) {
    final out = StringBuffer();
    final stateStack = <({int uc, int cp, bool skip})>[];
    var uc = 1;
    var cp = 1252;
    var skip = false;
    var skipChars = 0;
    var byteBuf = <int>[];
    final n = rtf.length;

    void flush() {
      if (byteBuf.isEmpty) return;
      out.write(_decodeCp(byteBuf, cp));
      byteBuf = [];
    }

    void write(String s) {
      if (skip) return;
      flush();
      out.write(s);
    }

    var i = 0;
    while (i < n) {
      final c = rtf[i];
      if (c == '{') {
        stateStack.add((uc: uc, cp: cp, skip: skip));
        i++;
        continue;
      }
      if (c == '}') {
        flush();
        if (stateStack.isNotEmpty) {
          final s = stateStack.removeLast();
          uc = s.uc;
          cp = s.cp;
          skip = s.skip;
        }
        i++;
        continue;
      }
      if (c == '\\') {
        i++;
        if (i >= n) break;
        final d = rtf[i];
        if (d == '\'') {
          final hex = rtf.substring(i + 1, (i + 3).clamp(0, n));
          final v = int.tryParse(hex, radix: 16);
          i += 3;
          if (skipChars > 0) {
            skipChars--;
            continue;
          }
          if (!skip && v != null) byteBuf.add(v);
          continue;
        }
        if (!_isLetter(d)) {
          // 符号控制词 \{ \} \\ \~ \_ \-
          i++;
          if (skipChars > 0) {
            skipChars--;
            continue;
          }
          final s = _symbols[d];
          if (s != null) write(s);
          continue;
        }
        var j = i;
        while (j < n && _isLetter(rtf[j])) {
          j++;
        }
        final word = rtf.substring(i, j);
        var param = 0;
        var hasParam = false;
        if (j < n && (rtf[j] == '-' || _isDigit(rtf[j]))) {
          var k = j + 1;
          while (k < n && _isDigit(rtf[k])) {
            k++;
          }
          param = int.tryParse(rtf.substring(j, k)) ?? 0;
          hasParam = true;
          j = k;
        }
        if (j < n && rtf[j] == ' ') j++;
        i = j;
        if (skipChars > 0 && word != 'uc' && word != 'u') {
          skipChars--;
          continue;
        }
        switch (word) {
          case 'par':
          case 'line':
          case 'sect':
          case 'page':
          case 'column':
            write('\n');
          case 'tab':
            write('\t');
          case 'emdash':
            write('—');
          case 'endash':
            write('–');
          case 'lquote':
            write('‘');
          case 'rquote':
            write('’');
          case 'ldquo':
            write('“');
          case 'rdquo':
            write('”');
          case 'bullet':
            write('•');
          case 'uc':
            uc = hasParam ? param : 1;
          case 'ansicpg':
            flush();
            cp = hasParam ? param : 1252;
          case 'u':
            if (!skip && hasParam) {
              final code = param < 0 ? param + 65536 : param;
              write(String.fromCharCode(code));
              skipChars = uc;
            }
          default:
            if (_skipDestinations.contains(word)) skip = true;
        }
        continue;
      }
      // 普通字符
      i++;
      if (c == '\n' || c == '\r') continue;
      if (skipChars > 0) {
        skipChars--;
        continue;
      }
      if (skip) continue;
      if (c.codeUnitAt(0) < 0x80) {
        byteBuf.add(c.codeUnitAt(0));
      } else {
        write(c);
      }
    }
    flush();
    return out.toString().replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }

  static bool _isLetter(String c) {
    final v = c.codeUnitAt(0);
    return (v >= 0x61 && v <= 0x7A) || (v >= 0x41 && v <= 0x5A);
  }

  static bool _isDigit(String c) {
    final v = c.codeUnitAt(0);
    return v >= 0x30 && v <= 0x39;
  }

  static const _cp1252 = {
    0x80: '€', 0x82: '‚', 0x83: 'ƒ', 0x84: '„', 0x85: '…', 0x86: '†',
    0x87: '‡', 0x88: 'ˆ', 0x89: '‰', 0x8A: 'Š', 0x8B: '‹', 0x8C: 'Œ',
    0x8E: 'Ž', 0x91: '‘', 0x92: '’', 0x93: '“', 0x94: '”', 0x95: '•',
    0x96: '–', 0x97: '—', 0x98: '˜', 0x99: '™', 0x9A: 'š', 0x9B: '›',
    0x9C: 'œ', 0x9E: 'ž', 0x9F: 'Ÿ',
  };

  static String _decodeCp(List<int> bytes, int cp) {
    if (cp == 65001) return utf8.decode(bytes, allowMalformed: true);
    if (cp == 1252 || cp == 0) {
      final sb = StringBuffer();
      for (final b in bytes) {
        sb.write(_cp1252[b] ?? String.fromCharCode(b));
      }
      return sb.toString();
    }
    if (cp == 936 || cp == 950 || cp == 932 || cp == 949 || cp == 54936) {
      return decodeTextBytes(Uint8List.fromList(bytes)).text;
    }
    return latin1.decode(bytes, allowInvalid: true);
  }
}
