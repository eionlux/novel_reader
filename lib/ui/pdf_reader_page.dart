import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/book.dart';
import '../services/library_service.dart';
import '../services/nutstore_service.dart';
import '../services/pdf_render_service.dart';
import '../services/reading_stats_service.dart';
import '../services/reader_settings.dart';
import '../services/volume_paging.dart';
import 'app_theme.dart';

/// 扫描版 PDF：没有文字层，直接逐页显示系统渲染的原页图片。
class PdfReaderPage extends StatefulWidget {
  final Book book;

  const PdfReaderPage({super.key, required this.book});

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage>
    with WidgetsBindingObserver {
  late int _total;
  late int _page;
  late final PageController _controller;
  bool _chrome = true;
  bool _pageCountFailed = false;
  Timer? _saveTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _total = widget.book.pdfPages;
    _page = widget.book.lastChapter.clamp(0, _total > 0 ? _total - 1 : 0);
    _controller = PageController(initialPage: _page);
    ReadingStatsService.instance.startSession(widget.book);
    _resolveTotal();
    _enterImmersive();
    _initVolumePaging();
  }

  /// 音量键翻页与文字书共用同一个开关（阅读设置里的「音量键翻页」）。
  Future<void> _initVolumePaging() async {
    final settings = await ReaderSettings.load();
    if (!mounted || !settings.volumePaging) return;
    await VolumePaging.enable(
      onPrev: () => _volumeTurn(-1),
      onNext: () => _volumeTurn(1),
    );
  }

  void _volumeTurn(int delta) {
    if (!mounted || _total <= 0) return;
    final target = (_page + delta).clamp(0, _total - 1);
    if (target == _page) return;
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOut,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      ReadingStatsService.instance.endSession();
    } else if (state == AppLifecycleState.resumed) {
      ReadingStatsService.instance.startSession(widget.book);
    }
  }

  Future<void> _resolveTotal() async {
    if (_total > 1) return;
    final count = await PdfRenderService.pageCount(widget.book.filePath);
    if (!mounted) return;
    if (count == null || count <= 0) {
      setState(() => _pageCountFailed = true);
      return;
    }
    setState(() {
      _pageCountFailed = false;
      _total = count;
      _page = _page.clamp(0, count - 1);
    });
  }

  Future<void> _retryPageCount() async {
    setState(() => _pageCountFailed = false);
    await _resolveTotal();
  }

  Future<void> _enterImmersive() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ReadingStatsService.instance.endSession();
    unawaited(VolumePaging.disable());
    _saveTimer?.cancel();
    _flushProgress();
    _controller.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _onPageChanged(int page) {
    setState(() => _page = page);
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), _flushProgress);
  }

  void _flushProgress() {
    final book = widget.book;
    book.lastChapter = _page;
    book.progress = _total > 0 ? (_page + 1) / _total : 0;
    book.lastOpenedAt = DateTime.now();
    book.progressUpdatedAt = DateTime.now();
    book.updatedAt = DateTime.now();
    LibraryService.instance.save();
    unawaited(NutstoreService.instance.refreshProgress(book));
  }

  @override
  Widget build(BuildContext context) {
    final bg = AppTheme.canvas;
    return Scaffold(
      backgroundColor: bg,
      body: Stack(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _chrome = !_chrome),
            child: _total <= 0
                ? (_pageCountFailed
                      ? _pageCountError()
                      : const Center(child: CircularProgressIndicator()))
                : PageView.builder(
                    controller: _controller,
                    itemCount: _total,
                    onPageChanged: _onPageChanged,
                    itemBuilder: (context, index) => _PdfPage(
                      book: widget.book,
                      index: index,
                    ),
                  ),
          ),
          AnimatedOpacity(
            opacity: _chrome ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: IgnorePointer(
              ignoring: !_chrome,
              child: SafeArea(
                child: Column(
                  children: [
                    _topBar(),
                    const Spacer(),
                    _bottomBar(),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pageCountError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              size: 40,
              color: AppTheme.secondaryText,
            ),
            const SizedBox(height: 12),
            Text(
              'PDF 页数读取失败',
              style: TextStyle(fontSize: 15, color: AppTheme.primaryText),
            ),
            const SizedBox(height: 6),
            Text(
              '文件可能损坏、加密，或系统渲染器不支持。可以先用其他阅读器确认文件是否完整。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: AppTheme.secondaryText,
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton(
              onPressed: _retryPageCount,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 16, 10),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            AppTheme.canvas.withValues(alpha: 0.94),
            AppTheme.canvas.withValues(alpha: 0.0),
          ],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
            color: AppTheme.primaryText,
          ),
          Expanded(
            child: Text(
              widget.book.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                color: AppTheme.primaryText,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Text(
            '扫描版',
            style: TextStyle(fontSize: 11, color: AppTheme.secondaryText),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            AppTheme.canvas.withValues(alpha: 0.94),
            AppTheme.canvas.withValues(alpha: 0.0),
          ],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_total > 0)
            SliderTheme(
              data: SliderThemeData(
                trackHeight: 2,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                value: (_page + 1).toDouble().clamp(1, _total.toDouble()),
                min: 1,
                max: _total <= 1 ? 2 : _total.toDouble(),
                onChanged: (value) {
                  final target = value.round() - 1;
                  _controller.jumpToPage(target);
                },
              ),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${_page + 1} / ${_total <= 0 ? '?' : _total}',
                style: TextStyle(fontSize: 12, color: AppTheme.secondaryText),
              ),
              Text(
                '原页模式',
                style: TextStyle(fontSize: 12, color: AppTheme.secondaryText),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PdfPage extends StatefulWidget {
  final Book book;
  final int index;

  const _PdfPage({required this.book, required this.index});

  @override
  State<_PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<_PdfPage> {
  String? _path;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final path = await PdfRenderService.renderPage(
      widget.book.filePath,
      widget.index,
      width: 1240,
      cacheKey: widget.book.id,
    );
    if (!mounted) return;
    setState(() {
      _path = path;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final path = _path;
    if (path == null || !File(path).existsSync()) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Text(
            '这一页渲染失败',
            style: TextStyle(fontSize: 13, color: AppTheme.secondaryText),
          ),
        ),
      );
    }
    return InteractiveViewer(
      minScale: 1,
      maxScale: 4,
      child: Container(
        color: AppTheme.canvas,
        alignment: Alignment.center,
        child: Image.file(File(path), fit: BoxFit.contain, gaplessPlayback: true),
      ),
    );
  }
}
