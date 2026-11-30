import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'html_text.dart';
import 'text_codec.dart';

/// 纯 Dart 的 PDF 文字提取（零第三方依赖）。
///
/// 覆盖：经典 xref 表 / xref 流 / 混合引用、对象流（ObjStm）、FlateDecode
/// （含 PNG 预测器）、ASCIIHex / ASCII85、简单字体与 Type0 字体的 ToUnicode、
/// /Differences 字形名、书签（/Outlines）转章节。扫描件与加密文件返回 null。
class PdfTextResult {
  final String title;
  final String author;

  /// 每页已合并成段落的正文
  final List<String> pages;

  /// 书签：(标题, 起始页索引, 层级)
  final List<({String title, int page, int level})> outline;

  const PdfTextResult({
    required this.title,
    required this.author,
    required this.pages,
    required this.outline,
  });
}

PdfTextResult? extractPdfText(Uint8List bytes, {void Function(String)? log}) {
  try {
    return _PdfDocument(bytes, log: log).extract();
  } catch (e) {
    log?.call('异常: $e');
    return null;
  }
}

/// 只数页数，用于扫描版 PDF（没有文字层，但页数是真实的）。
int? countPdfPages(Uint8List bytes) {
  try {
    return _PdfDocument(bytes).pageCount();
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// 对象模型
// ---------------------------------------------------------------------------

class _Ref {
  final int num;
  const _Ref(this.num);
  @override
  String toString() => '$num R';
}

class _PdfString {
  final Uint8List bytes;
  const _PdfString(this.bytes);

  String get text {
    final b = bytes;
    if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
      final n = (b.length - 2) ~/ 2;
      final units = Uint16List(n);
      for (var i = 0; i < n; i++) {
        units[i] = (b[2 + i * 2] << 8) | b[3 + i * 2];
      }
      return String.fromCharCodes(units);
    }
    if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
      return utf8.decode(b.sublist(3), allowMalformed: true);
    }
    return decodeTextBytes(b).text;
  }
}

class _PdfStream {
  final Map<String, dynamic> dict;
  final Uint8List raw;
  const _PdfStream(this.dict, this.raw);
}

class _Pending {
  final int offset;
  const _Pending(this.offset);
}

class _ArrayStart {
  const _ArrayStart();
}

bool _isWs(int c) =>
    c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0x00 || c == 0x0C;

bool _isDelimiter(int c) =>
    c == 0x28 ||
    c == 0x29 ||
    c == 0x3C ||
    c == 0x3E ||
    c == 0x5B ||
    c == 0x5D ||
    c == 0x7B ||
    c == 0x7D ||
    c == 0x2F ||
    c == 0x25;

bool _isRegular(int c) => c > 0x20 && c < 0x7F && !_isDelimiter(c);

int _hexVal(int c) {
  if (c >= 0x30 && c <= 0x39) return c - 0x30;
  if (c >= 0x41 && c <= 0x46) return c - 0x41 + 10;
  if (c >= 0x61 && c <= 0x66) return c - 0x61 + 10;
  return -1;
}

/// (字符串, 新位置)
(int, _PdfString) _readLiteralString(Uint8List b, int pos) {
  pos++;
  final out = BytesBuilder();
  var depth = 0;
  while (pos < b.length) {
    final c = b[pos++];
    if (c == 0x5C) {
      if (pos >= b.length) break;
      final e = b[pos++];
      switch (e) {
        case 0x6E:
          out.addByte(0x0A);
        case 0x72:
          out.addByte(0x0D);
        case 0x74:
          out.addByte(0x09);
        case 0x62:
          out.addByte(0x08);
        case 0x66:
          out.addByte(0x0C);
        case 0x0A:
          break;
        case 0x0D:
          if (pos < b.length && b[pos] == 0x0A) pos++;
        default:
          if (e >= 0x30 && e <= 0x37) {
            var v = e - 0x30;
            var k = 1;
            while (k < 3 &&
                pos < b.length &&
                b[pos] >= 0x30 &&
                b[pos] <= 0x37) {
              v = v * 8 + (b[pos++] - 0x30);
              k++;
            }
            out.addByte(v & 0xFF);
          } else {
            out.addByte(e);
          }
      }
    } else if (c == 0x28) {
      depth++;
      out.addByte(c);
    } else if (c == 0x29) {
      if (depth == 0) break;
      depth--;
      out.addByte(c);
    } else {
      out.addByte(c);
    }
  }
  return (pos, _PdfString(out.toBytes()));
}

(int, _PdfString) _readHexString(Uint8List b, int pos) {
  pos++;
  final out = BytesBuilder();
  var hi = -1;
  while (pos < b.length && b[pos] != 0x3E) {
    final v = _hexVal(b[pos]);
    if (v >= 0) {
      if (hi < 0) {
        hi = v;
      } else {
        out.addByte((hi << 4) | v);
        hi = -1;
      }
    }
    pos++;
  }
  if (hi >= 0) out.addByte(hi << 4);
  pos++;
  return (pos, _PdfString(out.toBytes()));
}

// ---------------------------------------------------------------------------
// 对象语法解析
// ---------------------------------------------------------------------------

class _Parser {
  final Uint8List b;
  int pos;
  _Parser(this.b, [this.pos = 0]);

  void skipWs() {
    while (pos < b.length) {
      final c = b[pos];
      if (c == 0x25) {
        while (pos < b.length && b[pos] != 0x0A && b[pos] != 0x0D) {
          pos++;
        }
      } else if (_isWs(c)) {
        pos++;
      } else {
        break;
      }
    }
  }

  bool consumeWord(String word) {
    if (pos + word.length > b.length) return false;
    for (var i = 0; i < word.length; i++) {
      if (b[pos + i] != word.codeUnitAt(i)) return false;
    }
    final after = pos + word.length;
    if (after < b.length && _isRegular(b[after])) return false;
    pos = after;
    return true;
  }

  int? readInt() {
    final start = pos;
    while (pos < b.length && b[pos] >= 0x30 && b[pos] <= 0x39) {
      pos++;
    }
    if (pos == start) return null;
    var v = 0;
    for (var i = start; i < pos; i++) {
      v = v * 10 + (b[i] - 0x30);
      if (v > 1e15) break;
    }
    return v;
  }

  /// 读 "12 0 obj" 头，成功返回对象号
  int? objectHeader() {
    final save = pos;
    final n = readInt();
    if (n == null) return null;
    skipWs();
    final g = readInt();
    if (g == null) {
      pos = save;
      return null;
    }
    skipWs();
    if (!consumeWord('obj')) {
      pos = save;
      return null;
    }
    return n;
  }

