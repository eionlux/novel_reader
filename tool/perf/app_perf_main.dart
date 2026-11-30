// 性能实验入口（不进入正式构建）：
//   flutter build windows --profile -t tool/perf/app_perf_main.dart
//
// 场景由环境变量控制，日志写到 PERF_LOG（JSONL，一行一帧或一个 marker）：
//   PERF_SCENARIO=idle|open|flip_slide|flip_paper|flip_blur|flip_curl|flip_none|chrome|nav|drawer
//   PERF_LOG=<绝对路径>
//
// 说明：
// - 通过独立的 APPDATA 运行（脚本里设置），不会改动用户真实书库索引与阅读进度。
// - 只打开真实存在的示例书；翻页/导航/抽屉都用合成指针事件驱动。
// - 记录 FrameTiming 的 build / raster / total / vsyncOverhead，配合 marker 做分段统计。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:novel_reader/main.dart' as app;
import 'package:novel_reader/models/book.dart';
import 'package:novel_reader/reader/paginator.dart';
import 'package:novel_reader/services/app_paths.dart';
import 'package:novel_reader/services/app_settings.dart';
import 'package:novel_reader/services/library_service.dart';
import 'package:novel_reader/services/reader_settings.dart';
import 'package:novel_reader/ui/app_theme.dart';
import 'package:novel_reader/ui/reader_page.dart';

final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
IOSink? _sink;
int _pointerId = 100;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final scenario = Platform.environment['PERF_SCENARIO'] ?? 'idle';
  final logPath = Platform.environment['PERF_LOG'] ?? 'perf_frames.jsonl';
  _sink = File(logPath).openWrite(mode: FileMode.write);

  WidgetsBinding.instance.addTimingsCallback(_onTimings);
  _marker('app_start');

  await AppSettings.instance.load();
  AppTheme.palette = switch (AppSettings.instance.palette) {
    'night' => AppPalette.night,
    'paper' => AppPalette.paper,
    _ => AppPalette.mono,
  };
  // 与真实用户一致：启动时就有阅读设置，字体预热才命中同一字体。
  await AppPaths.ensureDirs();
  await _writeSettings(null);

  runApp(_PerfApp());
  // 开屏动画 1.5s + 淡出 0.26s，主框架启动解析；留足 6s 稳定期。
  await Future<void>.delayed(const Duration(seconds: 6));
  _marker('scenario_$scenario');

  try {
    await _runScenario(scenario);
  } catch (error, stack) {
    _marker('scenario_error: $error');
    stderr.writeln('$error\n$stack');
  }

  _marker('scenario_end');
  await Future<void>.delayed(const Duration(seconds: 2, milliseconds: 500));
  await _sink?.flush();
  await _sink?.close();
  exit(0);
}

class _PerfApp extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: const app.SplashGate(),
    );
  }
}

void _onTimings(List<FrameTiming> timings) {
  final sink = _sink;
  if (sink == null) return;
  for (final t in timings) {
    sink.writeln(
      jsonEncode({
        'kind': 'frame',
        't': DateTime.now().microsecondsSinceEpoch,
        'build': t.buildDuration.inMicroseconds,
        'raster': t.rasterDuration.inMicroseconds,
        'total': t.totalSpan.inMicroseconds,
        'vsync': t.vsyncOverhead.inMicroseconds,
      }),
    );
  }
}

void _marker(String name) {
  _sink?.writeln(
    jsonEncode({
      'kind': 'marker',
      'name': name,
      't': DateTime.now().microsecondsSinceEpoch,
    }),
  );
}

Size get _viewSize {
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  return view.physicalSize / view.devicePixelRatio;
}

