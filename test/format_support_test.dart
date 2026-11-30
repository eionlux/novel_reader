import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/services/book_downloader.dart';
import 'package:novel_reader/services/book_parser.dart';
import 'package:novel_reader/services/office_parser.dart';
import 'package:novel_reader/services/pdf_text_parser.dart';

void main() {
  group('格式白名单', () {
    test('新增格式都算支持的书籍', () {
      for (final ext in ['pdf', 'docx', 'odt', 'fb2', 'rtf', 'html', 'htm']) {
        expect(isSupportedBookFile('a/b/书.$ext'), isTrue, reason: ext);
        expect(isSupportedBookFile('书.${ext.toUpperCase()}'), isTrue, reason: ext);
      }
      expect(isSupportedBookFile('book.doc'), isFalse);
      expect(isSupportedBookFile('book.exe'), isFalse);
    });
  });

  group('RTF', () {
    test('中文 GBK 转义、\\u 转义、段落与跳过字体表', () {
      // "中" GBK = D6 D0，"文" = CE C4
      final rtf = '{\\rtf1\\ansi\\ansicpg936\\deff0{\\fonttbl{\\f0 SimSun;}}'
          '\\par \\u20320?\\u22909?'
          "\\par \\'d6\\'d0\\'ce\\'c4"
          "\\par Hello \\emdash  world\\tab!}";
      final doc = RtfParser.parse(Uint8List.fromList(latin1.encode(rtf)));
      expect(doc, isNotNull);
      final text = doc!.text;
      expect(text, contains('你好'));
      expect(text, contains('中文'));
      expect(text, contains('Hello — world\t!'));
      expect(text, isNot(contains('fonttbl')));
    });
  });

  group('HTML / FB2', () {
    test('HTML 去标签并保留段落', () {
      final html = '<html><head><title>测试书</title></head><body>'
          '<h1>第一章 开始</h1><p>第一段。<br>第二行。</p><p>第二段 &amp; 结束</p></body></html>';
      final doc = HtmlBookParser.parse(Uint8List.fromList(utf8.encode(html)));
      expect(doc!.title, '测试书');
      expect(doc.text, contains('第一章 开始\n\n第一段。\n第二行。\n\n第二段 & 结束'));
    });

    test('FB2 顶层 section 分章，取书名作者', () {
      final fb2 = '<?xml version="1.0"?><FictionBook><description><title-info>'
          '<genre>novel</genre><author><first-name>鲁迅</first-name><last-name/></author>'
          '<book-title>呐喊</book-title></title-info></description>'
          '<body><section><title><p>自序</p></title><p>我在年青时候也曾经做过许多梦。</p></section>'
          '<section><title><p>狂人日记</p></title><p>今天晚上，很好的月光。</p></section>'
          '</body></FictionBook>';
      final doc = Fb2Parser.parse(Uint8List.fromList(utf8.encode(fb2)));
      expect(doc!.title, '呐喊');
      expect(doc.author.trim(), '鲁迅');
      expect(doc.chapters, isNotNull);
      expect(doc.chapters!.map((c) => c.title), containsAll(['自序', '狂人日记']));
      expect(doc.chapters!.last.text, contains('很好的月光'));
    });
  });

  group('PDF', () {
    test('行合并成段落：缩进 / 句末短行 / 空行分段', () {
      final page = '　　这是第一段的第一行，很长很长很长很长很长很长很长\n'
          '这是第一段的第二行。\n'
          '　　这是第二段。\n'
          '\n'
          '第三段第一行 the quick brown fox jumps over\n'
          'third line here.\n';
      final out = joinPdfLines(page);
      expect(out.split('\n').length, 3);
      expect(out, startsWith('这是第一段的第一行，很长很长很长很长很长很长很长这是第一段的第二行。'));
      expect(out, contains('the quick brown fox jumps over third line here.'));
    });

    test('无文字层的文件返回 null', () {
      expect(extractPdfText(Uint8List.fromList(utf8.encode('%PDF-1.4 garbage'))), isNull);
    });
  });

  group('下载文件名', () {
    test('按 Content-Disposition / MIME / URL 推断扩展名', () {
      expect(
        BookDownloader.resolveFileName(
          url: 'https://x.org/dl/123',
          contentDisposition: 'attachment; filename="book.epub"',
        ),
        'book.epub',
      );
      expect(
        BookDownloader.resolveFileName(url: 'https://x.org/get/42', mimeType: 'application/pdf'),
        '42.pdf',
      );
      expect(BookDownloader.resolveFileName(url: 'https://x.org/files/novel.mobi'), 'novel.mobi');
      expect(
        BookDownloader.resolveFileName(url: 'https://x.org/a/b/', suggested: 'weird:name?.txt'),
        'weird_name_.txt',
      );
    });
  });
}
