import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../models/book.dart';
import '../services/book_downloader.dart';
import '../services/book_sites_service.dart';
import '../services/library_service.dart';
import 'app_theme.dart';
import 'book_reader_page.dart';
import 'strings.dart';

/// 寻书：内置浏览器。默认给一批公版书站，用户可自定义站点；
/// 页面里触发的下载会被接管，落到应用目录后自动入库并同步云端。
class BookSearchPage extends StatefulWidget {
  const BookSearchPage({super.key});

  @override
  State<BookSearchPage> createState() => _BookSearchPageState();
}

class _BookSearchPageState extends State<BookSearchPage> {
  InAppWebViewController? _controller;
  double _progress = 0;
  String _url = '';
  bool _canBack = false;
  bool _canForward = false;
  bool _loading = false;
  String? _error;
  bool _atHome = true;

  @override
  void initState() {
    super.initState();
    unawaited(BookSitesService.instance.load());
    unawaited(BookDownloader.instance.load());
    BookDownloader.instance.addListener(_refresh);
    BookSitesService.instance.addListener(_refresh);
  }

  @override
  void dispose() {
    BookDownloader.instance.removeListener(_refresh);
    BookSitesService.instance.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  String get _host {
    final uri = Uri.tryParse(_url);
    if (uri == null || uri.host.isEmpty) return '';
    return uri.host.replaceFirst(RegExp(r'^www\.'), '');
  }

  Future<void> _syncNav() async {
    final c = _controller;
    if (c == null) return;
    final back = await c.canGoBack();
    final forward = await c.canGoForward();
    if (!mounted) return;
    setState(() {
      _canBack = back;
      _canForward = forward;
    });
  }

  Future<void> _open(String target) async {
    var input = target.trim();
    if (input.isEmpty) return;
    final hasScheme = input.startsWith(RegExp(r'^[a-z][a-z0-9+.-]*://', caseSensitive: false));
    final looksLikeSite = RegExp(r'^[\w.-]+\.[a-z]{2,}(/|$)', caseSensitive: false).hasMatch(input);
    if (!hasScheme) {
      input = looksLikeSite ? 'https://$input' : 'https://www.bing.com/search?q=${Uri.encodeQueryComponent(input)}';
    }
    final uri = Uri.tryParse(input);
    if (uri == null) return;
    setState(() {
      _error = null;
      _atHome = false;
      _loading = true;
      _progress = 0;
    });
    await _controller?.loadUrl(urlRequest: URLRequest(url: WebUri(uri.toString())));
  }

  Future<void> _goHome() async {
    setState(() {
      _atHome = true;
      _error = null;
      _url = '';
      _progress = 0;
      _loading = false;
    });
    await _controller?.loadData(data: '<html><body style="background:#fff"></body></html>');
  }

  Future<void> _editAddress() async {
    final controller = TextEditingController(text: _atHome ? '' : (_host.isEmpty ? _url : _host));
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(L.t('搜索书名或输入网址'), style: TextStyle(fontSize: 16, color: AppTheme.primaryText)),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            onSubmitted: (v) => Navigator.of(ctx).pop(v),
            decoration: InputDecoration(hintText: 'gutenberg.org / 三体', hintStyle: TextStyle(color: AppTheme.secondaryText)),
            style: TextStyle(color: AppTheme.primaryText),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(L.t('取消'))),
            TextButton(onPressed: () => Navigator.of(ctx).pop(controller.text), child: Text(L.t('前往'))),
          ],
        );
      },
    );
    if (result != null && result.trim().isNotEmpty) await _open(result);
  }

  Future<void> _addSiteDialog({BookSite? initial}) async {
    final name = TextEditingController();
    final url = TextEditingController();
    final error = await showDialog<String>(
      context: context,
      builder: (ctx) {
        return _AddSiteDialog(name: name, url: url, initial: initial);
      },
    );
    if (error != null && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(error)));
    }
  }

  Future<void> _siteMenu(BookSite site) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Text(site.name, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.primaryText)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(site.url, style: TextStyle(fontSize: 12, color: AppTheme.secondaryText)),
            ),
            ListTile(
              leading: const Icon(Icons.open_in_new, size: 20),
              title: Text(L.t('打开'), style: TextStyle(fontSize: 14, color: AppTheme.primaryText)),
              onTap: () => Navigator.of(ctx).pop('open'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined, size: 20),
              title: Text(L.t('修改地址'), style: TextStyle(fontSize: 14, color: AppTheme.primaryText)),
              onTap: () => Navigator.of(ctx).pop('edit'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, size: 20, color: AppTheme.accent),
              title: Text(L.t('移除站点'), style: TextStyle(fontSize: 14, color: AppTheme.accent)),
              onTap: () => Navigator.of(ctx).pop('remove'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'open':
        await _open(site.url);
      case 'edit':
        await _addSiteDialog(initial: site);
      case 'remove':
        BookSitesService.instance.remove(site.id);
    }
  }

  Future<void> _showDownloads() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => const _DownloadsSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final dockRoom = 76 + (bottomInset < 12 ? 12.0 : bottomInset);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.isNight ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Padding(
        padding: EdgeInsets.only(top: MediaQuery.viewPaddingOf(context).top, bottom: dockRoom),
        child: Column(
          children: [
            _addressBar(),
            if (_loading) LinearProgressIndicator(value: _progress > 0 ? _progress : null, minHeight: 2, color: AppTheme.accent, backgroundColor: AppTheme.divider),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: InAppWebView(
                      initialData: InAppWebViewInitialData(data: '<html><body style="background:#fff"></body></html>'),
                      initialSettings: InAppWebViewSettings(
                        useOnDownloadStart: true,
                        javaScriptEnabled: true,
                        domStorageEnabled: true,
                        supportMultipleWindows: true,
                        javaScriptCanOpenWindowsAutomatically: false,
                        builtInZoomControls: true,
                        displayZoomControls: false,
                        thirdPartyCookiesEnabled: true,
                        mediaPlaybackRequiresUserGesture: true,
                        transparentBackground: true,
                      ),
                      onWebViewCreated: (c) {
                        _controller = c;
                      },
                      onLoadStart: (c, url) {
                        if (!mounted) return;
                        setState(() {
                          _loading = true;
                          _progress = 0;
                          _error = null;
                          if (url != null) _url = url.toString();
                        });
                      },
                      onLoadStop: (c, url) async {
                        if (!mounted) return;
                        setState(() {
                          _loading = false;
                          _progress = 1;
                          if (url != null) _url = url.toString();
                        });
                        await _syncNav();
                      },
                      onUpdateVisitedHistory: (c, url, isReload) async {
                        if (!mounted) return;
                        setState(() => _url = url?.toString() ?? '');
                        await _syncNav();
                      },
                      onProgressChanged: (c, progress) {
                        if (!mounted) return;
                        setState(() => _progress = progress / 100);
                      },
                      onReceivedError: (c, request, error) {
                        if (!mounted || request.isForMainFrame == false || _atHome) return;
                        setState(() {
                          _loading = false;
                          _error = error.description;
                        });
                      },
                      onDownloadStartRequest: (c, request) {
                        HapticFeedback.selectionClick();
                        unawaited(
                          BookDownloader.instance
                              .start(
                                url: request.url.toString(),
                                userAgent: request.userAgent,
                                suggestedName: request.suggestedFilename,
                                contentDisposition: request.contentDisposition,
                                mimeType: request.mimeType,
                              )
                              .then((err) {
                            if (err != null && mounted) {
                              ScaffoldMessenger.of(context)
                                ..hideCurrentSnackBar()
                                ..showSnackBar(SnackBar(content: Text(err)));
                            }
                          }),
                        );
                      },
                      onCreateWindow: (c, request) async {
                        await c.loadUrl(urlRequest: request.request);
                        return false;
                      },
                    ),
                  ),
                  if (_atHome) Positioned.fill(child: _startPage()),
                  if (_error != null && !_atHome) Positioned.fill(child: _errorPage()),
                ],
              ),
            ),
            _toolbar(),
          ],
        ),
      ),
    );
  }

  Widget _addressBar() {
    final label = _atHome
        ? L.t('寻书')
        : (_host.isEmpty ? L.t('寻书') : _host);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: Material(
        color: AppTheme.subtleCanvas,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: _editAddress,
          child: SizedBox(
            height: 42,
            child: Row(
              children: [
                const SizedBox(width: 12),
                Icon(Icons.search, size: 18, color: AppTheme.secondaryText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: _atHome ? AppTheme.secondaryText : AppTheme.primaryText),
                  ),
                ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.only(right: 12),
                    child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                else
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.refresh, size: 18, color: AppTheme.secondaryText),
                    tooltip: L.t('刷新'),
                    onPressed: _atHome ? null : () => _controller?.reload(),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbar() {
    final active = BookDownloader.instance.activeCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _toolButton(Icons.arrow_back_ios_new, L.t('后退'), _canBack && !_atHome, () async {
            await _controller?.goBack();
            await _syncNav();
          }),
          _toolButton(Icons.arrow_forward_ios, L.t('前进'), _canForward && !_atHome, () async {
            await _controller?.goForward();
            await _syncNav();
          }),
          _toolButton(Icons.grid_view_rounded, L.t('书站'), true, _goHome),
          _toolButton(Icons.stop_circle_outlined, L.t('停止'), _loading, () => _controller?.stopLoading()),
          Stack(
            clipBehavior: Clip.none,
            children: [
              _toolButton(Icons.download_rounded, L.t('下载'), true, _showDownloads),
              if (active > 0)
                Positioned(
                  right: 6,
                  top: 6,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(color: AppTheme.accent, shape: BoxShape.circle),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _toolButton(IconData icon, String tip, bool enabled, VoidCallback onTap) {
    return IconButton(
      tooltip: tip,
      onPressed: enabled ? onTap : null,
      icon: Icon(icon, size: 20, color: enabled ? AppTheme.primaryText : AppTheme.secondaryText.withValues(alpha: 0.4)),
    );
  }

  Widget _startPage() {
    final sites = BookSitesService.instance.sites;
    return ColoredBox(
      color: AppTheme.canvas,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          Text(
            L.t('常去的书站'),
            style: TextStyle(fontSize: 13, color: AppTheme.secondaryText, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: sites.length + 1,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.05,
            ),
            itemBuilder: (ctx, i) {
              if (i == sites.length) {
                return _siteCard(
                  name: L.t('添加书站'),
                  sub: L.t('自定义'),
                  letter: '+',
                  onTap: _addSiteDialog,
                );
              }
              final site = sites[i];
              return _siteCard(
                name: site.name,
                sub: site.host,
                letter: site.name.characters.first.toUpperCase(),
                onTap: () => _open(site.url),
                onLongPress: () => _siteMenu(site),
              );
            },
          ),
          const SizedBox(height: 18),
          Text(
            L.t('下载的电子书会自动加入「全部书籍」，登录会员并连接坚果云后同步到云端。'),
            style: TextStyle(fontSize: 12, color: AppTheme.secondaryText, height: 1.6),
          ),
          const SizedBox(height: 8),
          Text(
            L.t('请只从站点获取公版或已获授权的书籍。'),
            style: TextStyle(fontSize: 12, color: AppTheme.secondaryText, height: 1.6),
          ),
          if (BookSitesService.instance.sites.length < BookSitesService.defaults.length) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => BookSitesService.instance.restoreDefaults(),
                icon: Icon(Icons.restore, size: 16, color: AppTheme.secondaryText),
                label: Text(L.t('恢复内置书站'), style: TextStyle(fontSize: 12, color: AppTheme.secondaryText)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _siteCard({
    required String name,
    required String sub,
    required String letter,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
  }) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.divider),
          ),
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: AppTheme.accent, borderRadius: BorderRadius.circular(10)),
                child: Text(letter, style: TextStyle(color: AppTheme.onAccent, fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(height: 8),
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.primaryText)),
              const SizedBox(height: 2),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: AppTheme.secondaryText)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _errorPage() {
    return ColoredBox(
      color: AppTheme.canvas,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off, size: 40, color: AppTheme.secondaryText),
              const SizedBox(height: 12),
              Text(L.t('页面加载失败'), style: TextStyle(fontSize: 15, color: AppTheme.primaryText, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text(_error ?? '', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppTheme.secondaryText)),
              const SizedBox(height: 16),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppTheme.accent, foregroundColor: AppTheme.onAccent),
                onPressed: () => _controller?.reload(),
                child: Text(L.t('重试')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AddSiteDialog extends StatefulWidget {
  const _AddSiteDialog({required this.name, required this.url, this.initial});
  final TextEditingController name;
  final TextEditingController url;
  final BookSite? initial;

  @override
  State<_AddSiteDialog> createState() => _AddSiteDialogState();
}

class _AddSiteDialogState extends State<_AddSiteDialog> {
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initial != null) {
      widget.name.text = widget.initial!.name;
      widget.url.text = widget.initial!.url;
    }
  }

  void _submit() {
    final sites = BookSitesService.instance;
    final initial = widget.initial;
    if (initial != null) {
      // 修改：先移除再按新地址加回去
      sites.remove(initial.id);
    }
    final err = sites.add(widget.name.text, widget.url.text);
    if (err != null) {
      if (initial != null) sites.add(initial.name, initial.url);
      setState(() => _error = err);
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text(widget.initial == null ? L.t('添加书站') : L.t('修改书站'), style: TextStyle(fontSize: 16, color: AppTheme.primaryText)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: widget.name,
            style: TextStyle(color: AppTheme.primaryText),
            decoration: InputDecoration(hintText: L.t('名称（可不填）'), hintStyle: TextStyle(color: AppTheme.secondaryText)),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: widget.url,
            autofocus: widget.initial == null,
            keyboardType: TextInputType.url,
            style: TextStyle(color: AppTheme.primaryText),
            decoration: InputDecoration(hintText: 'https://', hintStyle: TextStyle(color: AppTheme.secondaryText)),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: TextStyle(fontSize: 12, color: AppTheme.accent)),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(L.t('取消'))),
        TextButton(onPressed: _submit, child: Text(L.t('保存'))),
      ],
    );
  }
}

class _DownloadsSheet extends StatefulWidget {
  const _DownloadsSheet();

  @override
  State<_DownloadsSheet> createState() => _DownloadsSheetState();
}

class _DownloadsSheetState extends State<_DownloadsSheet> {
  @override
  void initState() {
    super.initState();
    BookDownloader.instance.addListener(_refresh);
  }

  @override
  void dispose() {
    BookDownloader.instance.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _openBook(DownloadTask task) async {
    final id = task.bookId;
    if (id == null) return;
    Book? book;
    for (final b in LibraryService.instance.books) {
      if (b.id == id) book = b;
    }
    if (book == null || !mounted) return;
    final target = book;
    Navigator.of(context).pop();
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BookReaderPage(book: target)));
  }

  String _statusText(DownloadTask t) {
    switch (t.status) {
      case DownloadStatus.downloading:
        final mb = (t.received / 1024 / 1024).toStringAsFixed(1);
        return t.total > 0 ? '$mb MB / ${(t.total / 1024 / 1024).toStringAsFixed(1)} MB' : '$mb MB';
      case DownloadStatus.importing:
        return L.t('正在入库…');
      case DownloadStatus.imported:
        return '✓ ${L.t('已加入全部书籍')}${t.bookTitle == null ? '' : ' · ${t.bookTitle}'}';
      case DownloadStatus.notBook:
        return L.t('不是可阅读的电子书格式');
      case DownloadStatus.failed:
        return t.error ?? L.t('下载失败');
      case DownloadStatus.done:
        return L.t('下载完成');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tasks = BookDownloader.instance.tasks;
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  Text(L.t('下载'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppTheme.primaryText)),
                  const SizedBox(width: 8),
                  Text('${tasks.length}', style: TextStyle(fontSize: 11.5, color: AppTheme.secondaryText)),
                  const Spacer(),
                  if (tasks.any((t) => t.status == DownloadStatus.imported || t.status == DownloadStatus.failed || t.status == DownloadStatus.notBook))
                    TextButton(
                      onPressed: () => BookDownloader.instance.clearFinished(),
                      child: Text(L.t('清除记录'), style: TextStyle(fontSize: 12, color: AppTheme.secondaryText)),
                    ),
                ],
              ),
            ),
            Expanded(
              child: tasks.isEmpty
                  ? Center(
                      child: Text(L.t('还没有下载'), style: TextStyle(fontSize: 13, color: AppTheme.secondaryText)),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      itemCount: tasks.length,
                      separatorBuilder: (_, _) => Divider(height: 1, color: AppTheme.divider),
                      itemBuilder: (ctx, i) {
                        final t = tasks[i];
                        final downloading = t.status == DownloadStatus.downloading;
                        return ListTile(
                          leading: Icon(
                            t.status == DownloadStatus.imported
                                ? Icons.menu_book_rounded
                                : t.status == DownloadStatus.failed
                                ? Icons.error_outline
                                : Icons.description_outlined,
                            color: t.status == DownloadStatus.failed ? AppTheme.accent : AppTheme.secondaryText,
                          ),
                          title: Text(t.fileName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, color: AppTheme.primaryText)),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 4),
                              if (downloading)
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(3),
                                  child: LinearProgressIndicator(value: t.total > 0 ? t.progress : null, minHeight: 3, color: AppTheme.accent, backgroundColor: AppTheme.divider),
                                ),
                              const SizedBox(height: 4),
                              Text(_statusText(t), style: TextStyle(fontSize: 11.5, color: t.status == DownloadStatus.failed ? AppTheme.accent : AppTheme.secondaryText)),
                            ],
                          ),
                          trailing: trailingFor(t),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget? trailingFor(DownloadTask t) {
    switch (t.status) {
      case DownloadStatus.downloading:
        return TextButton(
          onPressed: () => BookDownloader.instance.cancel(t),
          child: Text(L.t('取消'), style: const TextStyle(fontSize: 12)),
        );
      case DownloadStatus.imported:
        return TextButton(
          onPressed: () => _openBook(t),
          child: Text(L.t('阅读'), style: const TextStyle(fontSize: 12)),
        );
      case DownloadStatus.failed:
      case DownloadStatus.notBook:
        return TextButton(
          onPressed: () => BookDownloader.instance.remove(t),
          child: Text(L.t('删除'), style: const TextStyle(fontSize: 12)),
        );
      case DownloadStatus.importing:
      case DownloadStatus.done:
        return const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2));
    }
  }
}
