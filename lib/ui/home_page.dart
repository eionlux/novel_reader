import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/app_settings.dart';
import '../services/library_service.dart';
import '../services/nutstore_service.dart';
import 'app_theme.dart';
import 'book_cover.dart';
import 'book_detail_page.dart';
import 'import_sheet.dart';
import 'library_list_page.dart';
import 'book_reader_page.dart';
import 'reading_stats_page.dart';
import 'shelf_picker.dart';
import 'strings.dart';

/// 首页：四个快捷入口 + 可独立滚动的书库抽屉
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final LibraryService _lib = LibraryService.instance;
  final AppSettings _settings = AppSettings.instance;
  final DraggableScrollableController _sheetController =
      DraggableScrollableController();
  double _sheetSize = 0.5;
  double _bodyHeight = 720;
  double _maxSheetSize = 1.0;
  double _collapsedSheetSize = 0.5;
  String _recentChapterTitle = '';
  String _recentChapterKey = '';
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _lib.addListener(_onChanged);
    _settings.addListener(_onChanged);
    unawaited(_loadRecentChapter());
  }

  @override
  void dispose() {
    _lib.removeListener(_onChanged);
    _settings.removeListener(_onChanged);
    _sheetController.dispose();
    super.dispose();
  }

  void _onDrawerHandleStart(DragStartDetails details) {
    if (_sheetController.isAttached) {
      _sheetSize = _sheetController.size;
    }
  }

  void _onDrawerHandleUpdate(DragUpdateDetails details) {
    if (!_sheetController.isAttached) return;
    final next = (_sheetSize - details.delta.dy / _bodyHeight).clamp(
      _collapsedSheetSize,
      _maxSheetSize,
    );
    _sheetSize = next;
    _sheetController.jumpTo(next);
  }

  void _onDrawerHandleEnd(DragEndDetails details) {
    if (!_sheetController.isAttached) return;
    final target = _sheetSize >= (_collapsedSheetSize + _maxSheetSize) / 2
        ? _maxSheetSize
        : _collapsedSheetSize;
    _sheetController.animateTo(
      target,
      duration: Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_loadRecentChapter());
  }

  Book? get _recentBook {
    final list =
        _lib.books
            .where(
              (b) =>
                  !b.trashed &&
                  (b.progress > 0 ||
                      b.lastChapter > 0 ||
                      b.lastCharOffset > 0 ||
                      b.lastOpenedAt.isAfter(b.addedAt)),
            )
            .toList()
          ..sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));
    return list.isEmpty ? null : list.first;
  }

  Future<void> _loadRecentChapter() async {
    final book = _recentBook;
    if (book == null) {
      if (_recentChapterTitle.isNotEmpty) {
        setState(() => _recentChapterTitle = '');
      }
      _recentChapterKey = '';
      return;
    }
    final key =
        '${book.id}|${book.lastChapter}|${book.chapterCount}|${book.parserVersion}';
    if (key == _recentChapterKey) return;
    _recentChapterKey = key;
    final chapters = await _lib.chaptersFor(book);
    if (!mounted || _recentBook?.id != book.id || _recentChapterKey != key) {
      return;
    }
    final index = chapters.isEmpty
        ? 0
        : book.lastChapter.clamp(0, chapters.length - 1);
    setState(() {
      _recentChapterTitle = chapters.isEmpty ? '' : chapters[index].title;
    });
  }

  List<Book> get _allBooks {
    final list = _lib.books.where((b) => !b.trashed).toList();
    final cmpMode = _settings.sortMode;
    list.sort((a, b) {
      final cmp = cmpMode == 'viewed'
          ? a.lastOpenedAt.compareTo(b.lastOpenedAt)
          : a.addedAt.compareTo(b.addedAt);
      return _settings.sortDesc ? -cmp : cmp;
    });
    return list;
  }

  int _count(String mode) {
    final source = _lib.books;
    switch (mode) {
      case 'favorites':
        return source.where((b) => b.favorite && !b.trashed).length;
      case 'viewed':
        return source
            .where(
              (b) =>
                  !b.trashed &&
                  (b.progress > 0 || b.lastOpenedAt.isAfter(b.addedAt)),
            )
            .length;
      case 'trash':
        return source.where((b) => b.trashed).length;
      default:
        return source.where((b) => !b.trashed).length;
    }
  }

  void _openDetail(Book book) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => BookDetailPage(book: book)));
  }

  Future<void> _openReader(Book book) async {
    final error = await NutstoreService.instance.prepareForReading(book);
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    if (!mounted) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => BookReaderPage(book: book)));
    if (mounted) setState(() {});
  }

  void _openList(String mode) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => LibraryListPage(mode: mode)));
  }

  /// 首页刷新：立刻和坚果云对一次索引，顺便把本地永久删除的书从云端删掉。
  Future<void> _refreshCloud() async {
    if (_refreshing) return;
    final nut = NutstoreService.instance;
    if (!nut.connected) {
      _snack('还没有连接坚果云，请先在设置里填写账号');
      return;
    }
    if (nut.syncing) {
      _snack('正在同步，请稍候');
      return;
    }
    setState(() => _refreshing = true);
    try {
      await nut.syncNow();
      if (!mounted) return;
      _snack(nut.lastError ?? '已从坚果云刷新');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _showSortMenu() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 16, 18, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  L.t('排序'),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primaryText,
                  ),
                ),
                SizedBox(height: 8),
                _radioRow(
                  ctx,
                  L.t('按导入时间'),
                  _settings.sortMode == 'added',
                  () async {
                    await _settings.setSortMode('added');
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                ),
                _radioRow(
                  ctx,
                  L.t('按查看时间'),
                  _settings.sortMode == 'viewed',
                  () async {
                    await _settings.setSortMode('viewed');
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                ),
                Divider(height: 20),
                _radioRow(ctx, L.t('倒序'), _settings.sortDesc, () async {
                  if (!_settings.sortDesc) await _settings.toggleSortOrder();
                  if (ctx.mounted) Navigator.of(ctx).pop();
                }),
                _radioRow(ctx, L.t('正序'), !_settings.sortDesc, () async {
                  if (_settings.sortDesc) await _settings.toggleSortOrder();
                  if (ctx.mounted) Navigator.of(ctx).pop();
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _radioRow(
    BuildContext ctx,
    String label,
    bool selected,
    VoidCallback onTap,
  ) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(
        label,
        style: TextStyle(fontSize: 14, color: AppTheme.primaryText),
      ),
      trailing: selected
          ? Icon(Icons.check, size: 19, color: AppTheme.accent)
          : null,
      onTap: onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final books = _allBooks;
    final recent = _recentBook;
    final compact = _settings.layout == 'compact';
    return Scaffold(
      backgroundColor: Colors.transparent,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        flexibleSpace: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              decoration: BoxDecoration(
                color: AppTheme.canvas.withValues(alpha: 0.72),
                border: Border(
                  bottom: BorderSide(
                    color: AppTheme.divider.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ),
          ),
        ),
        titleSpacing: 22,
        title: Text(
          L.t('Wisebook'),
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: AppTheme.primaryText,
            letterSpacing: 1,
          ),
        ),
        actions: [
          IconButton(
            tooltip: L.t('刷新同步'),
            onPressed: _refreshing ? null : _refreshCloud,
            icon: _refreshing
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.secondaryText,
                    ),
                  )
                : Icon(
                    Icons.refresh,
                    size: 21,
                    color: AppTheme.secondaryText,
                  ),
          ),
          IconButton(
            tooltip: L.t('阅读统计'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const ReadingStatsPage(),
              ),
            ),
            icon: Icon(
              Icons.insights_outlined,
              size: 20,
              color: AppTheme.secondaryText,
            ),
          ),
          IconButton(
            tooltip: L.t('布局'),
            onPressed: () => _settings.setLayout(compact ? 'loose' : 'compact'),
            icon: Icon(
              compact ? Icons.view_agenda_outlined : Icons.grid_view_outlined,
              size: 19,
              color: AppTheme.secondaryText,
            ),
          ),
          IconButton(
            tooltip: L.t('排序'),
            onPressed: _showSortMenu,
            icon: Icon(
              Icons.swap_vert,
              size: 21,
              color: AppTheme.secondaryText,
            ),
          ),
          IconButton(
            tooltip: L.t('添加与书库管理'),
            onPressed: () => showAddSourceSheet(context),
            icon: Icon(Icons.add_circle, size: 23, color: AppTheme.accent),
          ),
          SizedBox(width: 8),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, bodyConstraints) {
          _bodyHeight = bodyConstraints.maxHeight;
          // body 里的 MediaQuery 顶部 padding 会被 Scaffold 剥掉，
          // 直接取 View 的真实状态栏高度，保证卡片不被标题栏盖住。
          final view = View.of(context);
          final statusBar = view.viewPadding.top / view.devicePixelRatio;
          final topOffset = statusBar + kToolbarHeight;
          _maxSheetSize = bodyConstraints.maxHeight <= topOffset
              ? 1.0
              : (1 - topOffset / bodyConstraints.maxHeight).clamp(0.5, 1.0);
          final width = bodyConstraints.maxWidth;
          final height = bodyConstraints.maxHeight;
          // 顶部、快捷入口、继续阅读、全部书籍之间保持同样的留白。
          // 抽屉初始位置按内容实际高度计算，避免不同屏宽下间距忽大忽小。
          final contentWidth = width - 40;
          final recentCover = contentWidth < 360
              ? 68.0
              : (contentWidth < 620 ? 80.0 : 92.0);
          final recentHeight = recentCover / 0.72 + 30;
          final quickHeight = width >= 740 ? 70.0 : 150.8;
          final hasRecent = recent != null;
          final reserve = topOffset +
              18 +
              quickHeight +
              18 +
              (hasRecent ? recentHeight : 0) +
              18;
          // 横屏等矮屏下允许抽屉收得更低，保证继续阅读卡不被盖住。
          final collapsed = (1 - reserve / height).clamp(0.16, 0.66).toDouble();
          if (collapsed != _collapsedSheetSize) {
            _collapsedSheetSize = collapsed;
            if (!_sheetController.isAttached) {
              _sheetSize = collapsed;
            } else {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || !_sheetController.isAttached) return;
                _sheetController.animateTo(
                  collapsed,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                );
              });
            }
          }
          return Stack(
            children: [
              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: AppTheme.backgroundGradient,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(height: topOffset),
                      const SizedBox(height: 18),
                      Padding(
                        padding: EdgeInsets.fromLTRB(20, 0, 20, 0),
                        child: _quickSection(),
                      ),
                      if (recent != null)
                        _recentSection(recent)
                      else if (bodyConstraints.maxWidth >= 760) ...[
                        const SizedBox(height: 24),
                        _brandWatermark(),
                      ],
                      const SizedBox(height: 16),
                      const Expanded(child: SizedBox()),
                    ],
                  ),
                ),
              ),
              Positioned.fill(
                child: DraggableScrollableSheet(
                  controller: _sheetController,
                  initialChildSize: _collapsedSheetSize,
                  minChildSize: _collapsedSheetSize,
                  maxChildSize: _maxSheetSize,
                  snap: true,
                  snapSizes: [_collapsedSheetSize, _maxSheetSize],
                  builder: (ctx, scrollController) =>
                      _libraryDrawer(books, compact, scrollController),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ───────────────────────── 二级入口 ─────────────────────────

  Widget _quickSection() {
    final items = [
      (mode: 'favorites', icon: Icons.favorite_border, label: '我的喜爱'),
      (mode: 'added', icon: Icons.fiber_new_outlined, label: '最近添加'),
      (mode: 'viewed', icon: Icons.history, label: '阅读记录'),
      (mode: 'trash', icon: Icons.delete_outline, label: '回收站'),
    ];
    return LayoutBuilder(
      builder: (ctx, c) {
        final oneRow = c.maxWidth >= 700;
        final rows = oneRow
            ? [items]
            : [items.sublist(0, 2), items.sublist(2, 4)];
        return Container(
          key: const ValueKey('quick-entry-card'),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppTheme.divider.withValues(alpha: 0.85)),
            boxShadow: [
              BoxShadow(
                color: AppTheme.shadow,
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var row = 0; row < rows.length; row++) ...[
                  if (row > 0)
                    Divider(
                      height: 0.8,
                      thickness: 0.8,
                      indent: 13,
                      endIndent: 13,
                      color: AppTheme.divider.withValues(alpha: 0.75),
                    ),
                  SizedBox(
                    height: oneRow ? 68 : 74,
                    child: Row(
                      children: [
                        for (var i = 0; i < rows[row].length; i++) ...[
                          if (i > 0)
                            Container(
                              width: 0.8,
                              height: 34,
                              color: AppTheme.divider.withValues(alpha: 0.7),
                            ),
                          Expanded(
                            child: _quickCard(
                              mode: rows[row][i].mode,
                              icon: rows[row][i].icon,
                              label: rows[row][i].label,
                              count: _count(rows[row][i].mode),
                              compactCell: oneRow,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _recentSection(Book book) {
    final chapter = _recentChapterTitle.isEmpty
        ? '第 ${book.lastChapter + 1} 章'
        : _recentChapterTitle;
    final percent = (book.progress * 100).clamp(0, 100);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final narrow = constraints.maxWidth < 620;
          final veryNarrow = constraints.maxWidth < 360;
          final coverWidth = veryNarrow ? 68.0 : (narrow ? 80.0 : 92.0);
          final coverHeight = coverWidth / 0.72;
          final cardHeight = coverHeight + 30;
          return Container(
            key: const ValueKey('recent-reading-card'),
            height: cardHeight,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: AppTheme.divider.withValues(alpha: 0.85),
              ),
              boxShadow: [
                BoxShadow(
                  color: AppTheme.shadow,
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => _openReader(book),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    narrow ? 14 : 16,
                    15,
                    narrow ? 14 : 16,
                    15,
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: coverWidth,
                        height: coverHeight,
                        child: BookCover(
                          book: book,
                          radius: 12,
                          titleSize: narrow ? 11 : 12,
                          showProgress: false,
                        ),
                      ),
                      SizedBox(width: narrow ? 13 : 16),
                      Expanded(
                        child: SizedBox(
                          height: coverHeight,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.auto_stories_outlined,
                                    size: 14,
                                    color: AppTheme.accent,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    '继续阅读',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: AppTheme.accent,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    percent <= 0
                                        ? '未开始'
                                        : '已读 ${percent.toStringAsFixed(0)}%',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: AppTheme.secondaryText.withValues(
                                        alpha: 0.76,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    book.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: narrow ? 18.5 : 20,
                                      fontWeight: FontWeight.w600,
                                      height: 1.15,
                                      color: AppTheme.primaryText,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '读到：$chapter',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: narrow ? 12 : 12.5,
                                      height: 1.3,
                                      color: AppTheme.secondaryText,
                                    ),
                                  ),
                                ],
                              ),
                              Row(
                                children: [
                                  Expanded(
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(3),
                                      child: LinearProgressIndicator(
                                        value: book.progress
                                            .clamp(0.0, 1.0)
                                            .toDouble(),
                                        minHeight: 4,
                                        backgroundColor: AppTheme.divider
                                            .withValues(alpha: 0.55),
                                        valueColor:
                                            AlwaysStoppedAnimation<Color>(
                                              AppTheme.accent,
                                            ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    width: 26,
                                    height: 26,
                                    decoration: BoxDecoration(
                                      color: AppTheme.accent.withValues(
                                        alpha: 0.10,
                                      ),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      Icons.arrow_forward_rounded,
                                      size: 14,
                                      color: AppTheme.accent,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _brandWatermark() {
    final markColor = AppTheme.primaryText.withValues(
      alpha: AppTheme.isNight ? 0.10 : 0.065,
    );
    return IgnorePointer(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'W',
            style: TextStyle(
              fontSize: 54,
              height: 1,
              fontWeight: FontWeight.w700,
              fontFamily: 'Georgia',
              letterSpacing: 3,
              color: markColor,
            ),
          ),
          const SizedBox(height: 14),
          Container(
            width: 28,
            height: 1,
            color: AppTheme.divider.withValues(alpha: 0.9),
          ),
          const SizedBox(height: 12),
          Text(
            '万物皆可阅',
            style: TextStyle(
              fontSize: 11,
              letterSpacing: 5,
              color: AppTheme.secondaryText.withValues(alpha: 0.42),
            ),
          ),
        ],
      ),
    );
  }

  Widget _quickCard({
    required String mode,
    required IconData icon,
    required String label,
    required int count,
    required bool compactCell,
  }) {
    return InkWell(
      onTap: () => _openList(mode),
      child: LayoutBuilder(
        builder: (ctx, c) {
          final tight = c.maxWidth < 175;
          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tight ? 10 : 13,
              vertical: 10,
            ),
            child: Row(
              children: [
                Container(
                  width: tight ? 28 : 32,
                  height: tight ? 28 : 32,
                  decoration: BoxDecoration(
                    color: AppTheme.accent.withValues(alpha: 0.085),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    icon,
                    size: tight || compactCell ? 17 : 18,
                    color: AppTheme.accent,
                  ),
                ),
                SizedBox(width: tight ? 8 : 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        L.t(label),
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: tight ? 12 : 13,
                          fontWeight: FontWeight.w600,
                          height: 1.1,
                          color: AppTheme.primaryText,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '$count 本',
                        style: TextStyle(
                          fontSize: 10.5,
                          height: 1.1,
                          color: AppTheme.secondaryText.withValues(alpha: 0.8),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ───────────────────────── 书库抽屉（内部独立滚动） ─────────────────────────

  Widget _libraryDrawer(
    List<Book> books,
    bool compact,
    ScrollController controller,
  ) {
    return Container(
      key: const ValueKey('library-drawer'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        border: Border(top: BorderSide(color: AppTheme.divider)),
        boxShadow: [
          BoxShadow(
            color: AppTheme.shadow,
            blurRadius: 12,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Column(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: _onDrawerHandleStart,
            onVerticalDragUpdate: _onDrawerHandleUpdate,
            onVerticalDragEnd: _onDrawerHandleEnd,
            child: _drawerHeader(books.length),
          ),
          Expanded(
            child: CustomScrollView(
              controller: controller,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (books.isEmpty)
                  SliverFillRemaining(hasScrollBody: false, child: _emptyView())
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(20, 4, 20, 112),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                        // 小书库用稍大的封面，避免抽屉里只排一行、下半截空荡；
                        // 书多时再回到紧凑的四列。
                        maxCrossAxisExtent: compact
                            ? (books.length <= 6 ? 142.0 : 118.0)
                            : 190.0,
                        mainAxisSpacing: compact ? 14 : 22,
                        crossAxisSpacing: compact ? 12 : 20,
                        childAspectRatio: compact ? 0.58 : 0.62,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (ctx, i) => _bookTile(books[i], compact),
                        childCount: books.length,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _drawerHeader(int count) {
    return Container(
      height: 56,
      color: AppTheme.surface,
      child: Column(
        children: [
          Container(
            margin: EdgeInsets.only(top: 8),
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: AppTheme.primaryText.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(20, 9, 20, 5),
            child: Row(
              children: [
                Text(
                  L.t('全部书籍'),
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primaryText.withValues(alpha: 0.9),
                  ),
                ),
                SizedBox(width: 7),
                Text(
                  '$count 本',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppTheme.secondaryText.withValues(alpha: 0.68),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bookTile(Book book, bool compact) {
    return GestureDetector(
      onTap: () => _openDetail(book),
      onLongPress: () async {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: AppTheme.surface,
            title: Text(L.t('本书库删除'), style: TextStyle(fontSize: 16)),
            content: Text('《${book.title}》将移入回收站，原文件不会被删除。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(L.t('取消')),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(
                  L.t('删除'),
                  style: TextStyle(color: Colors.redAccent),
                ),
              ),
            ],
          ),
        );
        if (confirmed == true) await _lib.moveToTrash(book);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              BookCover(book: book, titleSize: compact ? 12.5 : 15),
              Positioned(
                top: 3,
                right: 3,
                child: Column(
                  children: [
                    Tooltip(
                      message: book.favorite ? '取消喜爱' : '我的喜爱',
                      child: GestureDetector(
                        onTap: () => _lib.toggleFavorite(book),
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: AppTheme.surface.withValues(alpha: 0.85),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            book.favorite
                                ? Icons.favorite
                                : Icons.favorite_border,
                            size: 14,
                            color: book.favorite
                                ? Colors.redAccent
                                : AppTheme.secondaryText,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: 5),
                    Tooltip(
                      message: book.shelfId.isEmpty ? '加入书架' : '已在书架',
                      child: GestureDetector(
                        onTap: () async {
                          await showAddToShelfSheet(context, book);
                          if (mounted) setState(() {});
                        },
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: AppTheme.surface.withValues(alpha: 0.85),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            book.shelfId.isEmpty ? Icons.add : Icons.check,
                            size: 15,
                            color: book.shelfId.isEmpty
                                ? AppTheme.accent
                                : AppTheme.secondaryText,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 7),
          Text(
            book.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 12 : 13,
              fontWeight: FontWeight.w600,
              color: AppTheme.primaryText,
            ),
          ),
          if (!compact) ...[
            SizedBox(height: 2),
            Text(
              '${book.author} · ${book.chapterCount} ${L.t('章')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: AppTheme.secondaryText),
            ),
          ],
        ],
      ),
    );
  }

  Widget _emptyView() {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 18, horizontal: 30),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.auto_stories_outlined,
            size: 44,
            color: AppTheme.accent.withValues(alpha: 0.45),
          ),
          SizedBox(height: 12),
          Text(
            '书库还是空的',
            style: TextStyle(fontSize: 15, color: AppTheme.primaryText),
          ),
          SizedBox(height: 6),
          Text(
            '点右上角 + 从本地、文件夹或坚果云导入电子书',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.6,
              color: AppTheme.secondaryText,
            ),
          ),
          SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.accent),
            onPressed: () => showAddSourceSheet(context),
            icon: Icon(Icons.add, size: 18),
            label: Text(L.t('导入电子书')),
          ),
        ],
      ),
    );
  }
}
