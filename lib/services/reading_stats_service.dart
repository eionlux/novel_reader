import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/book.dart';
import 'app_paths.dart';

/// 单本书的阅读统计。
class BookReadingStat {
  String bookId;
  String title;
  String author;
  int seconds;
  int sessions;
  DateTime firstReadAt;
  DateTime lastReadAt;

  BookReadingStat({
    required this.bookId,
    required this.title,
    this.author = '',
    this.seconds = 0,
    this.sessions = 0,
    DateTime? firstReadAt,
    DateTime? lastReadAt,
  }) : firstReadAt = firstReadAt ?? DateTime.now(),
       lastReadAt = lastReadAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'title': title,
    'author': author,
    'seconds': seconds,
    'sessions': sessions,
    'firstReadAt': firstReadAt.toIso8601String(),
    'lastReadAt': lastReadAt.toIso8601String(),
  };

  factory BookReadingStat.fromJson(Map<String, dynamic> json) {
    return BookReadingStat(
      bookId: json['bookId'] as String? ?? '',
      title: json['title'] as String? ?? '未命名',
      author: json['author'] as String? ?? '',
      seconds: (json['seconds'] as num?)?.toInt() ?? 0,
      sessions: (json['sessions'] as num?)?.toInt() ?? 0,
      firstReadAt:
          DateTime.tryParse(json['firstReadAt'] as String? ?? '') ??
          DateTime.now(),
      lastReadAt:
          DateTime.tryParse(json['lastReadAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}

/// 某一天的阅读时长。
class ReadingDay {
  final DateTime day;
  final int seconds;

  const ReadingDay(this.day, this.seconds);
}

/// 阅读历史统计：每本书累计时长/次数/最近阅读，按天累计用于
/// 「今日」「最近 7 天」「连续阅读天数」。
class ReadingStatsService extends ChangeNotifier {
  ReadingStatsService._();
  static final ReadingStatsService instance = ReadingStatsService._();

  final Map<String, BookReadingStat> _books = {};
  final Map<String, int> _daily = {};

  bool _loaded = false;
  bool _dirty = false;
  Timer? _ticker;
  DateTime? _sessionStart;
  String _activeBookId = '';

  /// 测试时可指向临时文件，正式运行始终用 [AppPaths.readingStatsFile]。
  @visibleForTesting
  static String? debugFilePath;

  String get _filePath => debugFilePath ?? AppPaths.readingStatsFile;

  bool get loaded => _loaded;
  String get activeBookId => _activeBookId;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = File(_filePath);
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map) {
          final books = raw['books'];
          if (books is Map) {
            books.forEach((key, value) {
              if (value is Map<String, dynamic>) {
                final stat = BookReadingStat.fromJson(value);
                if (stat.bookId.isEmpty) stat.bookId = '$key';
                _books[stat.bookId] = stat;
              }
            });
          }
          final daily = raw['daily'];
          if (daily is Map) {
            daily.forEach((key, value) {
              if (key is String && value is num) {
                _daily[key] = value.toInt();
              }
            });
          }
        }
      }
      _pruneDaily();
    } catch (_) {}
    notifyListeners();
  }

  void _pruneDaily() {
    final cutoff = DateTime.now().subtract(const Duration(days: 400));
    _daily.removeWhere((key, _) {
      final day = DateTime.tryParse(key);
      return day == null || day.isBefore(cutoff);
    });
  }

  int get totalSeconds =>
      _books.values.fold<int>(0, (sum, stat) => sum + stat.seconds);

  int get totalSessions =>
      _books.values.fold<int>(0, (sum, stat) => sum + stat.sessions);

  int get readBookCount =>
      _books.values.where((stat) => stat.seconds > 0).length;

  int get todaySeconds => _daily[_dayKey(DateTime.now())] ?? 0;

  /// 连续阅读天数：今天没读就从昨天开始算，避免早上把连击清零。
  int get streakDays {
    var day = DateTime.now();
    if ((_daily[_dayKey(day)] ?? 0) <= 0) {
      day = day.subtract(const Duration(days: 1));
    }
    var count = 0;
    while ((_daily[_dayKey(day)] ?? 0) > 0 && count < 4000) {
      count++;
      day = day.subtract(const Duration(days: 1));
    }
    return count;
  }

  /// 最近 [n] 天，从旧到新（最后一项是今天）。
  List<ReadingDay> lastDays(int n) {
    final today = DateTime.now();
    return [
      for (var i = n - 1; i >= 0; i--)
        ReadingDay(
          DateTime(today.year, today.month, today.day)
              .subtract(Duration(days: i)),
          _daily[_dayKey(today.subtract(Duration(days: i)))] ?? 0,
        ),
    ];
  }

  int secondsOn(DateTime day) => _daily[_dayKey(day)] ?? 0;

  List<BookReadingStat> get booksByTime {
    final list = _books.values.where((stat) => stat.seconds > 0).toList()
      ..sort((a, b) => b.seconds.compareTo(a.seconds));
    return list;
  }

  BookReadingStat? statFor(String bookId) => _books[bookId];

  @visibleForTesting
  void resetForTest() {
    _ticker?.cancel();
    _ticker = null;
    _sessionStart = null;
    _activeBookId = '';
    _books.clear();
    _daily.clear();
    _loaded = false;
    _dirty = false;
  }

  /// 打开一本书时调用；同一本书重复调用不会重开会话。
  void startSession(Book book) {
    final id = book.id.isNotEmpty ? book.id : book.filePath;
    if (_activeBookId == id) return;
    _endSession(save: false);

    final now = DateTime.now();
    final stat = _books.putIfAbsent(
      id,
      () => BookReadingStat(
        bookId: id,
        title: book.title,
        author: book.author,
        firstReadAt: now,
        lastReadAt: now,
      ),
    );
    stat
      ..title = book.title
      ..author = book.author
      ..sessions += 1
      ..lastReadAt = now;
    _activeBookId = id;
    _sessionStart = now;
    _dirty = true;
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) => _tick());
    _saveSoon();
    notifyListeners();
  }

  /// 离开阅读页/切后台时调用。
  void endSession() => _endSession(save: true);

  void _endSession({required bool save}) {
    final start = _sessionStart;
    final id = _activeBookId;
    _sessionStart = null;
    _activeBookId = '';
    _ticker?.cancel();
    _ticker = null;
    if (start == null || id.isEmpty) {
      if (save) _saveSoon();
      return;
    }
    final seconds = DateTime.now().difference(start).inSeconds;
    if (seconds <= 0) {
      if (save) _saveSoon();
      return;
    }
    _addSeconds(id, seconds);
    if (save) {
      _saveSoon();
      notifyListeners();
    }
  }

  /// 阅读中每 30 秒落一次账，应用被系统杀掉最多丢半分钟。
  void _tick() {
    final start = _sessionStart;
    final id = _activeBookId;
    if (start == null || id.isEmpty) return;
    final seconds = DateTime.now().difference(start).inSeconds;
    if (seconds <= 0) return;
    _addSeconds(id, seconds);
    _sessionStart = DateTime.now();
    _saveSoon();
  }

  void _addSeconds(String id, int seconds) {
    final stat = _books[id];
    if (stat == null) return;
    stat.seconds += seconds;
    stat.lastReadAt = DateTime.now();
    final key = _dayKey(DateTime.now());
    _daily[key] = (_daily[key] ?? 0) + seconds;
    _dirty = true;
  }

  /// 强制写入（例如切后台）。
  Future<void> flush() async {
    final start = _sessionStart;
    final id = _activeBookId;
    if (start != null && id.isNotEmpty) {
      final seconds = DateTime.now().difference(start).inSeconds;
      if (seconds > 0) {
        _addSeconds(id, seconds);
        _sessionStart = DateTime.now();
      }
    }
    await _save();
  }

  void _saveSoon() {
    if (!_dirty) return;
    unawaited(_save());
  }

  Future<void> _save() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      await AppPaths.ensureDirs();
      _pruneDaily();
      final payload = {
        'updatedAt': DateTime.now().toIso8601String(),
        'books': {for (final e in _books.entries) e.key: e.value.toJson()},
        'daily': _daily,
      };
      await File(
        _filePath,
      ).writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {
      _dirty = true;
    }
  }

  static String _dayKey(DateTime day) {
    final y = day.year.toString().padLeft(4, '0');
    final m = day.month.toString().padLeft(2, '0');
    final d = day.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}
