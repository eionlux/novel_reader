import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../models/book.dart';
import 'app_paths.dart';
import 'library_service.dart';
import 'pdf_render_service.dart';
import 'zip_reader.dart';

/// 从书籍文件里提取封面（EPUB 读 OPF，MOBI/AZW3 读 EXTH 图片记录），
/// 也支持同目录同名 sidecar 图片。结果写入 `coversDir`，路径存到 `Book.coverPath`。
class CoverService extends ChangeNotifier {
  CoverService._();

  static final CoverService instance = CoverService._();

  bool _running = false;

  /// 为所有还没有封面的书补齐封面。
  Future<void> ensureCovers() async {
    if (_running) return;
    _running = true;
    try {
      final books = LibraryService.instance.books
          .where((b) => !b.trashed)
          .toList();
      var changed = false;
      for (final book in books) {
        if (book.coverPath.isNotEmpty && await File(book.coverPath).exists()) {
          continue;
        }
        final cover = await extractFor(book);
        if (cover == null) continue;
        book.coverPath = cover;
        changed = true;
        notifyListeners();
      }
      if (changed) {
        await LibraryService.instance.save();
        LibraryService.instance.notifyListeners();
      }
    } catch (_) {
      // 封面失败不影响阅读
    } finally {
      _running = false;
    }
  }

  Future<String?> extractFor(Book book) async {
    final source = File(book.filePath);
    if (!await source.exists()) return null;

    final sidecar = await _sidecarCover(book.filePath);
    if (sidecar != null) return sidecar;

    try {
      final format = book.format.toLowerCase();
      if (format == 'epub') {
        final bytes = await source.readAsBytes();
        final data = _epubCover(bytes);
        if (data != null) return _write(book, data);
      } else if (format == 'mobi' || format == 'azw3' || format == 'azw') {
        final bytes = await source.readAsBytes();
        final data = _mobiCover(bytes);
        if (data != null) return _write(book, data);
      } else if (format == 'docx' || format == 'odt') {
        final bytes = await source.readAsBytes();
        final data = _officeCover(bytes, format);
        if (data != null) return _write(book, data);
      } else if (format == 'pdf') {
        // 安卓用系统 PdfRenderer 渲染首页当封面；其他平台没有这个能力
        final data = await PdfRenderService.firstPageBytes(book.filePath);
        if (data != null) return _write(book, data);
      }
    } catch (_) {
      // 提取失败就走文字封面
    }
    try {
      return _write(book, await _typographicCover(book));
    } catch (_) {
      return null;
    }
  }

