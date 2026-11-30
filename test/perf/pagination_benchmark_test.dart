// 性能基线：按行分页（lib/reader/paginator.dart）的单次耗时。
//
// 这不是功能测试，而是可复跑的性能实验：
//   flutter test test/perf/pagination_benchmark_test.dart
//
// 输出每档 (章节字数, 字号) 的原始样本（微秒），并给出中位数与 p95。
// 判读方式见 test/perf/README.md。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:novel_reader/reader/paginator.dart';

const _fontFiles = {
  'NotoSansSC': 'assets/fonts/NotoSansSC-VF.ttf',
  'NotoSerifSC': 'assets/fonts/NotoSerifSC-VF.ttf',
};

Future<String> _loadText() async {
  final raw = await File('assets/sample/qingya.txt').readAsString();
  return raw.replaceAll('\r\n', '\n');
}

String _repeatTo(String unit, int length) {
  final buffer = StringBuffer();
  while (buffer.length < length) {
    buffer.write(unit);
  }
  return buffer.toString().substring(0, length);
}

double _median(List<double> values) {
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

double _p95(List<double> values) {
  final sorted = [...values]..sort();
  final index = ((sorted.length - 1) * 0.95).round();
  return sorted[index];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    for (final entry in _fontFiles.entries) {
      final loader = FontLoader(entry.key)
        ..addFont(
          File(entry.value)
              .readAsBytes()
              .then((bytes) => ByteData.view(bytes.buffer)),
        );
      await loader.load();
    }
  });

  test('paginate baseline: chapter length x font size', () async {
    final sample = await _loadText();
    const width = 900.0;
    const height = 700.0;
    const marginH = 28.0;
    const padTop = 15.3; // max(10, marginV * 0.45)
    const padBottom = 8.5; // max(6, marginV * 0.25)

    for (final chars in [1700, 4000, 10000, 30000]) {
      final text = _repeatTo(sample, chars);
      for (final fontSize in [19.0, 22.0, 25.0]) {
        final style = TextStyle(
          fontFamily: 'NotoSerifSC',
          fontFamilyFallback: const ['NotoSansSC'],
          fontSize: fontSize,
          height: 1.9,
          color: const Color(0xFF322C21),
          letterSpacing: 0.2,
        );

        List<TextPage> run() => paginate(
          text: text,
          style: style,
          width: width - marginH * 2,
          height: height - padTop - padBottom,
        );

        for (var i = 0; i < 3; i++) {
          run();
        }
        final samples = <double>[];
        var pages = 0;
        for (var i = 0; i < 15; i++) {
          final watch = Stopwatch()..start();
          pages = run().length;
          watch.stop();
          samples.add(watch.elapsedMicroseconds.toDouble());
        }

        // ignore: avoid_print
        print(
          'PAGINATE chars=$chars fontSize=$fontSize pages=$pages '
          'median_us=${_median(samples).toStringAsFixed(0)} '
          'p95_us=${_p95(samples).toStringAsFixed(0)} '
          'min_us=${samples.reduce((a, b) => a < b ? a : b).toStringAsFixed(0)} '
          'max_us=${samples.reduce((a, b) => a > b ? a : b).toStringAsFixed(0)} '
          'raw=${samples.map((e) => e.toStringAsFixed(0)).join(",")}',
        );
      }
    }

    // 字号滑杆从 17 拖到 25（0.5 步进）时的累计排版次数与总耗时。
    final dragText = _repeatTo(sample, 4000);
    final dragSamples = <double>[];
    for (var i = 0; i < 3; i++) {
      for (var size = 17.0; size <= 25.0; size += 0.5) {
        paginate(
          text: dragText,
          style: TextStyle(
            fontFamily: 'NotoSerifSC',
            fontSize: size,
            height: 1.9,
            letterSpacing: 0.2,
          ),
          width: width - marginH * 2,
          height: height - padTop - padBottom,
        );
      }
    }
    final watch = Stopwatch()..start();
    for (var size = 17.0; size <= 25.0; size += 0.5) {
      paginate(
        text: dragText,
        style: TextStyle(
          fontFamily: 'NotoSerifSC',
          fontSize: size,
          height: 1.9,
          letterSpacing: 0.2,
        ),
        width: width - marginH * 2,
        height: height - padTop - padBottom,
      );
    }
    watch.stop();
    dragSamples.add(watch.elapsedMicroseconds.toDouble());
    // ignore: avoid_print
    print(
      'PAGINATE fontSize_drag_17_to_25 chars=4000 steps=17 '
      'total_us=${dragSamples.first.toStringAsFixed(0)} '
      'avg_per_step_us=${(dragSamples.first / 17).toStringAsFixed(0)}',
    );
  });
}