  dynamic parse() {
    skipWs();
    if (pos >= b.length) return null;
    final c = b[pos];
    switch (c) {
      case 0x3C:
        if (pos + 1 < b.length && b[pos + 1] == 0x3C) return dict();
        final (p, s) = _readHexString(b, pos);
        pos = p;
        return s;
      case 0x5B:
        return array();
      case 0x28:
        final (p, s) = _readLiteralString(b, pos);
        pos = p;
        return s;
      case 0x2F:
        return name();
      default:
        return numberOrRef() ?? keyword();
    }
  }

  dynamic numberOrRef() {
    final c = pos < b.length ? b[pos] : -1;
    final isNum = (c >= 0x30 && c <= 0x39) || c == 0x2B || c == 0x2D || c == 0x2E;
    if (!isNum) return null;
    final start = pos;
    if (b[pos] == 0x2B || b[pos] == 0x2D) pos++;
    var isDouble = false;
    while (pos < b.length) {
      final ch = b[pos];
      if (ch == 0x2E) {
        isDouble = true;
        pos++;
      } else if (ch >= 0x30 && ch <= 0x39) {
        pos++;
      } else {
        break;
      }
    }
    final text = String.fromCharCodes(b, start, pos);
    final num value = isDouble
        ? (double.tryParse(text) ?? 0.0)
        : (int.tryParse(text) ?? 0);
    if (!isDouble) {
      final save = pos;
      skipWs();
      final gen = readInt();
      if (gen != null) {
        skipWs();
        if (pos < b.length &&
            b[pos] == 0x52 &&
            (pos + 1 >= b.length || !_isRegular(b[pos + 1]))) {
          pos++;
          return _Ref(value as int);
        }
      }
      pos = save;
    }
    return value;
  }

  String name() {
    pos++; // '/'
    final out = <int>[];
    while (pos < b.length && _isRegular(b[pos])) {
      if (b[pos] == 0x23 && pos + 2 < b.length) {
        final hi = _hexVal(b[pos + 1]);
        final lo = _hexVal(b[pos + 2]);
        if (hi >= 0 && lo >= 0) {
          out.add((hi << 4) | lo);
          pos += 3;
          continue;
        }
      }
      out.add(b[pos++]);
    }
    return String.fromCharCodes(out);
  }

  String keyword() {
    final start = pos;
    while (pos < b.length && _isRegular(b[pos])) {
      pos++;
    }
    if (pos == start) pos++;
    return String.fromCharCodes(b, start, pos);
  }

  Map<String, dynamic> dict() {
    pos += 2;
    final map = <String, dynamic>{};
    while (true) {
      skipWs();
      if (pos >= b.length) break;
      if (b[pos] == 0x3E && pos + 1 < b.length && b[pos + 1] == 0x3E) {
        pos += 2;
        break;
      }
      if (b[pos] != 0x2F) break;
      final key = name();
      skipWs();
      if (pos < b.length && b[pos] == 0x3E) {
        map[key] = null;
        continue;
      }
      map[key] = parse();
    }
    return map;
  }

  List<dynamic> array() {
    pos++;
    final list = <dynamic>[];
    while (true) {
      skipWs();
      if (pos >= b.length) break;
      if (b[pos] == 0x5D) {
        pos++;
        break;
      }
      list.add(parse());
    }
    return list;
  }
}

// ---------------------------------------------------------------------------
// 内容流词法
// ---------------------------------------------------------------------------

/// 返回 (值, 类型)：0 操作数，1 '['，2 ']'，3 操作符
typedef _Tok = (dynamic, int);

class _ContentLexer {
  final Uint8List b;
  int pos = 0;
  _ContentLexer(this.b);

  void _ws() {
    while (pos < b.length) {
      final c = b[pos];
      if (c == 0x25) {
        while (pos < b.length && b[pos] != 0x0A && b[pos] != 0x0D) {
          pos++;
        }
      } else if (_isWs(c)) {
        pos++;
      } else {
        break;
      }
    }
  }

  /// 跳过 pos 处的 `<< ... >>`（含嵌套、字符串、十六进制串）
  void _skipDict() {
    var depth = 0;
    while (pos < b.length) {
      final c = b[pos];
      if (c == 0x3C && pos + 1 < b.length && b[pos + 1] == 0x3C) {
        depth++;
        pos += 2;
      } else if (c == 0x3E && pos + 1 < b.length && b[pos + 1] == 0x3E) {
        depth--;
        pos += 2;
        if (depth <= 0) return;
      } else if (c == 0x28) {
        final (p, _) = _readLiteralString(b, pos);
        pos = p;
      } else if (c == 0x3C) {
        pos++;
        while (pos < b.length && b[pos] != 0x3E) {
          pos++;
        }
        pos++;
      } else {
        pos++;
      }
    }
  }

  /// 跳过内联图像：`BI ... ID <binary> EI`
  void skipInlineImage() {
    var i = pos;
    while (i + 3 <= b.length) {
      if (b[i] == 0x49 && b[i + 1] == 0x44 && _isWs(b[i + 2])) break;
      i++;
    }
    i += 3;
    while (i < b.length && _isWs(b[i])) {
      i++;
    }
    while (i + 2 <= b.length) {
      if (b[i] == 0x45 &&
          b[i + 1] == 0x49 &&
          (i + 2 >= b.length || !_isRegular(b[i + 2]))) {
        i += 2;
        break;
      }
      i++;
    }
    pos = i;
  }

  _Tok? next() {
    _ws();
    if (pos >= b.length) return null;
    final c = b[pos];
    if (c == 0x5B) {
      pos++;
      return (null, 1);
    }
    if (c == 0x5D) {
      pos++;
      return (null, 2);
    }
    if (c == 0x28) {
      final (p, s) = _readLiteralString(b, pos);
      pos = p;
      return (s.bytes, 0);
    }
    if (c == 0x3C) {
      if (pos + 1 < b.length && b[pos + 1] == 0x3C) {
        // 标记内容属性字典 <</MCID 0>> 等，整体跳过
        _skipDict();
        return (null, 0);
      }
      final (p, s) = _readHexString(b, pos);
      pos = p;
      return (s.bytes, 0);
    }
    if (c == 0x2F) {
      final p = _Parser(b, pos);
      final n = p.name();
      pos = p.pos;
      return (n, 0);
    }
    final isNum = (c >= 0x30 && c <= 0x39) || c == 0x2B || c == 0x2D || c == 0x2E;
    if (isNum) {
      final p = _Parser(b, pos);
      final v = p.numberOrRef();
      pos = p.pos;
      return (v, 0);
    }
    final p = _Parser(b, pos);
    final k = p.keyword();
    pos = p.pos;
    return (k, 3);
  }
}

// ---------------------------------------------------------------------------
// 字体
// ---------------------------------------------------------------------------

