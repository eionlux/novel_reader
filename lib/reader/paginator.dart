import 'package:flutter/material.dart';

import 'md_layout.dart';
import 'rich_doc.dart';

/// 页内一段：引用第 [block] 个块的 [start]..[end]（块自身纯文本下标）。
class PageSeg {
  final int block;
  final int start;
  final int end;
  const PageSeg(this.block, this.start, this.end);
}

class TextPage {
  final int start;
  final int end;

  /// 富文本页的分段信息；普通纯文本页为 null。
  final List<PageSeg>? segs;

  const TextPage(this.start, this.end, {this.segs});

  int get length => end - start;
}

/// 按行切页：一次排版整章，再按行高累计切成页，保证页面不截断半行
List<TextPage> paginate({
  required String text,
  required TextStyle style,
  required double width,
  required double height,
}) {
  if (text.isEmpty) return const [TextPage(0, 0)];
  if (width <= 0 || height <= 0) return [TextPage(0, text.length)];

  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.left,
  )..layout(maxWidth: width);

  final metrics = painter.computeLineMetrics();
  if (metrics.isEmpty) {
    painter.dispose();
    return [TextPage(0, text.length)];
  }

  final tops = <double>[];
  var acc = 0.0;
  for (final m in metrics) {
    tops.add(acc);
    acc += m.height;
  }

  final pages = <TextPage>[];
  var line = 0;
  var cursor = 0;
  while (line < metrics.length) {
    final pageTop = tops[line];
    var lastLine = line;
    while (lastLine + 1 < metrics.length &&
        tops[lastLine + 1] + metrics[lastLine + 1].height - pageTop <=
            height + 0.5) {
      lastLine++;
    }
    final lineBottom = tops[lastLine] + metrics[lastLine].height;
    final probeY = (lineBottom - 1) <= pageTop ? lineBottom : lineBottom - 1;
    var end = painter.getPositionForOffset(Offset(width - 0.5, probeY)).offset;
    if (end <= cursor) end = cursor + 1;
    if (end > text.length) end = text.length;

    // 尽量在段落之间断页：最后 45% 范围内若有换行，就退回到该段末
    if (end < text.length) {
      final span = end - cursor;
      final minKeep = cursor + (span * 0.55).round();
      var cut = -1;
      for (var i = end - 1; i > minKeep; i--) {
        if (text[i] == '\n' && text[i - 1] != '\n') {
          cut = i;
          break;
        }
      }
      if (cut > cursor) end = cut;
    }

    pages.add(TextPage(cursor, end));

    cursor = end;
    while (cursor < text.length && (text[cursor] == '\n')) {
      cursor++;
    }
    line = lastLine + 1;
  }
  if (pages.isEmpty) pages.add(TextPage(0, text.length));
  painter.dispose();
  return pages;
}

int pageIndexForOffset(List<TextPage> pages, int offset) {
  for (var i = 0; i < pages.length; i++) {
    if (offset < pages[i].end) return i;
  }
  return pages.length - 1;
}

/// 富文本（Markdown）分页：按块量高度装箱，图片按高宽比占位，
/// 段落放不下时按整行切开，下一页接着排。
List<TextPage> paginateRich({
  required RichDoc doc,
  required TextStyle base,
  required double width,
  required double height,
}) {
  if (doc.blocks.isEmpty) return const [TextPage(0, 0)];
  if (width <= 0 || height <= 0) {
    return [TextPage(0, doc.plainText.length)];
  }

  final pages = <TextPage>[];
  var segs = <PageSeg>[];
  var used = 0.0;
  var pageStart = -1;
  var pageEnd = 0;

  void commit() {
    if (segs.isEmpty) return;
    pages.add(
      TextPage(pageStart < 0 ? 0 : pageStart, pageEnd, segs: List.of(segs)),
    );
    segs = <PageSeg>[];
    used = 0;
    pageStart = -1;
    pageEnd = 0;
  }

  void addSeg(int bi, MdBlock block, int from, int to) {
    if (pageStart < 0) pageStart = block.plainStart + from;
    final to2 = block.plainStart + to;
    if (to2 > pageEnd) pageEnd = to2;
    segs.add(PageSeg(bi, from, to));
  }

  for (var bi = 0; bi < doc.blocks.length; bi++) {
    final block = doc.blocks[bi];
    final gap = segs.isEmpty ? 0.0 : mdBlockGap(block.kind);

    if (block.isImage) {
      final h = mdImageHeight(block, width, height);
      if (segs.isNotEmpty && used + gap + h > height) commit();
      final g = segs.isEmpty ? 0.0 : gap;
      addSeg(bi, block, 0, 0);
      used += g + h;
      continue;
    }

    if (block.kind == MdKind.divider) {
      const h = 1.0;
      if (segs.isNotEmpty && used + gap + h > height) commit();
      final g = segs.isEmpty ? 0.0 : gap;
      addSeg(bi, block, 0, 0);
      used += g + h;
      continue;
    }

    final text = block.text;
    if (text.isEmpty) continue;

    var from = 0;
    while (from < text.length) {
      final g = segs.isEmpty ? 0.0 : gap;
      final avail = height - used - g;
      if (avail <= 0) {
        commit();
        continue;
      }
      final painter = TextPainter(
        text: mdBlockSpanSlice(block, from, text.length, base),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.left,
      )..layout(maxWidth: width);
      final total = painter.size.height;
      if (total <= avail + 0.5) {
        painter.dispose();
        addSeg(bi, block, from, text.length);
        used += g + total;
        from = text.length;
        break;
      }
      // 装不下：按整行算这一页能放多少
      final metrics = painter.computeLineMetrics();
      var lines = 0;
      var acc = 0.0;
      for (final m in metrics) {
        if (acc + m.height > avail + 0.5) break;
        acc += m.height;
        lines++;
      }
      if (lines <= 0) {
        painter.dispose();
        if (segs.isNotEmpty && used > 0.1) {
          commit();
          continue;
        }
        // 空页也放不下一行：把这一行整行放下，避免死循环
        var cut = _firstLineEnd(block, from, text.length, base, width);
        if (cut <= from) cut = text.length;
        addSeg(bi, block, from, cut);
        used = height;
        commit();
        from = _skipLeadingBreaks(text, cut);
        continue;
      }
      final pos = painter.getPositionForOffset(Offset(width - 0.5, acc - 1));
      painter.dispose();
      var cut = from + pos.offset;
      if (cut <= from) cut = from + 1;
      if (cut > text.length) cut = text.length;
      addSeg(bi, block, from, cut);
      used = height;
      commit();
      from = _skipLeadingBreaks(text, cut);
    }
  }
  commit();

  if (pages.isEmpty) pages.add(TextPage(0, doc.plainText.length));
  return pages;
}

int _skipLeadingBreaks(String text, int cut) {
  var i = cut;
  while (i < text.length && (text[i] == '\n' || text[i] == ' ')) {
    i++;
  }
  return i < text.length ? i : text.length;
}

int _firstLineEnd(
  MdBlock block,
  int from,
  int to,
  TextStyle base,
  double width,
) {
  final painter = TextPainter(
    text: mdBlockSpanSlice(block, from, to, base),
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.left,
  )..layout(maxWidth: width);
  final metrics = painter.computeLineMetrics();
  if (metrics.isEmpty) {
    painter.dispose();
    return to;
  }
  final pos = painter.getPositionForOffset(
    Offset(width - 0.5, metrics.first.height - 1),
  );
  painter.dispose();
  return from + pos.offset;
}
