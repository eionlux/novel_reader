/// Markdown 书籍的排版模型：把 .md 原文解析成一串块（标题 / 段落 / 引用 /
/// 列表 / 代码 / 图片 / 分隔线），阅读页按块排版分页，因此图片、标题字号、
/// 引用条、代码底色都能真实画出来，而不是被压成一行行纯文本。
library;

enum MdKind { h1, h2, h3, h4, paragraph, quote, bullet, ordered, code, image, divider }

/// 行内样式片段。
class MdRun {
  final String text;
  final bool bold;
  final bool italic;
  final bool code;
  final bool strike;

  const MdRun(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.code = false,
    this.strike = false,
  });
}

class MdBlock {
  final MdKind kind;

  /// 文本块的片段；图片块为空。
  final List<MdRun> runs;

  /// 文本块的纯文本（runs 拼接），也是分页/进度换算的依据。
  final String text;

  /// 该块纯文本在整章纯文本中的起始下标。
  final int plainStart;

  /// 图片块的本地绝对路径（相对 md 文件解析后）。
  final String imagePath;

  /// 图片高宽比（高 / 宽）。
  final double imageAspect;

  /// 有序列表的序号（其他为 0）。
  final int number;

  const MdBlock({
    required this.kind,
    this.runs = const [],
    this.text = '',
    required this.plainStart,
    this.imagePath = '',
    this.imageAspect = 0.6,
    this.number = 0,
  });

  int get plainEnd => plainStart + text.length;

  bool get isImage => kind == MdKind.image && imagePath.isNotEmpty;
}

class RichDoc {
  final List<MdBlock> blocks;

  /// 整章纯文本：块文本按顺序用换行拼接（图片块只占一个换行）。
  final String plainText;

  const RichDoc({required this.blocks, required this.plainText});

  int get length => plainText.length;
}
