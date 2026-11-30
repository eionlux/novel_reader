import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/services/nutstore_service.dart';
import 'package:novel_reader/services/webdav_client.dart';

const _sample = '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/Wisebook/books/</d:href>
    <d:propstat><d:prop>
      <d:resourcetype><d:collection/></d:resourcetype>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/Wisebook/books/%E9%9D%92%E5%B4%96%E8%AE%B0.txt</d:href>
    <d:propstat><d:prop>
      <d:resourcetype/>
      <d:getcontentlength>12345</d:getcontentlength>
      <d:getlastmodified>Fri, 27 Nov 2026 06:12:00 GMT</d:getlastmodified>
      <d:getetag>"abc123"</d:getetag>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/Wisebook/index.json</d:href>
    <d:propstat><d:prop>
      <d:resourcetype/>
      <d:getcontentlength>2048</d:getcontentlength>
      <d:getetag>"idx-1"</d:getetag>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
</d:multistatus>
''';

void main() {
  test('解析坚果云 multistatus：中文路径、目录、大小与 ETag', () {
    final entries = parseDavMultistatus(
      _sample,
      baseUrl: 'https://dav.jianguoyun.com/dav',
    );
    expect(entries, hasLength(3));

    expect(entries[0].path, 'Wisebook/books');
    expect(entries[0].folder, isTrue);

    expect(entries[1].path, 'Wisebook/books/青崖记.txt');
    expect(entries[1].name, '青崖记.txt');
    expect(entries[1].folder, isFalse);
    expect(entries[1].size, 12345);
    expect(entries[1].etag, 'abc123');
    expect(entries[1].modified!.toUtc().hour, 6);

    expect(entries[2].path, 'Wisebook/index.json');
    expect(entries[2].etag, 'idx-1');
  });

  test('坏 XML 不会抛异常，缺字段按空值处理', () {
    final entries = parseDavMultistatus(
      '<d:multistatus xmlns:d="DAV:"><d:response><d:href>/dav/W/</d:href>'
      '</d:response></d:multistatus>',
      baseUrl: 'https://dav.jianguoyun.com/dav',
    );
    expect(entries, hasLength(1));
    expect(entries.first.path, 'W');
    expect(entries.first.size, 0);
    expect(entries.first.etag, '');
  });

  test('云端文件名去掉非法字符并保留扩展名', () {
    expect(sanitizeRemoteName('a/b/c.txt'), 'c.txt');
    expect(sanitizeRemoteName('  青崖记.txt '), '青崖记.txt');
    expect(sanitizeRemoteName('bad:name?.txt'), 'bad_name_.txt');
    expect(sanitizeRemoteName('/'), 'untitled');
    final long = '${'书' * 200}.epub';
    final trimmed = sanitizeRemoteName(long);
    expect(trimmed.length, lessThanOrEqualTo(160));
    expect(trimmed.endsWith('.epub'), isTrue);
  });
}