Future<void> _runScenario(String scenario) async {
  switch (scenario) {
    case 'idle':
      await Future<void>.delayed(const Duration(seconds: 3));
    case 'open':
      await _openReader(null);
    case 'chrome':
      await _openReader(null);
      for (var i = 0; i < 10; i++) {
        await _tap(_center);
        await Future<void>.delayed(const Duration(milliseconds: 650));
        await _tap(_center);
        await Future<void>.delayed(const Duration(milliseconds: 650));
      }
    case 'nav':
      for (var i = 0; i < 12; i++) {
        await _tap(_navItemCenter(i % 3));
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
    case 'refresh':
      // 只触发 LibraryService 的变更广播（不翻页），隔离保存链路的代价。
      await _openReader(null);
      for (var i = 0; i < 14; i++) {
        LibraryService.instance.refresh();
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    case 'open_twice':
      await _openReader(null);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      _navKey.currentState?.pop();
      await Future<void>.delayed(const Duration(seconds: 2));
      await _openReader(null);
    case 'paginate_probe':
      // 在真实 app 环境里量 paginate 本身，排除 frame 调度与测试引擎差异。
      await _paginateProbe();
    case 'font_drag':
      // 端到端：打开阅读页 → 展开菜单 → 打开快调面板 → 连续拖动字号滑杆。
      await _openReader('paper');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await _tap(_center);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final tune = _findWidgetRect(
        (w) => w is IconButton && w.icon is Icon &&
            (w.icon as Icon).icon == Icons.tune,
      );
      _marker('tune=$tune');
      if (tune == null) return;
      await _tap(tune.center);
      await Future<void>.delayed(const Duration(milliseconds: 650));
      final sliders = _findWidgetRects((w) => w is Slider);
      _marker('sliders=${sliders.map((r) => r.toString()).join(";")}');
      if (sliders.isEmpty) return;
      // 取最靠上的滑块（快调面板的字号滑杆在阅读页进度条上方）。
      final slider = sliders.reduce((a, b) => a.top < b.top ? a : b);
      for (var round = 0; round < 4; round++) {
        await _drag(
          Offset(slider.left + 10, slider.center.dy),
          Offset(slider.right - 10, slider.center.dy),
          durationMs: 700,
          steps: 35,
        );
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await _drag(
          Offset(slider.right - 10, slider.center.dy),
          Offset(slider.left + 10, slider.center.dy),
          durationMs: 700,
          steps: 35,
        );
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    case 'flip_twice':
      // 同一进程内两次「打开 → 翻 8 页」，验证冷启动/预热假设。
      for (var round = 0; round < 2; round++) {
        _marker('round_$round');
        await _openReader('paper');
        for (var i = 0; i < 8; i++) {
          await _tap(Offset(_viewSize.width * 0.85, _viewSize.height * 0.5));
          await Future<void>.delayed(const Duration(milliseconds: 380));
        }
        _navKey.currentState?.pop();
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    case 'flip_slow':
      await _openReader('paper');
      await Future<void>.delayed(const Duration(seconds: 3));
      for (var i = 0; i < 10; i++) {
        await _tap(Offset(_viewSize.width * 0.85, _viewSize.height * 0.5));
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    case 'drawer':
      for (var i = 0; i < 6; i++) {
        await _drag(
          Offset(_viewSize.width / 2, _viewSize.height * 0.85),
          Offset(_viewSize.width / 2, _viewSize.height * 0.42),
          durationMs: 420,
        );
        await Future<void>.delayed(const Duration(milliseconds: 600));
        await _drag(
          Offset(_viewSize.width / 2, _viewSize.height * 0.42),
          Offset(_viewSize.width / 2, _viewSize.height * 0.85),
          durationMs: 420,
        );
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    default:
      if (scenario.startsWith('flip_')) {
        final style = scenario.substring('flip_'.length);
        await _openReader(style);
        final flips = int.tryParse(Platform.environment['PERF_FLIPS'] ?? '') ?? 24;
        final interval =
            int.tryParse(Platform.environment['PERF_INTERVAL_MS'] ?? '') ?? 380;
        for (var i = 0; i < flips; i++) {
          _marker('flip_$i');
          await _tap(Offset(_viewSize.width * 0.85, _viewSize.height * 0.5));
          await Future<void>.delayed(Duration(milliseconds: interval));
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      } else {
        throw StateError('unknown scenario: $scenario');
      }
  }
}

Offset get _center => Offset(_viewSize.width / 2, _viewSize.height / 2);

Offset _navItemCenter(int index) {
  final size = _viewSize;
  final barWidth = (size.width - 36).clamp(0.0, 680.0);
  final left = (size.width - barWidth) / 2;
  final top = size.height - 82 + 8;
  return Offset(left + barWidth * (index + 0.5) / 3, top + 32);
}

Future<void> _paginateProbe() async {
  final settings = await ReaderSettings.load();
  final lib = LibraryService.instance;
  Book? book;
  for (final b in lib.books) {
    if (b.title.contains('青崖记')) {
      book = b;
      break;
    }
  }
  book ??= lib.books.isNotEmpty ? lib.books.first : null;
  if (book == null) {
    _marker('probe_no_book');
    return;
  }
  final chapters = await lib.chaptersFor(book);
  final text = chapters.first.text;
  final size = _viewSize;
  final width = size.width - settings.marginH * 2;
  final height =
      size.height - 24 - 24 - 20 - settings.marginV * 0.45;
  _marker(
    'probe chars=${text.length} w=${width.toStringAsFixed(1)} '
    'h=${height.toStringAsFixed(1)} family=${settings.fontFamily}',
  );

  void run(String label, String body, double fs) {
    final style = settings.copyWith(fontSize: fs).textStyle;
    for (var i = 0; i < 3; i++) {
      paginate(text: body, style: style, width: width, height: height);
    }
    final sw = Stopwatch()..start();
    final pages = paginate(text: body, style: style, width: width, height: height);
    final us = sw.elapsedMicroseconds;

    final layoutWatch = Stopwatch()..start();
    final painter = TextPainter(
      text: TextSpan(text: body, style: style),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.left,
    )..layout(maxWidth: width);
    final layoutUs = layoutWatch.elapsedMicroseconds;
    layoutWatch.reset();
    final metrics = painter.computeLineMetrics();
    final metricsUs = layoutWatch.elapsedMicroseconds;
    painter.dispose();
    _marker(
      'probe $label fs=$fs pages=${pages.length} total=$us '
      'layout=$layoutUs metrics=$metricsUs lines=${metrics.length}',
    );
  }

  for (final fs in [19.0, 22.0, 25.0]) {
    run('chapter', text, fs);
  }
  // 冷启动：每个字号第一次排版（模拟字号滑杆每一 tick 都换新字号）。
  for (var fs = 18.0; fs <= 26.0; fs += 0.5) {
    final style = settings.copyWith(fontSize: fs).textStyle;
    final sw = Stopwatch()..start();
    final pages =
        paginate(text: text, style: style, width: width, height: height);
    _marker(
      'probe cold fs=$fs us=${sw.elapsedMicroseconds} pages=${pages.length}',
    );
  }
  // 同一字号重复（缓存命中）作对照。
  final style19 = settings.copyWith(fontSize: 19.0).textStyle;
  final warm = <int>[];
  for (var i = 0; i < 5; i++) {
    final sw = Stopwatch()..start();
    paginate(text: text, style: style19, width: width, height: height);
    warm.add(sw.elapsedMicroseconds);
  }
  _marker('probe warm19 us=${warm.join(",")}');
  final synthetic =
      ('夜色像一层薄薄的墨，慢慢铺在青崖镇的屋脊上，远处传来更夫的梆子声。' * 200)
          .substring(0, text.length);
  for (final fs in [19.0, 22.0, 25.0]) {
    run('common', synthetic, fs);
  }
}

Future<void> _openReader(String? flipStyle) async {
  await _writeSettings(flipStyle);
  final lib = LibraryService.instance;
  Book? book;
  for (final b in lib.books) {
    if (b.title.contains('青崖记')) {
      book = b;
      break;
    }
  }
  book ??= lib.books.isNotEmpty ? lib.books.first : null;
  if (book == null) {
    _marker('reader_no_book');
    return;
  }
  _marker('reader_push');
  unawaited(
    _navKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => ReaderPage(book: book!)),
    ),
  );
  await Future<void>.delayed(const Duration(seconds: 2));
  _marker('reader_settled');
}

Future<void> _writeSettings(String? flipStyle) async {
  final defaults = ReaderSettings();
  final settings = defaults.copyWith(
    skinId: 'night',
    fontFamily: 'NotoSerifSC',
    fontSize: 19,
    lineHeight: 1.9,
    marginH: 28,
    marginV: 34,
    flipStyle: flipStyle ?? defaults.flipStyle,
  );
  await File(AppPaths.settingsFile).writeAsString(jsonEncode(settings.toJson()));
}

Future<void> _tap(Offset position) async {
  final id = _pointerId++;
  final binding = GestureBinding.instance;
  binding.handlePointerEvent(
    PointerDownEvent(
      pointer: id,
      position: position,
      kind: PointerDeviceKind.touch,
    ),
  );
  await Future<void>.delayed(const Duration(milliseconds: 60));
  binding.handlePointerEvent(
    PointerUpEvent(
      pointer: id,
      position: position,
      kind: PointerDeviceKind.touch,
    ),
  );
}

Future<void> _drag(
  Offset from,
  Offset to, {
  required int durationMs,
  int steps = 24,
}) async {
  final id = _pointerId++;
  final binding = GestureBinding.instance;
  binding.handlePointerEvent(
    PointerDownEvent(
      pointer: id,
      position: from,
      kind: PointerDeviceKind.touch,
    ),
  );
  for (var i = 1; i <= steps; i++) {
    final position = Offset.lerp(from, to, i / steps)!;
    binding.handlePointerEvent(
      PointerMoveEvent(
        pointer: id,
        position: position,
        delta: position - Offset.lerp(from, to, (i - 1) / steps)!,
        kind: PointerDeviceKind.touch,
      ),
    );
    await Future<void>.delayed(Duration(microseconds: durationMs * 1000 ~/ steps));
  }
  binding.handlePointerEvent(
    PointerUpEvent(pointer: id, position: to, kind: PointerDeviceKind.touch),
  );
}

/// 在真实运行的 element 树里定位某个 widget 的全局矩形（逻辑像素）。
Rect? _findWidgetRect(bool Function(Widget) test) {
  final rects = _findWidgetRects(test);
  return rects.isEmpty ? null : rects.first;
}

List<Rect> _findWidgetRects(bool Function(Widget) test) {
  final result = <Rect>[];
  void visit(Element element) {
    final widget = element.widget;
    if (test(widget)) {
      final render = element.renderObject;
      if (render is RenderBox && render.hasSize) {
        result.add(render.localToGlobal(Offset.zero) & render.size);
      }
    }
    element.visitChildren(visit);
  }

  final root = WidgetsBinding.instance.rootElement;
  if (root != null) visit(root);
  return result;
}