class _Font {
  final Map<int, String> toUnicode = {};
  final Map<int, String> differences = {};
  bool twoByte = false;
  bool cjk = false;
}

const _winAnsi = <int, String>{
  0x80: '€', 0x82: '‚', 0x83: 'ƒ', 0x84: '„', 0x85: '…', 0x86: '†',
  0x87: '‡', 0x88: 'ˆ', 0x89: '‰', 0x8A: 'Š', 0x8B: '‹', 0x8C: 'Œ',
  0x8E: 'Ž', 0x91: '‘', 0x92: '’', 0x93: '“', 0x94: '”', 0x95: '•',
  0x96: '–', 0x97: '—', 0x98: '˜', 0x99: '™', 0x9A: 'š', 0x9B: '›',
  0x9C: 'œ', 0x9E: 'ž', 0x9F: 'Ÿ', 0xA0: ' ',
};

const _glyphNames = <String, String>{
  'space': ' ', 'nbsp': ' ', 'hyphen': '-', 'emdash': '—', 'endash': '–',
  'ellipsis': '…', 'bullet': '•', 'periodcentered': '·', 'quotedblleft': '“',
  'quotedblright': '”', 'quoteleft': '‘', 'quoteright': '’',
  'quotesingle': "'", 'quotedbl': '"', 'quotesinglbase': '‚',
  'quotedblbase': '„', 'perthousand': '‰', 'ampersand': '&',
  'period': '.', 'comma': ',', 'colon': ':', 'semicolon': ';',
  'question': '?', 'exclam': '!', 'parenleft': '(', 'parenright': ')',
  'bracketleft': '[', 'bracketright': ']', 'braceleft': '{',
  'braceright': '}', 'slash': '/', 'backslash': '\\', 'less': '<',
  'greater': '>', 'equal': '=', 'plus': '+', 'minus': '−',
  'asterisk': '*', 'percent': '%', 'numbersign': '#', 'at': '@',
  'dollar': '\$', 'underscore': '_', 'bar': '|', 'circumflex': '^',
  'tilde': '~', 'grave': '`', 'zero': '0', 'one': '1', 'two': '2',
  'three': '3', 'four': '4', 'five': '5', 'six': '6', 'seven': '7',
  'eight': '8', 'nine': '9', 'fi': 'fi', 'fl': 'fl',
};

String _glyphName(String name) {
  final direct = _glyphNames[name];
  if (direct != null) return direct;
  if (name.length == 1) return name;
  // uni4E00 / u4E2D / aXX 形式的字形名直接携带码位
  final m = RegExp(r'^(?:uni|u)([0-9A-Fa-f]{4,6})$').firstMatch(name);
  if (m != null) {
    final cp = int.tryParse(m.group(1)!, radix: 16);
    if (cp != null && cp > 0 && cp < 0x110000) return String.fromCharCode(cp);
  }
  return '';
}

// ---------------------------------------------------------------------------
// 文档
// ---------------------------------------------------------------------------

class _PdfDocument {
  final Uint8List b;
  final void Function(String)? _log;
  final Map<int, dynamic> objects = {};
  final Map<String, dynamic> trailer = {};
  final Map<String, _Font> _fontCache = {};
  final Map<String, int> _pageIndex = {};
  final Map<String, int> _namedCache = {};
  final Set<int> _loadedStm = {};
  final Map<int, int> _compressedIn = {};
  bool _encrypted = false;

  _PdfDocument(this.b, {void Function(String)? log}) : _log = log;

  dynamic resolve(dynamic v) {
    var cur = v;
    var guard = 0;
    while (cur is _Ref && guard++ < 8) {
      var o = objects[cur.num];
      if (o == null && _compressedIn.containsKey(cur.num)) {
        _loadObjStm(_compressedIn[cur.num]!);
        o = objects[cur.num];
      }
      if (o is _Pending) {
        o = _parseObjectAt(o.offset);
        objects[cur.num] = o;
      }
      cur = o;
    }
    return cur;
  }

  /// 仅统计页数（扫描版 / 仅加密不拦阅读的 PDF 用）
  int? pageCount() {
    _buildXref();
    if (objects.isEmpty) return null;
    var root = resolve(trailer['Root']);
    if (root is! Map) root = _findObjectByType('Catalog');
    final pages = <Map<dynamic, dynamic>>[];
    if (root is Map) {
      _collectPages(resolve(root['Pages']), pages, {}, 0);
    }
    if (pages.isEmpty) {
      for (final key in (objects.keys.toList()..sort())) {
        final obj = resolve(objects[key]);
        if (obj is Map && resolve(obj['Type']) == 'Page') pages.add(obj);
      }
    }
    return pages.isEmpty ? null : pages.length;
  }

  PdfTextResult? extract() {    final sw = Stopwatch()..start();
    _buildXref();
    _log?.call('xref 耗时 ${sw.elapsedMilliseconds}ms');
    if (_encrypted || objects.isEmpty) return null;
    var root = resolve(trailer['Root']);
    if (root is! Map) {
      // 有些 PDF 的 trailer 没有 Root，直接扫对象找 /Type /Catalog
      root = _findObjectByType('Catalog');
      _log?.call('Root 兜底: ${root == null ? '未找到 Catalog' : '扫到 Catalog'}');
    }

    var title = '';
    var author = '';
    final info = resolve(trailer['Info']);
    if (info is Map) {
      final t = resolve(info['Title']);
      final a = resolve(info['Author']);
      if (t is _PdfString) title = t.text.trim();
      if (a is _PdfString) author = a.text.trim();
    }
    if (title.isEmpty && root is Map) title = _xmpTitle(root) ?? '';

    final pages = <Map<dynamic, dynamic>>[];
    if (root is Map) {
      _collectPages(resolve(root['Pages']), pages, {}, 0);
    }
    if (pages.isEmpty) {
      // 页面树也坏了：按对象号把 /Type /Page 一个个捡出来
      final keys = objects.keys.toList()..sort();
      for (final key in keys) {
        final obj = resolve(objects[key]);
        if (obj is Map && resolve(obj['Type']) == 'Page') {
          _pageIndex['r$key'] = pages.length;
          pages.add(Map<dynamic, dynamic>.from(obj));
        }
      }
      if (pages.isNotEmpty) _log?.call('页面树兜底: ${pages.length} 页');
    }
    _log?.call('pages=${pages.length}');
    if (pages.isEmpty) return null;

    final pageTexts = <String>[];
    var withText = 0;
    for (final page in pages) {
      final t0 = sw.elapsedMilliseconds;
      final text = joinPdfLines(_pageText(page));
      if (sw.elapsedMilliseconds - t0 > 300) {
        _log?.call('第 ${pageTexts.length + 1} 页耗时 ${sw.elapsedMilliseconds - t0}ms');
      }
      if (text.trim().length > 10) withText++;
      pageTexts.add(text);
    }
    _log?.call('withText=$withText');
    if (withText == 0) return null;
    // 封面有文字、正文全是扫描图：不能当文字版 PDF，否则只会显示一张封面。
    // 6 页以上而带文字的页面不足 20% 时，按扫描版交给原页渲染。
    if (pages.length >= 6 &&
        (withText <= 1 || withText * 5 < pages.length)) {
      _log?.call('文字层只覆盖 $withText/${pages.length} 页，按扫描版处理');
      return null;
    }

    final outline = <({String title, int page, int level})>[];
    if (root is Map) {
      final outlines = resolve(root['Outlines']);
      if (outlines is Map) {
        _collectOutline(resolve(outlines['First']), outline, 0, 0);
      }
    }

    return PdfTextResult(
      title: title,
      author: author,
      pages: pageTexts,
      outline: outline,
    );
  }

