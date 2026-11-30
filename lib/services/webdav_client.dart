import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一次 WebDAV 请求失败：状态码 + 服务端返回的一句话。
class WebDavException implements Exception {
  const WebDavException(this.status, this.message);

  final int status;
  final String message;

  bool get notFound => status == 404;
  bool get conflict => status == 412;
  bool get unauthorised => status == 401 || status == 403;
  bool get blocked => status == 503;

  @override
  String toString() => message;
}

/// WebDAV 里的一个文件或目录。
class DavEntry {
  const DavEntry({
    required this.path,
    required this.name,
    required this.folder,
    this.size = 0,
    this.modified,
    this.etag = '',
  });

  /// 相对服务器根（`/dav`）的路径，不带前导斜杠，例如 `Wisebook/books/a.txt`。
  final String path;
  final String name;
  final bool folder;
  final int size;
  final DateTime? modified;
  final String etag;
}

/// 极简 WebDAV 客户端，够坚果云用：PROPFIND / MKCOL / GET / PUT / DELETE。
///
/// 认证是 HTTP Basic：坚果云要求用「账号 + 应用密码」，不能直接用登录密码。
class WebDavClient {
  WebDavClient({
    required this.username,
    required this.password,
    this.baseUrl = 'https://dav.jianguoyun.com/dav',
  });

  final String username;
  final String password;
  final String baseUrl;

  HttpClient? _http;

  HttpClient get _client => _http ??= HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 6)
    ..userAgent = 'Wisebook/1.9 WebDAV';

  String get _auth =>
      'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  Uri _uri(String path) {
    final clean = path.replaceAll(RegExp(r'^/'), '');
    final encoded = clean
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    return Uri.parse('$baseUrl/$encoded');
  }

  Future<HttpClientResponse> _send(
    String method,
    String path, {
    String? contentType,
    List<int>? body,
    Map<String, String> extra = const {},
  }) async {
    final uri = _uri(path);
    final request = await _client.openUrl(method, uri);
    request.headers.set(HttpHeaders.authorizationHeader, _auth);
    if (contentType != null) {
      request.headers.set(HttpHeaders.contentTypeHeader, contentType);
    }
    extra.forEach(request.headers.set);
    if (body != null) request.headers.contentLength = body.length;
    if (body != null) request.add(body);
    final response = await request.close();
    if (response.statusCode == 401 || response.statusCode == 403) {
      await response.drain<void>();
      throw const WebDavException(401, '坚果云拒绝了这个账号或应用密码');
    }
    return response;
  }

  static const String _props =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop>'
      '<d:resourcetype/><d:getcontentlength/>'
      '<d:getlastmodified/><d:getetag/>'
      '</d:prop></d:propfind>';

  Future<List<DavEntry>> _propfind(String path, String depth) async {
    final response = await _send(
      'PROPFIND',
      path,
      contentType: 'application/xml; charset=utf-8',
      body: utf8.encode(_props),
      extra: {'Depth': depth},
    );
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode == 404) return const [];
    if (response.statusCode >= 400) {
      throw WebDavException(response.statusCode, '目录读取失败(${response.statusCode})');
    }
    final entries = _parse(text);
    if (depth == '0') return entries;
    // Depth 1 会把自身也返回，按路径过滤掉。
    final self = path.replaceAll(RegExp(r'^/'), '').replaceAll(RegExp(r'/$'), '');
    return entries.where((e) => e.path.isNotEmpty && e.path != self).toList();
  }

  List<DavEntry> _parse(String xml) =>
      parseDavMultistatus(xml, baseUrl: baseUrl);

  /// 读一个目录（不存在返回空）。
  Future<List<DavEntry>> list(String path) => _propfind(path, '1');

  /// 读一个文件 / 目录的元信息；不存在返回 null。
  Future<DavEntry?> stat(String path) async {
    final entries = await _propfind(path, '0');
    return entries.isEmpty ? null : entries.first;
  }

  /// 逐级创建目录，已存在时静默跳过。
  Future<void> ensureDir(String path) async {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    var current = '';
    for (final segment in segments) {
      current = current.isEmpty ? segment : '$current/$segment';
      final response = await _send('MKCOL', current);
      await response.drain<void>();
      // 405 已存在，301/302 已重定向到已有目录，都算成功。
      if (response.statusCode >= 400 && response.statusCode != 405) {
        if (response.statusCode == 503) {
          throw const WebDavException(
            503,
            '坚果云暂时限制了请求频率，请等几分钟再同步',
          );
        }
        throw WebDavException(
          response.statusCode,
          '创建目录 $current 失败(${response.statusCode})',
        );
      }
    }
  }

  Future<List<int>> getBytes(String path) async {
    final response = await _send('GET', path);
    if (response.statusCode == 404) {
      await response.drain<void>();
      throw const WebDavException(404, '文件不存在');
    }
    if (response.statusCode >= 400) {
      await response.drain<void>();
      throw WebDavException(response.statusCode, '下载失败(${response.statusCode})');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
    }
    return bytes;
  }

  Future<void> download(String path, File target) async {
    final response = await _send('GET', path);
    if (response.statusCode >= 400) {
      await response.drain<void>();
      throw WebDavException(
        response.statusCode,
        response.statusCode == 404 ? '文件不存在' : '下载失败(${response.statusCode})',
      );
    }
    await target.parent.create(recursive: true);
    final sink = target.openWrite();
    try {
      await sink.addStream(response);
    } finally {
      await sink.close();
    }
  }

  /// 上传一段内容，返回带 ETag 的元信息。
  Future<DavEntry> putBytes(
    String path,
    List<int> bytes, {
    String contentType = 'application/json; charset=utf-8',
    String? ifMatch,
  }) async {
    final response = await _send(
      'PUT',
      path,
      contentType: contentType,
      body: bytes,
      extra: {if (ifMatch != null && ifMatch.isNotEmpty) 'If-Match': '"$ifMatch"'},
    );
    await response.drain<void>();
    if (response.statusCode >= 400) {
      throw WebDavException(response.statusCode, '上传 $path 失败(${response.statusCode})');
    }
    final etag = (response.headers.value('etag') ?? '').replaceAll('"', '');
    if (etag.isNotEmpty) {
      return DavEntry(path: path, name: path.split('/').last, folder: false, etag: etag, size: bytes.length);
    }
    return await stat(path) ??
        DavEntry(path: path, name: path.split('/').last, folder: false, size: bytes.length);
  }

  Future<DavEntry> putFile(String path, File source) async {
    final length = await source.length();
    final request = await _client.openUrl('PUT', _uri(path));
    request.headers.set(HttpHeaders.authorizationHeader, _auth);
    request.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/octet-stream',
    );
    request.headers.contentLength = length;
    await request.addStream(source.openRead());
    final response = await request.close();
    await response.drain<void>();
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const WebDavException(401, '坚果云拒绝了这个账号或应用密码');
    }
    if (response.statusCode >= 400) {
      throw WebDavException(response.statusCode, '上传 $path 失败(${response.statusCode})');
    }
    final etag = (response.headers.value('etag') ?? '').replaceAll('"', '');
    if (etag.isNotEmpty) {
      return DavEntry(
        path: path,
        name: path.split('/').last,
        folder: false,
        etag: etag,
        size: length,
      );
    }
    return await stat(path) ??
        DavEntry(path: path, name: path.split('/').last, folder: false, size: length);
  }

  Future<void> delete(String path) async {
    final response = await _send('DELETE', path);
    await response.drain<void>();
    if (response.statusCode >= 400 && response.statusCode != 404) {
      throw WebDavException(response.statusCode, '删除失败(${response.statusCode})');
    }
  }
}

