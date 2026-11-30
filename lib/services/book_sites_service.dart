import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_paths.dart';

/// 一个电子书站点
class BookSite {
  final String id;
  final String name;
  final String url;

  const BookSite({required this.id, required this.name, required this.url});

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'url': url};

  factory BookSite.fromJson(Map<String, dynamic> json) => BookSite(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    url: json['url'] as String? ?? '',
  );

  String get host => Uri.tryParse(url)?.host.replaceAll('www.', '') ?? url;
}

/// 「寻书」页的站点导航：内置一批合法公版书站，用户可自行增删。
class BookSitesService extends ChangeNotifier {
  BookSitesService._();

  static final BookSitesService instance = BookSitesService._();

  static const List<BookSite> defaults = [
    BookSite(id: 'shuge', name: '书格', url: 'https://shuge.org'),
    BookSite(id: 'ncpssd', name: '国家哲学社会科学文献中心', url: 'https://www.ncpssd.org'),
    BookSite(id: 'gushiwen', name: '古诗文网', url: 'https://www.gushiwen.cn'),
    BookSite(id: 'ctext', name: '中国哲学书电子化计划', url: 'https://ctext.org'),
    BookSite(id: 'gutenberg', name: '古登堡计划', url: 'https://www.gutenberg.org'),
    BookSite(id: 'standardebooks', name: 'Standard Ebooks', url: 'https://standardebooks.org'),
    BookSite(id: 'wikisource', name: '维基文库', url: 'https://zh.wikisource.org'),
    BookSite(id: 'archive', name: '互联网档案馆', url: 'https://archive.org/details/books'),
    BookSite(id: 'manybooks', name: 'ManyBooks', url: 'https://manybooks.net'),
    BookSite(id: 'feedbooks', name: 'Feedbooks 公版', url: 'https://www.feedbooks.com/publicdomain'),
  ];

  List<BookSite> _sites = List.of(defaults);
  List<BookSite> get sites => UnmodifiableListView(_sites);

  BookSite? get first => _sites.isEmpty ? null : _sites.first;

  File get _file => File('${AppPaths.appData}${Platform.pathSeparator}book_sites.json');

  Future<void> load() async {
    try {
      if (!await _file.exists()) return;
      final json = jsonDecode(await _file.readAsString());
      if (json is! List) return;
      final list = <BookSite>[];
      for (final item in json) {
        if (item is Map) {
          final site = BookSite.fromJson(Map<String, dynamic>.from(item));
          if (site.url.trim().isNotEmpty) list.add(site);
        }
      }
      if (list.isNotEmpty) _sites = list;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> save() async {
    try {
      await _file.parent.create(recursive: true);
      await _file.writeAsString(
        jsonEncode(_sites.map((s) => s.toJson()).toList()),
        flush: true,
      );
    } catch (_) {}
  }

  /// 返回 null 表示添加成功，否则返回错误提示
  String? add(String name, String url) {
    var trimmed = url.trim();
    if (trimmed.isEmpty) return '请输入网址';
    if (!trimmed.startsWith(RegExp(r'^https?://'))) trimmed = 'https://$trimmed';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return '网址格式不正确';
    final label = name.trim().isEmpty ? uri.host.replaceAll('www.', '') : name.trim();
    if (_sites.any((s) => s.url == trimmed)) return '这个站点已经添加过了';
    _sites.add(
      BookSite(
        id: 'site-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}',
        name: label,
        url: trimmed,
      ),
    );
    notifyListeners();
    unawaited(save());
    return null;
  }

  void remove(String id) {
    _sites.removeWhere((s) => s.id == id);
    notifyListeners();
    unawaited(save());
  }

  /// 长按菜单：恢复内置站点
  Future<void> restoreDefaults() async {
    _sites = List.of(defaults);
    notifyListeners();
    await save();
  }
}