  /// 遍历所有对象，返回第一个指定 /Type 的字典
  Map<dynamic, dynamic>? _findObjectByType(String type) {
    final keys = objects.keys.toList()..sort();
    for (final key in keys) {
      final obj = resolve(objects[key]);
      if (obj is Map && resolve(obj['Type']) == type) return obj;
    }
    return null;
  }

  String? _xmpTitle(Map root) {
    final meta = resolve(root['Metadata']);
    if (meta is _PdfStream) {
      final xml = utf8.decode(decodeStream(meta), allowMalformed: true);
      final m = RegExp(
        r'<dc:title>[\s\S]*?<rdf:li[^>]*>([\s\S]*?)</rdf:li>',
      ).firstMatch(xml);
      final t = m?.group(1)?.trim();
      if (t != null && t.isNotEmpty) return decodeHtmlEntities(t);
    }
    return null;
  }

  // ---- xref --------------------------------------------------------------

  void _buildXref() {
    var offset = _startXref();
    final seen = <int>{};
    var first = true;
    while (offset > 0 && offset < b.length && seen.add(offset)) {
      final p = _Parser(b, offset);
      p.skipWs();
      final Map<String, dynamic>? tr;
      if (p.consumeWord('xref')) {
        tr = _parseXrefTable(p);
        if (tr != null) {
          final hybrid = tr['XRefStm'];
          if (hybrid is int && hybrid > 0) {
            _parseXrefStream(_Parser(b, hybrid), hybrid);
          }
        }
      } else {
        tr = _parseXrefStream(p, offset);
      }
      if (tr == null) break;
      if (first) {
        trailer.addAll(tr);
        _encrypted = tr.containsKey('Encrypt');
        first = false;
      }
      offset = tr['Prev'] is int ? tr['Prev'] as int : 0;
    }
    _sweepObjects();
    // xref 流未登记或已损坏时，按对象头识别对象流并展开其中的成员
    var stmCount = 0;
    for (final e in objects.entries.toList()) {
      if (e.value is _Pending && _isObjStmHead((e.value as _Pending).offset)) {
        stmCount++;
        _loadObjStm(e.key);
      }
    }
    _log?.call('识别到对象流 $stmCount 个');
    for (final stm in _compressedIn.values.toSet()) {
      _loadObjStm(stm);
    }
    if (_log != null) {
      _log(
            'xref: start=$offset objects=${objects.length} '
            'compressed=${_compressedIn.length} trailer=${trailer.keys.toList()} '
            'encrypted=$_encrypted',
          );
    }
  }

  int _startXref() {
    final from = b.length > 2048 ? b.length - 2048 : 0;
    final tail = latin1.decode(b.sublist(from), allowInvalid: true);
    final idx = tail.lastIndexOf('startxref');
    if (idx < 0) return 0;
    final m = RegExp(r'startxref\s+(\d+)').firstMatch(tail.substring(idx));
    return m == null ? 0 : int.parse(m.group(1)!);
  }

