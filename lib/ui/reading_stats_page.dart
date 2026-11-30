import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/library_service.dart';
import '../services/reading_stats_service.dart';
import 'app_theme.dart';
import 'book_cover.dart';

/// 阅读历史统计：今日/累计/连续天数、最近 7 天柱状图、按书排行。
class ReadingStatsPage extends StatelessWidget {
  const ReadingStatsPage({super.key});

  @override
  Widget build(BuildContext context) {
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
        title: Text(
          '阅读统计',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: AppTheme.primaryText,
          ),
        ),
        iconTheme: IconThemeData(color: AppTheme.primaryText),
      ),
      body: Container(
        decoration: BoxDecoration(gradient: AppTheme.backgroundGradient),
        child: ListenableBuilder(
          listenable: ReadingStatsService.instance,
          builder: (context, _) {
            final stats = ReadingStatsService.instance;
            // body 内 MediaQuery 的顶部 padding 会被 Scaffold 剥掉，
            // 用 View 的真实状态栏高度，避免卡片顶到标题栏下面。
            final view = View.of(context);
            final statusBar = view.viewPadding.top / view.devicePixelRatio;
            return ListView(
              padding: EdgeInsets.fromLTRB(
                20,
                statusBar + kToolbarHeight + 16,
                20,
                MediaQuery.viewPaddingOf(context).bottom + 28,
              ),
              children: [
                _overviewCard(stats),
                const SizedBox(height: 14),
                _weekCard(stats),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Text(
                      '书籍排行',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.primaryText,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '共 ${stats.readBookCount} 本 · ${stats.totalSessions} 次',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppTheme.secondaryText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (stats.booksByTime.isEmpty)
                  _empty()
                else
                  _bookList(stats),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _overviewCard(ReadingStatsService stats) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 6),
      decoration: _cardDecoration(),
      child: Row(
        children: [
          _metric('今日', _metricData(stats.todaySeconds)),
          _metricDivider(),
          _metric('累计', _metricData(stats.totalSeconds)),
          _metricDivider(),
          _metric('连续', _MetricData('${stats.streakDays}', '天')),
        ],
      ),
    );
  }

  Widget _metric(String label, _MetricData data) {
    return Expanded(
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  data.value,
                  style: TextStyle(
                    fontSize: 22,
                    height: 1.1,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primaryText,
                    letterSpacing: 0.1,
                  ),
                ),
                const SizedBox(width: 3),
                Text(
                  data.unit,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.1,
                    color: AppTheme.secondaryText,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Text(
            label,
            style: TextStyle(fontSize: 10.5, color: AppTheme.secondaryText),
          ),
        ],
      ),
    );
  }

  Widget _metricDivider() {
    return Container(
      width: 0.8,
      height: 34,
      color: AppTheme.divider.withValues(alpha: 0.8),
    );
  }

  Widget _weekCard(ReadingStatsService stats) {
    final days = stats.lastDays(7);
    final maxSeconds = math.max(
      60,
      days.fold<int>(0, (m, d) => math.max(m, d.seconds)),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '最近 7 天',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primaryText,
                ),
              ),
              const Spacer(),
              Text(
                '共 ${_duration(days.fold<int>(0, (s, d) => s + d.seconds))}',
                style: TextStyle(
                  fontSize: 11,
                  color: AppTheme.secondaryText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 132,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < days.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(
                    child: _bar(
                      days[i],
                      maxSeconds,
                      isToday: i == days.length - 1,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bar(ReadingDay day, int maxSeconds, {bool isToday = false}) {
    final ratio = (day.seconds / maxSeconds).clamp(0.0, 1.0);
    final hasValue = day.seconds > 0;
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text(
          hasValue ? '${(day.seconds / 60).ceil()}′' : '',
          style: TextStyle(
            fontSize: 9.5,
            color: AppTheme.secondaryText.withValues(alpha: 0.75),
          ),
        ),
        const SizedBox(height: 4),
        Flexible(
          child: FractionallySizedBox(
            heightFactor: hasValue ? math.max(0.06, ratio) : 0.015,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                color: hasValue
                    ? AppTheme.accent.withValues(
                        alpha: isToday ? 0.95 : 0.55 + 0.3 * ratio,
                      )
                    : AppTheme.divider.withValues(alpha: 0.5),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          isToday ? '今天' : _weekday(day.day),
          style: TextStyle(
            fontSize: 10,
            color: isToday ? AppTheme.primaryText : AppTheme.secondaryText,
            fontWeight: isToday ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ],
    );
  }

  Widget _bookList(ReadingStatsService stats) {
    final books = {
      for (final book in LibraryService.instance.books) book.id: book,
    };
    final list = stats.booksByTime;
    return Container(
      decoration: _cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < list.length; i++) ...[
            if (i > 0)
              Divider(
                height: 0.8,
                thickness: 0.8,
                indent: 74,
                endIndent: 16,
                color: AppTheme.divider.withValues(alpha: 0.7),
              ),
            _bookRow(list[i], books[list[i].bookId]),
          ],
        ],
      ),
    );
  }

  Widget _bookRow(BookReadingStat stat, Book? book) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 16, 12),
      child: Row(
        children: [
          SizedBox(
            width: 46,
            height: 64,
            child: book != null
                ? BookCover(
                    book: book,
                    radius: 6,
                    titleSize: 8.5,
                    showProgress: false,
                  )
                : Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      color: AppTheme.subtleCanvas,
                    ),
                    child: Icon(
                      Icons.menu_book_outlined,
                      size: 20,
                      color: AppTheme.secondaryText,
                    ),
                  ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  stat.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: AppTheme.primaryText,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  '累计 ${_duration(stat.seconds)} · ${stat.sessions} 次',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppTheme.secondaryText,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '首次 ${_shortDate(stat.firstReadAt)} · 最近 ${_recentLabel(stat.lastReadAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: AppTheme.secondaryText.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 60),
      child: Column(
        children: [
          Icon(
            Icons.insights_outlined,
            size: 46,
            color: AppTheme.secondaryText.withValues(alpha: 0.55),
          ),
          const SizedBox(height: 14),
          Text(
            '还没有阅读记录',
            style: TextStyle(fontSize: 14, color: AppTheme.secondaryText),
          ),
          const SizedBox(height: 6),
          Text(
            '打开一本书，读上几分钟就会出现在这里',
            style: TextStyle(
              fontSize: 11.5,
              color: AppTheme.secondaryText.withValues(alpha: 0.75),
            ),
          ),
        ],
      ),
    );
  }

  BoxDecoration _cardDecoration() {
    return BoxDecoration(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: AppTheme.divider.withValues(alpha: 0.8)),
      boxShadow: [
        BoxShadow(
          color: AppTheme.shadow,
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ],
    );
  }

  static _MetricData _metricData(int seconds) {
    if (seconds <= 0) return const _MetricData('0', '分钟');
    if (seconds < 60) return const _MetricData('<1', '分钟');
    final minutes = seconds ~/ 60;
    if (minutes < 60) return _MetricData('$minutes', '分钟');
    final hours = seconds / 3600;
    final text = hours >= 10
        ? '${hours.round()}'
        : hours.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
    return _MetricData(text, '小时');
  }

  static String _duration(int seconds) {
    if (seconds <= 0) return '0 分钟';
    final minutes = seconds ~/ 60;
    if (minutes < 1) return '不到 1 分钟';
    if (minutes < 60) return '$minutes 分钟';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分';
  }

  static String _weekday(DateTime day) {
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    return '周${names[day.weekday - 1]}';
  }

  static String _shortDate(DateTime at) {
    final now = DateTime.now();
    if (at.year == now.year) return '${at.month}月${at.day}日';
    return '${at.year}年${at.month}月${at.day}日';
  }

  static String _recentLabel(DateTime at) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(at.year, at.month, at.day);
    final diff = today.difference(target).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '昨天';
    if (diff < 7) return '$diff 天前';
    return '${at.month}月${at.day}日';
  }
}

class _MetricData {
  final String value;
  final String unit;
  const _MetricData(this.value, this.unit);
}
