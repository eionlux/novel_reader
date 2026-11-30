import 'package:flutter/material.dart';

import '../models/book.dart';
import 'pdf_reader_page.dart';
import 'reader_page.dart';

/// 统一入口：扫描版 PDF 走原页渲染，其余走文字阅读页。
class BookReaderPage extends StatelessWidget {
  final Book book;

  const BookReaderPage({super.key, required this.book});

  @override
  Widget build(BuildContext context) {
    if (book.scannedPdf) return PdfReaderPage(book: book);
    // 旧版本把「封面有文字、正文是扫描图」的 PDF 误判成文字版，
    // 只存下一章封面文字。这里对这类书目直接走原页模式。
    if (book.format == 'pdf' &&
        book.chapterCount <= 1 &&
        book.charCount < 1000) {
      return PdfReaderPage(book: book);
    }
    return ReaderPage(book: book);
  }
}

Future<void> openBook(BuildContext context, Book book) {
  return Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => BookReaderPage(book: book)));
}