  Map<String, dynamic>? _parseXrefTable(_Parser p) {
    while (true) {
      p.skipWs();
      final start = p.readInt();
      if (start == null) break;
      p.skipWs();
      final count = p.readInt();
      if (count == null) break;
      p.skipWs();
      for (var i = 0; i < count; i++) {
        final lineStart = p.pos;
        while (p.pos < b.length && b[p.pos] != 0x0A && b[p.pos] != 0x0D) {
          p.pos++;
        }
        final line = latin1.decode(
          b.sublist(lineStart, p.pos),
          allowInvalid: true,
        );
        p.skipWs();
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length >= 3 && parts[2] == 'n') {
          final off = int.tryParse(parts[0]) ?? -1;
          if (off >= 0) objects.putIfAbsent(start + i, () => _Pending(off));
        }
        if (p.pos >= b.length) return null;
      }
      p.skipWs();
      if (p.consumeWord('trailer')) break;
      if (p.consumeWord('xref')) continue;
      // 多段 xref 表：后续段直接以 "起始对象号 数量" 开头，没有 xref 关键字
      if (p.pos < b.length && b[p.pos] >= 0x30 && b[p.pos] <= 0x39) continue;
      return null;
    }
    p.skipWs();
    final tr = p.parse();
    return tr is Map ? Map<String, dynamic>.from(tr) : null;
  }

  Map<String, dynamic>? _parseXrefStream(_Parser p, [int offset = -1]) {
    final objNum = p.objectHeader();
    if (objNum == null) {
      _log?.call('xref stream @$offset 不是对象头');
      return null;
    }
    p.skipWs();
    final obj = p.parse();
    p.skipWs();
    final stream = p.consumeWord('stream') ? _readStream(p, obj) : null;
    if (stream == null) return null;
    objects[objNum] = stream;
    final dict = stream.dict;
    final w = resolve(dict['W']);
    if (w is! List || w.isEmpty) return dict;
    final data = decodeStream(stream);
    final widths = w.map((e) => (e as num?)?.toInt() ?? 0).toList();
    final rowLen = widths.fold<int>(0, (a, e) => a + e);
    if (_log != null) {
      _log(
            'xref stream @$offset obj=$objNum W=$w raw=${stream.raw.length} '
            'data=${data.length} rowLen=$rowLen Index=${dict['Index']} '
            'Size=${dict['Size']}',
          );
    }
    if (rowLen <= 0) return dict;

    final size = resolve(dict['Size']);
    var index = <int>[0, size is int ? size : 0];
    final idx = resolve(dict['Index']);
    if (idx is List && idx.length >= 2) {
      final ok = idx.every((e) => e is int);
      if (ok) index = idx.cast<int>();
    }
    var pos = 0;
    for (var s = 0; s + 1 < index.length; s += 2) {
      for (var i = 0; i < index[s + 1]; i++) {
        if (pos + rowLen > data.length) break;
        var type = 1;
        var f2 = 0;
        var o = pos;
        for (var k = 0; k < widths.length; k++) {
          var v = 0;
          for (var j = 0; j < widths[k]; j++) {
            v = (v << 8) | data[o++];
          }
          if (k == 0) {
            type = v;
          } else if (k == 1) {
            f2 = v;
          }
        }
        pos += rowLen;
        final objNum = index[s] + i;
        if (type == 1) {
          objects.putIfAbsent(objNum, () => _Pending(f2));
        } else if (type == 2) {
          _compressedIn.putIfAbsent(objNum, () => f2);
        }
      }
    }
    return dict;
  }

  /// 不解码整文件，直接按字节找 "N G obj"，补齐 xref 里缺失 / 损坏的对象。
  void _sweepObjects() {
    var found = 0;
    var i = 0;
    final n = b.length;
    while (i + 2 < n) {
      if (b[i] != 0x6F || b[i + 1] != 0x62 || b[i + 2] != 0x6A) {
        i++;
        continue;
      }
      final after = i + 3;
      if (after < n && _isRegular(b[after])) {
        i++;
        continue;
      }
      // 向前读 代号 对象号
      var p = i - 1;
      int readIntBack() {
        while (p >= 0 && _isWs(b[p])) {
          p--;
        }
        final end = p;
        while (p >= 0 && b[p] >= 0x30 && b[p] <= 0x39) {
          p--;
        }
        if (p == end) return -1;
        var v = 0;
        var mul = 1;
        for (var k = end; k > p; k--) {
          v += (b[k] - 0x30) * mul;
          if (v > 1e12) return -1;
          mul *= 10;
        }
        return v;
      }

      final gen = readIntBack();
      final num = gen < 0 ? -1 : readIntBack();
      if (num >= 0 && num < 1e9) {
        if (!objects.containsKey(num)) {
          objects[num] = _Pending(p + 1);
          found++;
        }
      }
      i = after;
    }
    _log?.call('sweep 补齐 $found 个对象');
  }

  bool _isObjStmHead(int offset) {
    if (offset < 0 || offset >= b.length) return false;
    final limit = offset + 600 < b.length ? offset + 600 : b.length;
    var i = offset;
    while (true) {
      final k = _indexOf(b, '/ObjStm', i, limit);
      if (k < 0) return false;
      // 必须是 /Type/ObjStm 或 /Type /ObjStm
      var j = k - 1;
      while (j >= offset && _isWs(b[j])) {
        j--;
      }
      if (j - 4 >= offset &&
          consumeLiteral(b, j - 4, '/Type')) {
        return true;
      }
      i = k + 8;
    }
  }

  void _loadObjStm(int stmNum) {
    if (!_loadedStm.add(stmNum)) return;
    final stm = resolve(_Ref(stmNum));
    if (stm is! _PdfStream) return;
    final n = resolve(stm.dict['N']);
    final first = resolve(stm.dict['First']);
    if (n is! int || first is! int || first <= 0 || first > stm.raw.length) {
      _log?.call('ObjStm $stmNum 头部异常 N=$n First=$first raw=${stm.raw.length}');
      return;
    }
    final data = decodeStream(stm);
    if (first > data.length) {
      _log?.call('ObjStm $stmNum 解码失败 data=${data.length}');
      return;
    }
    final header = latin1.decode(data.sublist(0, first), allowInvalid: true);
    final nums = header
        .trim()
        .split(RegExp(r'\s+'))
        .map((s) => int.tryParse(s) ?? 0)
        .toList();
    for (var i = 0; i + 1 < nums.length; i += 2) {
      final objNum = nums[i];
      final off = first + nums[i + 1];
      if (off < 0 || off >= data.length) continue;
      try {
        objects.putIfAbsent(objNum, () => _Parser(data, off).parse());
      } catch (_) {}
    }
  }

  dynamic _parseObjectAt(int offset) {
    if (offset < 0 || offset >= b.length) return null;
    final p = _Parser(b, offset);
    final objNum = p.objectHeader();
    if (objNum == null) return null;
    p.skipWs();
    final obj = p.parse();
    p.skipWs();
    if (p.consumeWord('stream')) {
      final stm = _readStream(p, obj);
      return stm ?? obj;
    }
    return obj;
  }

  _PdfStream? _readStream(_Parser p, dynamic obj) {
    if (obj is! Map) return null;
    if (p.pos < b.length && b[p.pos] == 0x0D) p.pos++;
    if (p.pos < b.length && b[p.pos] == 0x0A) p.pos++;
    final start = p.pos;
    var length = -1;
    final l = obj['Length'];
    if (l is int) {
      length = l;
    } else if (l is _Ref) {
      final r = resolve(l);
      if (r is int) length = r;
    }
    var end = -1;
    if (length >= 0 && start + length <= b.length) {
      var probe = start + length;
      while (probe < b.length && _isWs(b[probe])) {
        probe++;
      }
      if (probe + 9 <= b.length && consumeLiteral(b, probe, 'endstream')) {
        end = start + length;
        p.pos = probe + 9;
      }
    }
    if (end < 0) {
      end = _indexOf(b, 'endstream', start);
      if (end < 0) return null;
      p.pos = end + 9;
      while (end > start && (b[end - 1] == 0x0A || b[end - 1] == 0x0D)) {
        end--;
      }
    }
    return _PdfStream(
      Map<String, dynamic>.from(obj),
      Uint8List.sublistView(b, start, end),
    );
  }

  static bool consumeLiteral(Uint8List b, int pos, String word) {
    if (pos + word.length > b.length) return false;
    for (var i = 0; i < word.length; i++) {
      if (b[pos + i] != word.codeUnitAt(i)) return false;
    }
    return true;
  }

  static int _indexOf(Uint8List b, String word, int from, [int? to]) {
    final first = word.codeUnitAt(0);
    final end = (to ?? b.length) - word.length;
    for (var i = from; i <= end; i++) {
      if (b[i] != first) continue;
      var ok = true;
      for (var j = 1; j < word.length; j++) {
        if (b[i + j] != word.codeUnitAt(j)) {
          ok = false;
          break;
        }
      }
      if (ok) return i;
    }
    return -1;
  }

  Uint8List decodeStream(_PdfStream s) {
    final filter = resolve(s.dict['Filter']);
    var data = s.raw;
    final filters = filter is List ? filter : [filter];
    var params = resolve(s.dict['DecodeParms']) ?? resolve(s.dict['DP']);
    final paramList = params is List ? params : [params];
    for (var i = 0; i < filters.length; i++) {
      final f = resolve(filters[i]);
      final fname = f is String ? f : '';
      final pm = i < paramList.length ? resolve(paramList[i]) : null;
      try {
        if (fname == 'FlateDecode' || fname == 'Fl') {
          // 0x78 是 zlib 头，其余按 raw deflate
          final zlib = data.length > 1 && data[0] == 0x78;
          try {
            data = Uint8List.fromList(
              (zlib ? ZLibDecoder() : ZLibDecoder(raw: true)).convert(data),
            );
          } catch (_) {
            data = Uint8List.fromList(
              (zlib ? ZLibDecoder(raw: true) : ZLibDecoder()).convert(data),
            );
          }
          if (pm is Map) data = _unpredict(data, pm);
        } else if (fname == 'ASCIIHexDecode' || fname == 'AHx') {
          data = _asciiHex(data);
        } else if (fname == 'ASCII85Decode' || fname == 'A85') {
          data = _ascii85(data);
        } else {
          break;
        }
      } catch (_) {
        break;
      }
    }
    return data;
  }

  static Uint8List _asciiHex(Uint8List d) {
    final out = BytesBuilder();
    var hi = -1;
    for (final c in d) {
      if (c == 0x3E) break;
      final v = _hexVal(c);
      if (v < 0) continue;
      if (hi < 0) {
        hi = v;
      } else {
        out.addByte((hi << 4) | v);
        hi = -1;
      }
    }
    if (hi >= 0) out.addByte(hi << 4);
    return out.toBytes();
  }

  static Uint8List _ascii85(Uint8List d) {
    final out = BytesBuilder();
    var v = 0;
    var n = 0;
    for (final c in d) {
      if (c == 0x7E && n == 0) break;
      if (c == 0x7A && n == 0) {
        out.add([0, 0, 0, 0]);
        continue;
      }
      if (c <= 0x20) continue;
      if (c < 0x21 || c > 0x75) continue;
      v = v * 85 + (c - 0x21);
      n++;
      if (n == 5) {
        out.add([(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255]);
        v = 0;
        n = 0;
      }
    }
    if (n > 0) {
      for (var k = n; k < 5; k++) {
        v = v * 85 + 84;
      }
      out.add([(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255]);
    }
    return out.toBytes();
  }

  static Uint8List _unpredict(Uint8List data, Map pm) {
    final predictor = (pm['Predictor'] as num?)?.toInt() ?? 1;
    if (predictor < 2) return data;
    final colors = (pm['Colors'] as num?)?.toInt() ?? 1;
    final bpc = (pm['BitsPerComponent'] as num?)?.toInt() ?? 8;
    final columns = (pm['Columns'] as num?)?.toInt() ?? 1;
    if (predictor == 2) {
      if (bpc != 8) return data;
      final out = Uint8List.fromList(data);
      for (var i = colors; i < out.length; i++) {
        out[i] = (out[i] + out[i - colors]) & 255;
      }
      return out;
    }
    final bpp = ((colors * bpc) + 7) ~/ 8;
    final rowLen = ((columns * colors * bpc) + 7) ~/ 8;
    if (rowLen <= 0) return data;
    final builder = BytesBuilder();
    var prev = Uint8List(rowLen);
    var pos = 0;
    while (pos + 1 + rowLen <= data.length) {
      final ft = data[pos];
      final row = Uint8List.fromList(data.sublist(pos + 1, pos + 1 + rowLen));
      for (var i = 0; i < rowLen; i++) {
        final a = i >= bpp ? row[i - bpp] : 0;
        final bb = prev[i];
        final c = i >= bpp ? prev[i - bpp] : 0;
        switch (ft) {
          case 1:
            row[i] = (row[i] + a) & 255;
          case 2:
            row[i] = (row[i] + bb) & 255;
          case 3:
            row[i] = (row[i] + ((a + bb) >> 1)) & 255;
          case 4:
            final p = a + bb - c;
            final pa = (p - a).abs();
            final pb = (p - bb).abs();
            final pc = (p - c).abs();
            final pr = pa <= pb && pa <= pc ? a : (pb <= pc ? bb : c);
            row[i] = (row[i] + pr) & 255;
        }
      }
      builder.add(row);
      prev = row;
      pos += 1 + rowLen;
    }
    return builder.toBytes();
  }

  // ---- 页面 --------------------------------------------------------------

  void _collectPages(
    dynamic node,
    List<Map<dynamic, dynamic>> out,
    Map<String, dynamic> inherited,
    int depth,
  ) {
    if (depth > 64 || out.length > 20000) return;
    final n = resolve(node);
    if (n is! Map) return;
    final attrs = Map<String, dynamic>.from(inherited);
    for (final k in const ['Resources', 'MediaBox', 'CropBox']) {
      if (n.containsKey(k)) attrs[k] = n[k];
    }
    final type = resolve(n['Type']);
    if (type == 'Page') {
      _pageIndex[_keyOf(node)] = out.length;
      final page = Map<dynamic, dynamic>.from(n);
      page.addAll(attrs);
      out.add(page);
      return;
    }
    final kids = resolve(n['Kids']);
    if (kids is List) {
      for (final kid in kids) {
        _collectPages(kid, out, attrs, depth + 1);
      }
    }
  }

  static String _keyOf(dynamic ref) {
    if (ref is _Ref) return 'r${ref.num}';
    if (ref is Map) return 'm${identityHashCode(ref)}';
    return '$ref';
  }

  int _pageIndexFor(dynamic pageRef) =>
      pageRef is _Ref ? (_pageIndex['r${pageRef.num}'] ?? -1) : -1;

  void _collectOutline(
    dynamic node,
    List<({String title, int page, int level})> out,
    int depth,
    int guard,
  ) {
    var cur = node;
    var g = guard;
    while (g++ < 5000) {
      final n = resolve(cur);
      if (n is! Map) break;
      final t = resolve(n['Title']);
      var pageIdx = -1;
      final dest = resolve(n['Dest']);
      if (dest is List && dest.isNotEmpty) {
        pageIdx = _pageIndexFor(dest[0]);
      } else if (dest is String) {
        pageIdx = _namedDest(dest);
      } else {
        final a = resolve(n['A']);
        if (a is Map && resolve(a['S']) == 'GoTo') {
          final d = resolve(a['D']);
          if (d is List && d.isNotEmpty) {
            pageIdx = _pageIndexFor(d[0]);
          } else if (d is String) {
            pageIdx = _namedDest(d);
          }
        }
      }
      if (t is _PdfString && t.text.trim().isNotEmpty) {
        out.add((title: t.text.trim(), page: pageIdx, level: depth));
      }
      final child = n['First'];
      if (child != null && depth < 3) {
        _collectOutline(child, out, depth + 1, g);
      }
      final next = n['Next'];
      if (next == null) break;
      cur = next;
    }
  }

  int _namedDest(String name) {
    if (_namedCache.containsKey(name)) return _namedCache[name]!;
    final root = resolve(trailer['Root']);
    if (root is! Map) return -1;
    final names = resolve(root['Names']);
    if (names is Map) {
      final d = resolve(names['Dests']);
      if (d is Map) {
        final namesArr = resolve(d['Names']);
        if (namesArr is List) {
          for (var i = 0; i + 1 < namesArr.length; i += 2) {
            final k = resolve(namesArr[i]);
            if (k is _PdfString && k.text == name) {
              final v = resolve(namesArr[i + 1]);
              if (v is List && v.isNotEmpty) {
                final idx = _pageIndexFor(v[0]);
                _namedCache[name] = idx;
                return idx;
              }
            }
          }
        }
      }
    }
    _namedCache[name] = -1;
    return -1;
  }

  // ---- 文字 --------------------------------------------------------------

  String _pageText(Map page) {
    final resources = resolve(page['Resources']);
    final fonts = <String, _Font>{};
    if (resources is Map) {
      _collectFonts(resolve(resources['Font']), fonts);
    }
    final contents = resolve(page['Contents']);
    final data = BytesBuilder();
    if (contents is _PdfStream) {
      data.add(decodeStream(contents));
    } else if (contents is List) {
      for (final c in contents) {
        final s = resolve(c);
        if (s is _PdfStream) data.add(decodeStream(s));
      }
    }
    var text = _interpret(data.toBytes(), fonts);
    final raw = data.toBytes();
    if (_log != null) {
      _log(
            '  页面 contents=$contents raw=${raw.length} fonts=${fonts.keys.toList()} '
            'text=${text.length} head=${text.replaceAll('\n', '⏎').substring(0, text.length > 60 ? 60 : text.length)}\n'
            '    流头=${latin1.decode(raw.take(160).toList(), allowInvalid: true).replaceAll('\n', '⏎')}',
          );
    }

    // Form XObject（页眉页脚、表格、部分生成器把整页放进去）
    if (resources is Map) {
      final xo = resolve(resources['XObject']);
      if (xo is Map) {
        final needAll = text.trim().isEmpty;
        final extra = <String>[];
        xo.forEach((k, v) {
          final xm = resolve(v);
          if (xm is _PdfStream && resolve(xm.dict['Subtype']) == 'Form') {
            final subFonts = <String, _Font>{};
            final subRes = resolve(xm.dict['Resources']) ?? resources;
            if (subRes is Map) _collectFonts(resolve(subRes['Font']), subFonts);
            final t = _interpret(decodeStream(xm), subFonts);
            if (t.trim().isNotEmpty && (needAll || _looksLikeBody(t))) {
              extra.add(t);
            }
          }
        });
        if (needAll && extra.isNotEmpty) text = extra.join('\n');
      }
    }
    return text;
  }

  /// 页眉页脚这类 XObject 每页都重复，只在页面正文为空时才把它当正文。
  static bool _looksLikeBody(String t) => t.trim().length > 200;

  void _collectFonts(dynamic fd, Map<String, _Font> fonts) {
    if (fd is Map) {
      fd.forEach((k, v) {
        fonts[k is String ? k : '/$k'] = _font(v);
      });
    }
  }

  _Font _font(dynamic v) {
    final key = _keyOf(v);
    final cached = _fontCache[key];
    if (cached != null) return cached;
    final f = _Font();
    final m = resolve(v);
    if (m is Map) {
      final subtype = resolve(m['Subtype']);
      if (subtype == 'Type0') {
        f.twoByte = true;
        f.cjk = true;
      } else {
        final enc = resolve(m['Encoding']);
        if (enc is Map) {
          final diffs = resolve(enc['Differences']);
          if (diffs is List) {
            var code = 0;
            for (final d in diffs) {
              final dd = resolve(d);
              if (dd is int) {
                code = dd;
              } else if (dd is String) {
                final g = _glyphName(dd);
                if (g.isNotEmpty) f.differences[code] = g;
                code++;
              }
            }
          }
        } else if (enc is String && enc.contains('WinAnsi')) {
          f.differences.addAll(_winAnsi);
        }
      }
      final tu = resolve(m['ToUnicode']);
      if (tu is _PdfStream) {
        final cm = decodeStream(tu);
        if (_log != null) {
          _log(
                    '  ToUnicode raw=${tu.raw.length} decoded=${cm.length} '
                    'filter=${resolve(tu.dict['Filter'])} '
                    'head=${latin1.decode(cm.take(80).toList(), allowInvalid: true)}',
                  );
        }
        _parseCMap(utf8.decode(cm, allowMalformed: true), f);
      }
      if (_log != null) {
        _log(
                'font $key subtype=$subtype enc=${m['Encoding']} '
                'tu=${tu is _PdfStream} mapped=${f.toUnicode.length} '
                'diff=${f.differences.length} base=${m['BaseFont']}',
              );
      }
    }
    _fontCache[key] = f;
    return f;
  }

  static void _parseCMap(String cm, _Font f) {
    for (final m in RegExp(r'beginbfchar([\s\S]*?)endbfchar').allMatches(cm)) {
      for (final e in RegExp(
        r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]*)>',
      ).allMatches(m.group(1)!)) {
        f.toUnicode[int.parse(e.group(1)!, radix: 16)] = _utf16Hex(e.group(2)!);
      }
    }
    for (final m in RegExp(
      r'beginbfrange([\s\S]*?)endbfrange',
    ).allMatches(cm)) {
      for (final e in RegExp(
        r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*(?:<([0-9A-Fa-f]*)>|\[([^\]]*)\])',
      ).allMatches(m.group(1)!)) {
        final lo = int.parse(e.group(1)!, radix: 16);
        final hi = int.parse(e.group(2)!, radix: 16);
        if (hi < lo || hi - lo > 65535) continue;
        if (e.group(3) != null) {
          var base = 0;
          final units = _utf16Units(e.group(3)!);
          if (units.isNotEmpty) base = units.last;
          for (var c = lo; c <= hi; c++) {
            final units2 = List<int>.from(units);
            if (units2.isNotEmpty) units2[units2.length - 1] = base + c - lo;
            f.toUnicode[c] = String.fromCharCodes(units2);
          }
        } else if (e.group(4) != null) {
          var c = lo;
          for (final it in RegExp(
            r'<([0-9A-Fa-f]*)>',
          ).allMatches(e.group(4)!)) {
            if (c > hi) break;
            f.toUnicode[c++] = _utf16Hex(it.group(1)!);
          }
        }
      }
    }
  }

  static String _utf16Hex(String hex) {
    if (hex.length.isOdd) hex = '${hex}0';
    final units = _utf16Units(hex);
    return units.isEmpty ? '' : String.fromCharCodes(units);
  }

  static List<int> _utf16Units(String hex) {
    final units = <int>[];
    for (var i = 0; i + 4 <= hex.length; i += 4) {
      final u = int.parse(hex.substring(i, i + 4), radix: 16);
      if (u == 0xFEFF && units.isEmpty) continue;
      units.add(u);
    }
    return units;
  }

  String _interpret(Uint8List data, Map<String, _Font> fonts) {
    final out = StringBuffer();
    final stack = <dynamic>[];
    var font = _Font();
    var twoByte = false;
    var cjk = false;
    var inText = false;

    final lexer = _ContentLexer(data);
    while (true) {
      final t = lexer.next();
      if (t == null) break;
      final v = t.$1;
      final kind = t.$2;
      if (kind == 0) {
        stack.add(v);
        continue;
      }
      if (kind == 1) {
        stack.add(const _ArrayStart());
        continue;
      }
      if (kind == 2) {
        final items = <dynamic>[];
        while (stack.isNotEmpty && stack.last is! _ArrayStart) {
          items.add(stack.removeLast());
        }
        if (stack.isNotEmpty) stack.removeLast();
        stack.add(items.reversed.toList());
        continue;
      }
      final op = v as String;
      switch (op) {
        case 'BT':
          inText = true;
        case 'ET':
          _nl(out);
          inText = false;
        case 'BI':
          lexer.skipInlineImage();
        case 'Tf':
          if (stack.length >= 2 && stack[stack.length - 2] is String) {
            final name = stack[stack.length - 2] as String;
            final f = fonts[name] ?? fonts['/$name'] ?? _Font();
            font = f;
            twoByte = f.twoByte;
            cjk = f.cjk;
          }
        case 'Tj':
          if (stack.isNotEmpty && stack.last is Uint8List) {
            out.write(_decodeBytes(stack.last as Uint8List, font, twoByte));
          }
        case "'":
        case '"':
          _nl(out);
          if (stack.isNotEmpty && stack.last is Uint8List) {
            out.write(_decodeBytes(stack.last as Uint8List, font, twoByte));
          }
        case 'TJ':
          if (stack.isNotEmpty && stack.last is List) {
            _writeTJ(stack.last as List, out, font, twoByte, cjk);
          }
        case 'Td':
        case 'TD':
          if (stack.length >= 2) {
            final tx = stack[stack.length - 2];
            final ty = stack.last;
            if (ty is num && ty != 0) {
              _nl(out);
            } else if (tx is num && tx.abs() > 200) {
              _nl(out);
            }
          }
        case 'T*':
          _nl(out);
        case 'Tm':
          if (inText) _nl(out);
      }
      stack.clear();
    }
    return out.toString();
  }

  static void _writeTJ(
    List items,
    StringBuffer out,
    _Font font,
    bool twoByte,
    bool cjk,
  ) {
    for (final item in items) {
      if (item is Uint8List) {
        out.write(_decodeBytes(item, font, twoByte));
      } else if (item is List) {
        _writeTJ(item, out, font, twoByte, cjk);
      } else if (item is num && !cjk && item < -180) {
        out.write(' ');
      }
    }
  }

  static String _decodeBytes(Uint8List bytes, _Font font, bool twoByte) {
    final sb = StringBuffer();
    if (twoByte) {
      for (var i = 0; i + 1 < bytes.length; i += 2) {
        final s = font.toUnicode[(bytes[i] << 8) | bytes[i + 1]];
        if (s != null) sb.write(s);
      }
      return sb.toString();
    }
    for (final c in bytes) {
      final s = font.toUnicode[c] ?? font.differences[c];
      if (s != null) {
        sb.write(s);
      } else if ((c >= 0x20 && c < 0x7F) || c >= 0xA0) {
        sb.writeCharCode(c);
      }
    }
    return sb.toString();
  }

  static void _nl(StringBuffer out) {
    final s = out.toString();
    if (s.isNotEmpty && !s.endsWith('\n')) out.write('\n');
  }
}

