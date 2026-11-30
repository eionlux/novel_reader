import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'app_paths.dart';
import 'book_parser.dart';
import 'library_service.dart';
import 'nutstore_service.dart';

enum DownloadStatus { downloading, done, importing, imported, failed, notBook }

/// 一次下载任务（也作为历史记录持久化）
class DownloadTask {
  final String url;
  String fileName;
  String path;
  int received;
  int total;
  DownloadStatus status;
  String? error;
  String? bookId;
  String? bookTitle;
  final DateTime createdAt;

  DownloadTask({
    required this.url,
    required this.fileName,
    required this.path,
    this.received = 0,
    this.total = 0,
    this.status = DownloadStatus.downloading,
    this.error,
    this.bookId,
    this.bookTitle,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  double get progress => total > 0 ? (received / total).clamp(0, 1) : 0;

  bool get isBook => isSupportedBookFile(path) || isSupportedBookFile(fileName);

  Map<String, dynamic> toJson() => {
    'url': url,
    'fileName': fileName,
    'path': path,
    'status': status.name,
    'bookId': bookId,
    'bookTitle': bookTitle,
    'createdAt': createdAt.millisecondsSinceEpoch,
  };

  factory DownloadTask.fromJson(Map<String, dynamic> json) => DownloadTask(
    url: json['url'] as String? ?? '',
    fileName: json['fileName'] as String? ?? '',
    path: json['path'] as String? ?? '',
    status: DownloadStatus.values.firstWhere(
      (s) => s.name == json['status'],
      orElse: () => DownloadStatus.done,
    ),
    bookId: json['bookId'] as String?,
    bookTitle: json['bookTitle'] as String?,
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      json['createdAt'] as int? ?? 0,
    ),
  );
}

/// 「寻书」页的下载器：自己用 HttpClient 拉文件（带 WebView 的 Cookie / UA），
/// 落到应用私有目录 downloads/，完成后自动入库；入库走 LibraryService.importExternal，
/// 它会保存索引并标记坚果云脏数据，会员 + 已连接时自动上传同步。
class BookDownloader extends ChangeNotifier {
  BookDownloader._();

  static final BookDownloader instance = BookDownloader._();

  final List<DownloadTask> _tasks = [];
  final Map<String, HttpClientRequest> _active = {};
  bool _loaded = false;

  List<DownloadTask> get tasks => UnmodifiableListView(_tasks.reversed);
  int get activeCount => _tasks.where((t) => t.status == DownloadStatus.downloading).length;

  String get downloadsDir =>
      '${AppPaths.appData}${Platform.pathSeparator}downloads';