/// 解析 WebDAV 的 multistatus 响应。
///
/// 坚果云返回的 href 是百分号编码的绝对路径（`/dav/Wisebook/books/%E4%B9%A6.txt`），
/// 这里统一解成相对服务器根的路径。
List<DavEntry> parseDavMultistatus(String xml, {required String baseUrl}) {
  final blocks = RegExp(
    r'<(?:[A-Za-z0-9]+:)?response\b[^>]*>(.*?)</(?:[A-Za-z0-9]+:)?response>',
    dotAll: true,
  ).allMatches(xml);
  final root = Uri.parse(baseUrl).path.replaceAll(RegExp(r'/+$'), '');
  final out = <DavEntry>[];
  for (final block in blocks) {
    final body = block.group(1) ?? '';
    String pick(String tag) {
      final match = RegExp(
        '<(?:[A-Za-z0-9]+:)?' + tag + r'\b[^>]*>(.*?)</(?:[A-Za-z0-9]+:)?' + tag + '>',
        dotAll: true,
      ).firstMatch(body);
      return match?.group(1)?.trim() ?? '';
    }

    final href = pick('href');
    if (href.isEmpty) continue;
    var value = href;
    if (value.startsWith('http://') || value.startsWith('https://')) {
      value = Uri.parse(value).path;
    }
    value = Uri.decodeComponent(value);
    if (root.isNotEmpty && value.startsWith(root)) {
      value = value.substring(root.length);
    }
    final path = value.replaceAll(RegExp(r'^/'), '').replaceAll(RegExp(r'/$'), '');
    final etag = pick('getetag').replaceAll('"', '');
    DateTime? modified;
    final date = pick('getlastmodified');
    if (date.isNotEmpty) {
      try {
        modified = HttpDate.parse(date);
      } catch (_) {
        modified = DateTime.tryParse(date);
      }
    }
    out.add(
      DavEntry(
        path: path,
        name: path.split('/').last,
        folder: body.contains('collection'),
        size: int.tryParse(pick('getcontentlength')) ?? 0,
        modified: modified,
        etag: etag,
      ),
    );
  }
  return out;
}