// ---------------------------------------------------------------------------
// 行 → 段落
// ---------------------------------------------------------------------------

final _cjk = RegExp(r'[\u3000-\u303f\u3040-\u9fff\uf900-\ufaff\uff00-\uffef]');
final _sentenceEnd = RegExp(r'[。！？!?…；;」』”’\.）)]$');

/// PDF 里每一行都是单独排版的，这里按缩进 / 句末 / 行宽把行拼回段落。
String joinPdfLines(String pageText) {
  final raw = pageText.replaceAll('\u00AD', '');
  final lines = <String>[];
  for (var l in raw.split('\n')) {
    l = l.replaceAll(RegExp(r'[ \t]+$'), '');
    if (l.trim().isEmpty) {
      // 空行视为段落分隔
      if (lines.isNotEmpty && lines.last != '\u0000') lines.add('\u0000');
      continue;
    }
    lines.add(l);
  }
  if (lines.isEmpty) return '';

  var maxLen = 0;
  var total = 0;
  var count = 0;
  for (final l in lines) {
    if (l == '\u0000') continue;
    final len = l.trim().length;
    if (len > maxLen) maxLen = len;
    total += len;
    count++;
  }
  final avg = count == 0 ? 0.0 : total / count;

  final paragraphs = <String>[];
  final buf = StringBuffer();
  var prevRaw = '';
  var prevWasText = false;

  void flush() {
    final s = buf.toString().trim();
    if (s.isNotEmpty) paragraphs.add(s);
    buf.clear();
  }

  for (final line in lines) {
    if (line == '\u0000') {
      flush();
      prevWasText = false;
      continue;
    }
    final indented = line.startsWith(RegExp(r'^(?:　| {2,})'));
    final cur = line.trimLeft();
    // 仅当两侧都是 ASCII 字母数字时才需要补空格（逐字定位的海报式 PDF 不补）
    final latinJoin = prevWasText &&
        prevRaw.isNotEmpty &&
        RegExp(r'[A-Za-z0-9,;:]$').hasMatch(prevRaw) &&
        RegExp(r'^[A-Za-z0-9]').hasMatch(cur) &&
        prevRaw.length > 1 &&
        cur.length > 1;
    if (prevWasText && buf.isNotEmpty) {
      if (indented ||
          cur.length < avg * 0.45 ||
          (_sentenceEnd.hasMatch(prevRaw) && prevRaw.length < maxLen * 0.85) ||
          (!_cjk.hasMatch(prevRaw.substring(prevRaw.length - 1)) &&
              _sentenceEnd.hasMatch(prevRaw) &&
              RegExp(r'^[A-Z0-9"“‘(\[]').hasMatch(cur))) {
        flush();
      } else if (latinJoin) {
        buf.write(' ');
      }
    }
    buf.write(cur);
    prevRaw = cur;
    prevWasText = true;
  }
  flush();
  return paragraphs.join('\n');
}