  File get _indexFile =>
      File('${AppPaths.appData}${Platform.pathSeparator}downloads.json');

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (!await _indexFile.exists()) return;
      final json = jsonDecode(await _indexFile.readAsString());
      if (json is! List) return;
      final list = <DownloadTask>[];
      for (final item in json) {
        if (item is Map) {
          final task = DownloadTask.fromJson(Map<String, dynamic>.from(item));
          // 上次没下完的当作失败
          if (task.status == DownloadStatus.downloading || task.status == DownloadStatus.importing) {
            task.status = DownloadStatus.failed;
            task.error = '上次未完成';
          }
          list.add(task);
        }
      }
      _tasks
        ..clear()
        ..addAll(list);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      await _indexFile.parent.create(recursive: true);
      final keep = _tasks.length > 100 ? _tasks.sublist(_tasks.length - 100) : _tasks;
      await _indexFile.writeAsString(
        jsonEncode(keep.map((t) => t.toJson()).toList()),
        flush: true,
      );
    } catch (_) {}
  }

  static const _mimeExt = {
    'application/pdf': 'pdf',
    'application/epub+zip': 'epub',
    'application/x-mobipocket-ebook': 'mobi',
    'application/vnd.amazon.ebook': 'azw',
    'application/msword': 'doc',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document': 'docx',
    'application/vnd.oasis.opendocument.text': 'odt',
    'application/x-fictionbook+xml': 'fb2',
    'application/rtf': 'rtf',
    'text/html': 'html',
    'text/plain': 'txt',
    'application/zip': 'zip',
  };

  static String _sanitize(String name) {
    final cleaned = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? 'download' : cleaned;
  }

  /// 根据建议文件名 / Content-Disposition / MIME / URL 猜一个本地文件名
  static String resolveFileName({
    required String url,
    String? suggested,
    String? contentDisposition,
    String? mimeType,
  }) {
    String? fromDisposition;
    if (contentDisposition != null && contentDisposition.isNotEmpty) {
      final star = RegExp(r"filename\*=(?:UTF-8|utf-8)''([^;]+)").firstMatch(contentDisposition);
      if (star != null) {
        fromDisposition = Uri.decodeComponent(star.group(1)!.replaceAll('"', ''));
      } else {
        final plain = RegExp(r'filename="?([^";]+)"?').firstMatch(contentDisposition);
        if (plain != null) fromDisposition = plain.group(1)!.trim();
      }
    }
    var name = _sanitize(fromDisposition ?? suggested ?? '');
    var ext = extensionOf(name);
    if (ext.isEmpty) {
      final mime = (mimeType ?? '').split(';').first.trim().toLowerCase();
      final fromMime = _mimeExt[mime];
      if (fromMime != null) {
        // 用 URL 最后一段做主名
        final uri = Uri.tryParse(url);
        final last = uri == null ? '' : uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
        name = _sanitize(last.isEmpty ? 'download' : last);
        if (extensionOf(name).isEmpty) {
          name = '$name.$fromMime';
        } else if (!isSupportedBookFile(name) && isSupportedBookFile('$name.$fromMime')) {
          name = '$name.$fromMime';
        }
      }
    }
    if (name.isEmpty || extensionOf(name).isEmpty) {
      final uri = Uri.tryParse(url);
      final last = uri == null ? '' : (uri.pathSegments.isEmpty ? '' : uri.pathSegments.last);
      final candidate = _sanitize(last);
      if (candidate.isNotEmpty && extensionOf(candidate).isNotEmpty) {
        name = candidate;
      } else if (name.isEmpty) {
        name = 'download_${DateTime.now().millisecondsSinceEpoch}.bin';
      }
    }
    return name;
  }

  Future<void> cancel(DownloadTask task) async {
    _active[task.url]?.abort();
    _active.remove(task.url);
    task.status = DownloadStatus.failed;
    task.error = '已取消';
    notifyListeners();
    await _save();
  }

  /// 删除一条记录；文件若还在下载目录里也一并删掉
  Future<void> remove(DownloadTask task) async {
    if (task.status == DownloadStatus.downloading) await cancel(task);
    if (task.status != DownloadStatus.imported) {
      try {
        final f = File(task.path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    _tasks.remove(task);
    notifyListeners();
    await _save();
  }

  Future<void> clearFinished() async {
    _tasks.removeWhere(
      (t) =>
          t.status == DownloadStatus.imported ||
          t.status == DownloadStatus.failed ||
          t.status == DownloadStatus.notBook,
    );
    notifyListeners();
    await _save();
  }

  /// 开始下载；返回 null 表示已开始，否则是错误信息
  Future<String?> start({
    required String url,
    String? userAgent,
    String? suggestedName,
    String? contentDisposition,
    String? mimeType,
  }) async {
    await load();
    if (url.startsWith('data:')) return '这个链接是内嵌数据，无法下载';
    if (url.startsWith('blob:')) return '这个链接是临时生成的，请点击页面上的下载按钮';
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) return '下载链接无效';
    if (_active.containsKey(url)) return null;

    final dir = Directory(downloadsDir);
    if (!await dir.exists()) await dir.create(recursive: true);
    final name = resolveFileName(
      url: url,
      suggested: suggestedName,
      contentDisposition: contentDisposition,
      mimeType: mimeType,
    );
    var target = File('${dir.path}${Platform.pathSeparator}$name');
    var n = 1;
    while (await target.exists()) {
      final base = name.replaceAll(RegExp(r'\.[^.]+$'), '');
      final ext = extensionOf(name);
      target = File('${dir.path}${Platform.pathSeparator}$base ($n).${ext.isEmpty ? 'bin' : ext}');
      n++;
    }
    // 重名文件已入库时，直接用旧文件
    final task = DownloadTask(url: url, fileName: target.uri.pathSegments.last, path: target.path);
    _tasks.add(task);
    notifyListeners();

    try {
      final cookies = await CookieManager.instance().getCookies(url: WebUri(uri.toString()));
      final cookieHeader = cookies.map((c) => '${c.name}=${c.value}').join('; ');
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 30);
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 30));
      request.followRedirects = true;
      request.maxRedirects = 8;
      final ua = (userAgent == null || userAgent.isEmpty)
          ? 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36'
          : userAgent;
      request.headers.set(HttpHeaders.userAgentHeader, ua);
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      if (cookieHeader.isNotEmpty) request.headers.set(HttpHeaders.cookieHeader, cookieHeader);
      request.headers.set(HttpHeaders.refererHeader, uri.origin);

      _active[url] = request;
      final response = await request.close().timeout(const Duration(seconds: 60));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      // 重定向后实际资源名可能更准，若之前没扩展名则按响应头再猜一次
      var finalName = task.fileName;
      final disposition = response.headers.value('content-disposition');
      final responseMime = response.headers.contentType?.mimeType;
      if (!isSupportedBookFile(finalName) && (disposition != null || responseMime != null)) {
        final better = resolveFileName(
          url: response.redirects.isNotEmpty ? response.redirects.last.location.toString() : url,
          suggested: finalName,
          contentDisposition: disposition,
          mimeType: responseMime ?? mimeType,
        );
        if (isSupportedBookFile(better) && better != finalName) {
          final renamed = File('${dir.path}${Platform.pathSeparator}$better');
          if (!await renamed.exists()) {
            target = renamed;
            finalName = better;
            task.fileName = better;
            task.path = renamed.path;
          }
        }
      }
      task.total = response.contentLength;
      if (task.total <= 0) task.total = 0;
      notifyListeners();

      final sink = target.openWrite();
      var lastNotify = DateTime.now();
      await for (final chunk in response) {
        sink.add(chunk);
        task.received += chunk.length;
        if (DateTime.now().difference(lastNotify).inMilliseconds > 150) {
          lastNotify = DateTime.now();
          notifyListeners();
        }
      }
      await sink.flush();
      await sink.close();
      client.close();
      _active.remove(url);
      if (task.received == 0) throw const FileSystemException('文件为空');
      task.status = DownloadStatus.done;
      notifyListeners();
      await _save();
      unawaited(importToLibrary(task));
      return null;
    } catch (e) {
      _active.remove(url);
      if (task.status != DownloadStatus.failed) {
        task.status = DownloadStatus.failed;
        task.error = e is String ? e : (e.toString().replaceAll(RegExp(r'^SocketException:|^HttpException:|^TimeoutException: '), ''));
      }
      notifyListeners();
      await _save();
      final message = task.error;
      return message ?? '下载失败';
    }
  }

  /// 下载完成后入库：复制进书库、解析、保存索引、标记坚果云同步
  Future<void> importToLibrary(DownloadTask task) async {
    if (task.status == DownloadStatus.imported) return;
    if (!task.isBook || !await File(task.path).exists()) {
      task.status = DownloadStatus.notBook;
      notifyListeners();
      await _save();
      return;
    }
    task.status = DownloadStatus.importing;
    notifyListeners();
    try {
      final book = await LibraryService.instance.importExternal(task.path);
      if (book == null) {
        task.status = DownloadStatus.failed;
        task.error = '无法解析这本书（扫描版 PDF / 旧版 DOC 不支持）';
      } else {
        task
          ..status = DownloadStatus.imported
          ..bookId = book.id
          ..bookTitle = book.title;
        // 已复制进书库目录，下载目录里的副本可以删掉
        if (File(task.path).absolute.path != File(book.filePath).absolute.path) {
          try {
            await File(task.path).delete();
          } catch (_) {}
        }
        task.path = book.filePath;
        LibraryService.instance.refresh();
        NutstoreService.instance.markDirty();
      }
    } catch (e) {
      task.status = DownloadStatus.failed;
      task.error = '入库失败：$e';
    }
    notifyListeners();
    await _save();
  }
}
