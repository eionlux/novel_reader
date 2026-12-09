import 'package:flutter/material.dart';

import 'rich_doc.dart';

/// Markdown 块到文本样式的映射。排版（量高度）和绘制都走这一个函数，
/// 保证分页时算的高度和真正画出来的高度一致。
TextStyle mdBlockStyle(MdBlock block, TextStyle base) {
  switch (block.kind) {
    case MdKind.h1:
      return base.copyWith(
        fontSize: base.fontSize! * 1.5,
        height: 1.45,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      );
    case MdKind.h2:
      return base.copyWith(
        fontSize: base.fontSize! * 1.28,
        height: 1.5,
        fontWeight: FontWeight.w700,
      );
    case MdKind.h3:
      return base.copyWith(
        fontSize: base.fontSize! * 1.14,
        height: 1.55,
        fontWeight: FontWeight.w600,
      );
    case MdKind.h4:
      return base.copyWith(
        fontSize: base.fontSize! * 1.04,
        height: 1.6,
        fontWeight: FontWeight.w600,
      );
    case MdKind.code:
      return base.copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: const ['monospace'],
        fontSize: base.fontSize! * 0.86,
        height: 1.6,
        letterSpacing: 0,
      );
    case MdKind.quote:
      return base.copyWith(
        fontSize: base.fontSize! * 0.96,
        color: base.color?.withValues(alpha: 0.78),
      );
    case MdKind.divider:
    case MdKind.image:
      return base;
    case MdKind.paragraph:
    case MdKind.bullet:
    case MdKind.ordered:
      return base;
  }
}

/// 块与块之间的间距（前向间距）。
double mdBlockGap(MdKind kind) => switch (kind) {
  MdKind.h1 => 22,
  MdKind.h2 => 18,
  MdKind.h3 => 14,
  MdKind.h4 => 12,
  MdKind.image => 14,
  MdKind.divider => 14,
  MdKind.code => 14,
  MdKind.quote => 12,
  MdKind.bullet => 6,
  MdKind.ordered => 6,
  MdKind.paragraph => 12,
};

/// 把块的行内片段变成 TextSpan（支持粗体 / 斜体 / 行内代码 / 删除线）。
TextSpan mdBlockSpan(MdBlock block, TextStyle base) {
  final style = mdBlockStyle(block, base);
  if (block.runs.isEmpty) return TextSpan(style: style, text: block.text);
  final children = <TextSpan>[];
  for (final run in block.runs) {
    var s = style;
    if (run.bold) s = s.copyWith(fontWeight: FontWeight.w700);
    if (run.italic) s = s.copyWith(fontStyle: FontStyle.italic);
    if (run.strike) s = s.copyWith(decoration: TextDecoration.lineThrough);
    if (run.code) {
      s = s.copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: const ['monospace'],
        fontSize: (base.fontSize! * 0.92),
        backgroundColor: base.color?.withValues(alpha: 0.06),
      );
    }
    children.add(TextSpan(text: run.text, style: s));
  }
  return TextSpan(style: style, children: children);
}

/// 只画块的某一段（分页时段落会被切开），片段内仍然保留行内样式。
TextSpan mdBlockSpanSlice(MdBlock block, int start, int end, TextStyle base) {
  final style = mdBlockStyle(block, base);
  if (block.runs.isEmpty) {
    return TextSpan(style: style, text: block.text.substring(start, end));
  }
  final children = <TextSpan>[];
  var cursor = 0;
  for (final run in block.runs) {
    final runStart = cursor;
    final runEnd = cursor + run.text.length;
    cursor = runEnd;
    if (runEnd <= start || runStart >= end) continue;
    final from = (start - runStart).clamp(0, run.text.length);
    final to = (end - runStart).clamp(0, run.text.length);
    if (to <= from) continue;
    var s = style;
    if (run.bold) s = s.copyWith(fontWeight: FontWeight.w700);
    if (run.italic) s = s.copyWith(fontStyle: FontStyle.italic);
    if (run.strike) s = s.copyWith(decoration: TextDecoration.lineThrough);
    if (run.code) {
      s = s.copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: const ['monospace'],
        fontSize: (base.fontSize! * 0.92),
        backgroundColor: base.color?.withValues(alpha: 0.06),
      );
    }
    children.add(TextSpan(text: run.text.substring(from, to), style: s));
  }
  return TextSpan(style: style, children: children);
}

/// 图片在页面里占的高度：按高宽比还原，最高不超过页高的 78%。
double mdImageHeight(MdBlock block, double width, double pageHeight) {
  final h = width * block.imageAspect;
  return h.clamp(40.0, pageHeight * 0.78);
}
