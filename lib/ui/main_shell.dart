import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_settings.dart';
import '../services/book_parser.dart';
import '../services/cloud_account_service.dart';
import '../services/cover_service.dart';
import '../services/library_service.dart';
import '../services/nutstore_service.dart';
import '../services/open_file_service.dart';
import '../services/reading_stats_service.dart';
import '../services/shelf_service.dart';
import 'app_theme.dart';
import 'book_search_page.dart';
import 'glass/glass_nav_bar.dart';
import 'glass/liquid_glass.dart';
import 'home_page.dart';
import 'book_reader_page.dart';
import 'settings_page.dart';
import 'shelf_page.dart';

/// 主框架：底部四栏导航（首页 / 书架 / 寻书 / 设置）
class MainShell extends StatefulWidget {
  const MainShell({super.key, this.onBootSettled});

  /// 启动数据准备完成（或失败）时通知开屏层，避免开屏与主界面各走各的计时。
  final VoidCallback? onBootSettled;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  int _index = 0;
  bool _ready = false;
  String? _bootError;
  final AppSettings _settings = AppSettings.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings.addListener(_onSettingsChanged);
    _boot();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!AppSettings.instance.autoSync || !NutstoreService.instance.connected) {
      return;
    }
    if (state == AppLifecycleState.resumed) {
      // 回到前台先拉一次云端索引，另一台设备的新进度才能覆盖本地。
      unawaited(_autoSync());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // 退到后台立刻把本地进度写回，别等防抖计时器。
      unawaited(NutstoreService.instance.pushNow());
    }
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  void _selectTab(int index) {
    if (index == _index) return;
    setState(() => _index = index);
    HapticFeedback.selectionClick();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settings.removeListener(_onSettingsChanged);
    OpenFileService.instance.dispose();
    super.dispose();
  }

  Future<void> _boot() async {
    try {
      await AppSettings.instance.load();
      await ShelfService.instance.load();
      await LibraryService.instance.load();
      await ReadingStatsService.instance.load();
      await _normalizeShelfIds();
      await NutstoreService.instance.load();
      if (mounted) setState(() => _ready = true);
      widget.onBootSettled?.call();

      // 封面补齐与「打开方式」进来的文件都在后台处理，不阻塞启动
      unawaited(
        CoverService.instance.ensureCovers().then((_) {
          if (mounted) setState(() {});
        }),
      );
      unawaited(_openPendingExternal());
      OpenFileService.instance.startWatching((path) {
        unawaited(_openExternal(path));
      });

      // 启动后自动同步：拉云端索引合并书架，校验文件，上传本地新增并写回索引
      if (AppSettings.instance.autoSync && NutstoreService.instance.connected) {
        unawaited(_autoSync());
      }
    } catch (error) {
      if (mounted) setState(() => _bootError = error.toString());
      widget.onBootSettled?.call();
    }
  }

  Future<void> _normalizeShelfIds() async {
    final valid = ShelfService.instance.shelves.map((s) => s.id).toSet();
    var changed = false;
    for (final book in LibraryService.instance.books) {
      if (book.shelfId.isNotEmpty && !valid.contains(book.shelfId)) {
        book.shelfId = '';
        book.inShelf = false;
        changed = true;
      }
    }
    if (changed) await LibraryService.instance.save();
  }

  Future<void> _openPendingExternal() async {
    final path = await OpenFileService.instance.takeInitial();
    if (path != null) await _openExternal(path);
  }

  Future<void> _openExternal(String path) async {
    final book = await LibraryService.instance.importExternal(path);
    if (!mounted) return;
    if (book == null) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text('无法打开这个文件。支持 $kFormatDescription；$kFormatHint'),
          ),
        );
      return;
    }
    book.inShelf = false;
    book.shelfId = '';
    await LibraryService.instance.save();
    LibraryService.instance.refresh();
    unawaited(CoverService.instance.ensureCovers());
    if (!mounted) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => BookReaderPage(book: book)));
  }

  Future<void> _autoSync() async {
    try {
      await CloudAccountService.instance.ensureFresh();
      await NutstoreService.instance.syncNow();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      final error = _bootError;
      return Scaffold(
        backgroundColor: AppTheme.canvas,
        body: Center(
          child: error == null
              ? CircularProgressIndicator(color: AppTheme.accent)
              : Padding(
                  padding: EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.error_outline,
                        color: AppTheme.accent,
                        size: 42,
                      ),
                      SizedBox(height: 12),
                      Text(
                        '启动失败，请重试',
                        style: TextStyle(
                          fontSize: 16,
                          color: AppTheme.primaryText,
                        ),
                      ),
                      SizedBox(height: 8),
                      SelectableText(
                        error,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.secondaryText,
                        ),
                      ),
                      SizedBox(height: 18),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.accent,
                        ),
                        onPressed: () {
                          setState(() {
                            _bootError = null;
                            _ready = false;
                          });
                          _boot();
                        },
                        child: Text('重试'),
                      ),
                    ],
                  ),
                ),
        ),
      );
    }
    // The prism shader path only has a backdrop to bend where the engine
    // actually replays the layer behind a pane. On Windows it comes out a flat
    // tint, so the frosted fallback is what the desktop build uses.
    final glass =
        ui.ImageFilter.isShaderFilterSupported &&
        !Platform.isWindows &&
        !kIsWeb;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: LiquidGlassHost(
        enabled: glass,
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: AppTheme.backgroundGradient),
          child: Stack(
            children: [
              Positioned.fill(
                child: IndexedStack(
                  index: _index,
                  children: [
                    HomePage(),
                    ShelfPage(),
                    BookSearchPage(),
                    SettingsPage(),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _bottomNav(glass),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottomNav(bool glass) {
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        21,
        8,
        21,
        bottomInset < 12 ? 12 : bottomInset,
      ),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 352),
          child: SizedBox(
            height: 62,
            child: GlassNavBar(
              glass: glass,
              destinations: const [
                GlassNavDestination(
                  icon: Icons.home_outlined,
                  activeIcon: Icons.home,
                  label: '首页',
                ),
                GlassNavDestination(
                  icon: Icons.bookmarks_outlined,
                  activeIcon: Icons.bookmarks,
                  label: '书架',
                ),
                GlassNavDestination(
                  icon: Icons.travel_explore_outlined,
                  activeIcon: Icons.travel_explore,
                  label: '寻书',
                ),
                GlassNavDestination(
                  icon: Icons.settings_outlined,
                  activeIcon: Icons.settings,
                  label: '设置',
                ),
              ],
              selectedIndex: _index,
              onSelected: _selectTab,
            ),
          ),
        ),
      ),
    );
  }
}
