import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../reader/md_layout.dart';
import '../reader/paginator.dart';
import '../reader/rich_doc.dart';
import '../services/reader_settings.dart';
import 'reader_paper.dart';

/// 一页 Markdown 内容：按块画出标题 / 段落 / 引用 / 列表 / 代码 / 插图。
class RichPageView extends StatelessWidget {
  final RichDoc doc;
  final TextPage page;
  final ReaderSettings settings;
  final double contentWidth;
  final double contentHeight;

  const RichPageView({
    super.key,
    required this.doc,
    required this.page,
    required this.settings,
    required this.contentWidth,
    required this.contentHeight,
  });

  @override
  Widget build(BuildContext context) {
    final skin = settings.skin;
    final base = settings.textStyle;
    final width = contentWidth.clamp(1.0, 4000.0);
    final height = math.max(1.0, contentHeight);
    final segs = page.segs ?? const <PageSeg>[];
    final children = <Widget>[];
    for (var i = 0; i < segs.length; i++) {
      final seg = segs[i];
      if (seg.block < 0 || seg.block >= doc.blocks.length) continue;
      final block = doc.blocks[seg.block];
      final gap = i == 0 ? 0.0 : mdBlockGap(block.kind);
      Widget child;
      switch (block.kind) {
        case MdKind.image:
          child = ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.file(
              File(block.imagePath),
              width: width,
              height: mdImageHeight(block, width, height),
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
              errorBuilder: (ctx, error, stack) => const SizedBox.shrink(),
            ),
          );
        case MdKind.divider:
          child = Container(
            height: 1,
            color: skin.foreground.withValues(alpha: 0.14),
          );
        case MdKind.quote:
          child = Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
            decoration: BoxDecoration(
              color: skin.foreground.withValues(alpha: 0.035),
              border: Border(
                left: BorderSide(
                  color: skin.accent.withValues(alpha: 0.5),
                  width: 2.5,
                ),
              ),
            ),
            child: _text(block, seg, base),
          );
        case MdKind.code:
          child = Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              color: skin.foreground.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(6),
            ),
            child: _text(block, seg, base),
          );
        default:
          child = _text(block, seg, base);
      }
      children.add(
        Padding(padding: EdgeInsets.only(top: gap), child: child),
      );
    }
    return PaperBackground(
      skin: skin,
      child: SizedBox.expand(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            settings.marginH,
            math.max(10.0, settings.marginV * 0.45),
            settings.marginH,
            math.max(8.0, settings.marginV * 0.3),
          ),
          child: Align(
            alignment: Alignment.topLeft,
            child: MediaQuery.withNoTextScaling(
              child: ClipRect(
                child: SizedBox(
                  width: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: children,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _text(MdBlock block, PageSeg seg, TextStyle base) {
    return Text.rich(
      mdBlockSpanSlice(block, seg.start, seg.end, base),
      textAlign: settings.textAlign == 'justify'
          ? TextAlign.justify
          : TextAlign.left,
    );
  }
}