  /// 没有可用封面图的（纯文字 EPUB/TXT/MD、渲染失败的 PDF）：
  /// 按书名生成一张排版封面，至少书架上有辨识度。
  Future<Uint8List> _typographicCover(Book book) async {
    const w = 600.0;
    const h = 900.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, w, h));
    final seed = book.title.hashCode.abs();
    const palettes = [
      [Color(0xFF1F2937), Color(0xFF0B1220)],
      [Color(0xFF23303F), Color(0xFF10161F)],
      [Color(0xFF2B2118), Color(0xFF14100D)],
      [Color(0xFF1E2A24), Color(0xFF0C1310)],
      [Color(0xFF2A2233), Color(0xFF120F18)],
      [Color(0xFF322222), Color(0xFF170E0E)],
    ];
    final colors = palettes[seed % palettes.length];
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, w, h),
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(0, 0),
          const Offset(w, h),
          colors,
        ),
    );
    // 细边框
    canvas.drawRect(
      const Rect.fromLTWH(28, 28, w - 56, h - 56),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0x33FFFFFF),
    );

    final title = book.title.trim().isEmpty ? '未命名' : book.title.trim();
    final titlePainter = TextPainter(
      text: TextSpan(
        text: title,
        style: TextStyle(
          color: const Color(0xFFF5F2EC),
          fontSize: title.length > 18 ? 34 : (title.length > 10 ? 42 : 48),
          height: 1.35,
          fontWeight: FontWeight.w600,
          letterSpacing: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 5,
      ellipsis: '…',
    )..layout(maxWidth: w - 120);
    titlePainter.paint(canvas, Offset(60, 210));

    canvas.drawLine(
      const Offset(60, 180),
      const Offset(120, 180),
      Paint()..color = const Color(0x66FFFFFF),
    );

    final author = book.author.trim();
    if (author.isNotEmpty && author != '佚名') {
      final authorPainter = TextPainter(
        text: TextSpan(
          text: author,
          style: const TextStyle(
            color: Color(0xB3FFFFFF),
            fontSize: 20,
            letterSpacing: 2,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: w - 120);
      authorPainter.paint(canvas, const Offset(60, 700));
    }

    final markPainter = TextPainter(
      text: const TextSpan(
        text: 'Wisebook',
        style: TextStyle(
          color: Color(0x66FFFFFF),
          fontSize: 16,
          letterSpacing: 4,
          fontFamily: 'Georgia',
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    markPainter.paint(canvas, Offset(60, h - 90));

    final image = await recorder.endRecording().toImage(w.toInt(), h.toInt());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  Future<String?> _sidecarCover(String bookPath) async {
    final name = bookPath.split(RegExp(r'[\\/]')).last;
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final dir = bookPath.substring(0, bookPath.length - name.length);
    for (final ext in ['jpg', 'jpeg', 'png', 'webp']) {
      for (final candidate in ['$base.$ext', '$base.${ext.toUpperCase()}']) {
        final file = File('$dir$candidate');
        if (await file.exists()) return file.path;
      }
    }
    return null;
  }

  String _safeName(String raw) {
    final buffer = StringBuffer();
    for (final unit in raw.codeUnits) {
      final isDigit = unit >= 48 && unit <= 57;
      final isLower = unit >= 97 && unit <= 122;
      final isUpper = unit >= 65 && unit <= 90;
      if (isDigit || isLower || isUpper) {
        buffer.writeCharCode(unit);
      } else {
        buffer.write('_');
      }
    }
    final text = buffer.toString();
    return text.length > 80 ? text.substring(0, 80) : text;
  }

  Future<String> _write(Book book, Uint8List data) async {
    await Directory(AppPaths.coversDir).create(recursive: true);
    final ext = _extensionFor(data);
    final name = '${_safeName(book.id)}.$ext';
    final file = File('${AppPaths.coversDir}${Platform.pathSeparator}$name');
    await file.writeAsBytes(data, flush: true);
    return file.path;
  }

  String _extensionFor(Uint8List data) {
    if (data.length > 3 &&
        data[0] == 0xFF &&
        data[1] == 0xD8 &&
        data[2] == 0xFF) {
      return 'jpg';
    }
    if (data.length > 8 &&
        data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E &&
        data[3] == 0x47) {
      return 'png';
    }
    if (data.length > 3 &&
        data[0] == 0x47 &&
        data[1] == 0x49 &&
        data[2] == 0x46) {
      return 'gif';
    }
    if (data.length > 12 &&
        data[0] == 0x52 &&
        data[1] == 0x49 &&
        data[2] == 0x46 &&
        data[3] == 0x46 &&
        data[8] == 0x57 &&
        data[9] == 0x45 &&
        data[10] == 0x42 &&
        data[11] == 0x50) {
      return 'webp';
    }
    return 'jpg';
  }

  // ---------------- EPUB ----------------

  Uint8List? _epubCover(Uint8List bytes) {
    final zip = ZipArchive.open(bytes);
    if (zip == null) return null;

    var opfPath = '';
    final container = zip.readText('META-INF/container.xml');
    if (container != null) {
      final m = RegExp(r'full-path\s*=\s*"([^"]+)"').firstMatch(container);
      if (m != null) opfPath = m.group(1)!;
    }
    if (opfPath.isEmpty || zip.findEntry(opfPath) == null) {
      for (final name in zip.entries.keys) {
        if (name.toLowerCase().endsWith('.opf')) {
          opfPath = name;
          break;
        }
      }
    }
    final opfKey = zip.findEntry(opfPath);
    if (opfKey == null) return null;
    final opf = zip.readText(opfKey);
    if (opf == null) return null;

    final baseDir = opfKey.contains('/')
        ? opfKey.substring(0, opfKey.lastIndexOf('/') + 1)
        : '';

    String? coverHref;
    final metaTag = RegExp(
      r'<meta\s+[^>]*name\s*=\s*"cover"[^>]*>',
      caseSensitive: false,
    ).firstMatch(opf)?.group(0);
    final coverId = metaTag == null ? null : _attr(metaTag, 'content');

    for (final m in RegExp(
      r'<item\s+[^>]*>',
      caseSensitive: false,
    ).allMatches(opf)) {
      final tag = m.group(0)!;
      final id = _attr(tag, 'id');
      final href = _attr(tag, 'href');
      final properties = (_attr(tag, 'properties') ?? '').split(RegExp(r'\s+'));
      if (properties.contains('cover-image') && href != null) {
        coverHref = href;
        break;
      }
      if (coverId != null && id == coverId && href != null) {
        coverHref = href;
        break;
      }
    }

    if (coverHref == null) {
      for (final name in zip.entries.keys) {
        final lower = name.toLowerCase();
        if (lower.contains('cover') &&
            (lower.endsWith('.jpg') ||
                lower.endsWith('.jpeg') ||
                lower.endsWith('.png') ||
                lower.endsWith('.webp') ||
                lower.endsWith('.gif'))) {
          coverHref = name.substring(baseDir.length);
          if (zip.findEntry(name) != null) return zip.read(name);
        }
      }
    }
    if (coverHref == null) {
      // 有些 EPUB 没声明 cover-image：退一步挑包内体积最大的图片
      String? best;
      var bestSize = 0;
      for (final name in zip.entries.keys) {
        final lower = name.toLowerCase();
        if (!(lower.endsWith('.jpg') ||
            lower.endsWith('.jpeg') ||
            lower.endsWith('.png') ||
            lower.endsWith('.webp'))) {
          continue;
        }
        final size = zip.entries[name]!.compressedSize;
        if (size > bestSize) {
          bestSize = size;
          best = name;
        }
      }
      if (best != null && bestSize >= 20 * 1024) {
        final data = zip.read(best);
        if (data != null && data.length > 1024) return data;
      }
    }
    if (coverHref == null) return null;

    var decoded = coverHref;
    try {
      decoded = Uri.decodeComponent(coverHref);
    } catch (_) {}
    final resolved = _resolve(baseDir, decoded);
    final key = zip.findEntry(resolved);
    if (key == null) return null;
    final data = zip.read(key);
    if (data == null || data.length < 256) return null;
    return data;
  }

  String _resolve(String baseDir, String href) {
    var path = href.split('#').first;
    if (path.startsWith('/')) path = path.substring(1);
    final result = <String>[];
    for (final part in ('$baseDir$path').split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (result.isNotEmpty) result.removeLast();
      } else {
        result.add(part);
      }
    }
    return result.join('/');
  }

  String? _attr(String tag, String name) {
    final m = RegExp(
      '$name\\s*=\\s*"([^"]*)"',
      caseSensitive: false,
    ).firstMatch(tag);
    return m?.group(1);
  }

  // ---------------- MOBI / AZW3 ----------------

  int _u16(Uint8List b, int o) =>
      (o >= 0 && o + 1 < b.length) ? (b[o] | (b[o + 1] << 8)) : 0;

  int _u32(Uint8List b, int o) => (o >= 0 && o + 3 < b.length)
      ? (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24))
      : 0;

  Uint8List? _record(Uint8List bytes, List<int> offsets, int index) {
    if (index < 0 || index >= offsets.length) return null;
    final start = offsets[index];
    final end = index + 1 < offsets.length ? offsets[index + 1] : bytes.length;
    if (start < 0 || start >= bytes.length) return null;
    if (end <= start || end > bytes.length) return null;
    return Uint8List.sublistView(bytes, start, end);
  }

  bool _isImage(Uint8List data) {
    if (data.length < 24) return false;
    if (data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF) return true;
    if (data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E &&
        data[3] == 0x47) {
      return true;
    }
    if (data[0] == 0x47 && data[1] == 0x49 && data[2] == 0x46) return true;
    if (data[0] == 0x52 &&
        data[1] == 0x49 &&
        data[2] == 0x46 &&
        data[3] == 0x46 &&
        data[8] == 0x57 &&
        data[9] == 0x45 &&
        data[10] == 0x42 &&
        data[11] == 0x50) {
      return true;
    }
    return false;
  }

  /// DOCX / ODT：取包内第一张图片当封面（通常是封面或 logo，比没有强）
  Uint8List? _officeCover(Uint8List bytes, String format) {
    final zip = ZipArchive.open(bytes);
    if (zip == null) return null;
    final prefix = format == 'docx' ? 'word/media/' : 'Pictures/';
    String? best;
    var bestSize = 0;
    for (final name in zip.entries.keys) {
      final lower = name.toLowerCase();
      if (!lower.startsWith(prefix.toLowerCase())) continue;
      if (!lower.endsWith('.jpg') &&
          !lower.endsWith('.jpeg') &&
          !lower.endsWith('.png')) {
        continue;
      }
      final size = zip.entries[name]!.compressedSize;
      if (size > bestSize) {
        bestSize = size;
        best = name;
      }
    }
    if (best == null) return null;
    // 过小的图标不像封面
    if (bestSize < 8 * 1024) return null;
    return zip.read(best);
  }

  Uint8List? _mobiCover(Uint8List bytes) {
    if (bytes.length < 100) return null;
    final recordCount = _u16(bytes, 0x3C);
    if (recordCount <= 0) return null;
    final tableEnd = 78 + recordCount * 8 + 2;
    if (tableEnd > bytes.length) return null;

    final offsets = <int>[
      for (var i = 0; i < recordCount; i++) _u32(bytes, 78 + i * 8),
    ];
    final rec0 = _record(bytes, offsets, 0);
    if (rec0 == null) return null;
    final textRecords = _u16(rec0, 8);
    final firstImage = 1 + textRecords;
    if (firstImage >= recordCount) return null;

    final exthFlags = _u32(rec0, 0x90);
    int? coverOffset;
    if ((exthFlags & 0x40) != 0) {
      final mobiLength = _u32(rec0, 20);
      final exthStart = 16 + mobiLength;
      if (exthStart + 8 <= rec0.length &&
          rec0[exthStart] == 0x45 &&
          rec0[exthStart + 1] == 0x58 &&
          rec0[exthStart + 2] == 0x54 &&
          rec0[exthStart + 3] == 0x48) {
        final count = _u32(rec0, exthStart + 4);
        var p = exthStart + 8;
        for (var i = 0; i < count && p + 8 <= rec0.length; i++) {
          final type = _u32(rec0, p);
          final length = _u32(rec0, p + 4);
          if (length < 8 || p + length > rec0.length) break;
          if (type == 201 && length >= 12) {
            coverOffset = _u32(rec0, p + 8);
          }
          p += length;
        }
      }
    }

    if (coverOffset != null && coverOffset >= 0) {
      final data = _record(bytes, offsets, firstImage + coverOffset);
      if (data != null && _isImage(data)) return data;
    }

    for (var i = firstImage; i < recordCount; i++) {
      final data = _record(bytes, offsets, i);
      if (data != null && data.length > 512 && _isImage(data)) return data;
    }
    return null;
  }
}
