import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 扫描版 PDF 的页面渲染：安卓端交给系统 PdfRenderer（MethodChannel），
/// 其他平台没有等价能力，返回 null 由调用方降级处理。
class PdfRenderService {
  PdfRenderService._();

  static const MethodChannel _channel = MethodChannel(
    'com.danqing.novel_reader/pdf_render',
  );

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 页数。传入的是书库内文件路径。
  static Future<int?> pageCount(String path) async {
    if (!supported) return null;
    try {
      final count = await _channel.invokeMethod<int>('pageCount', {'path': path});
      return count;
    } catch (_) {
      return null;
    }
  }

  /// 把第 [page] 页渲染成 PNG，返回缓存文件。
  static Future<String?> renderPage(
    String path,
    int page, {
    int width = 1080,
    String cacheKey = '',
  }) async {
    if (!supported) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    final key = cacheKey.isEmpty
        ? '${file.path.hashCode.toUnsigned(32).toRadixString(16)}'
        : cacheKey;
    final dir = Directory('${_cacheRoot()}/pdf_pages');
    if (!await dir.exists()) await dir.create(recursive: true);
    final out = File('${dir.path}/${key}_p${page}_w$width.png');
    if (await out.exists() && await out.length() > 1024) return out.path;
    try {
      final result = await _channel.invokeMethod<String>('renderPage', {
        'path': file.path,
        'page': page,
        'width': width,
        'out': out.path,
      });
      if (result == null) return null;
      return out.path;
    } catch (_) {
      return null;
    }
  }

  /// 渲染首页并返回图片字节，用于封面。
  static Future<Uint8List?> firstPageBytes(String path, {int width = 640}) async {
    if (!supported) return null;
    final rendered = await renderPage(
      path,
      0,
      width: width,
      cacheKey: 'cover_${path.hashCode.toUnsigned(32).toRadixString(16)}',
    );
    if (rendered == null) return null;
    try {
      return await File(rendered).readAsBytes();
    } catch (_) {
      return null;
    }
  }

  static String _cacheRoot() {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      // 与 AppPaths 的缓存目录保持一致即可，这里用系统临时目录
      return Directory.systemTemp.path;
    }
    return Directory.systemTemp.path;
  }
}
