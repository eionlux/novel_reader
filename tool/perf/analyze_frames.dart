// 把 app_perf_main 产生的 JSONL 帧日志按 marker 分段统计。
//
//   dart run tool/perf/analyze_frames.dart build\perf_runs\flip_paper.jsonl
//
// 输出：每段帧数、时长、build/raster/total 的 p50/p95/max、
// 超过 16.7ms / 33.3ms 的帧数，以及最差的 8 帧原始数值。

import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/perf/analyze_frames.dart <file.jsonl>');
    exit(2);
  }
  for (final path in args) {
    final file = File(path);
    if (!file.existsSync()) {
      stderr.writeln('missing: $path');
      continue;
    }
    final rows = file
        .readAsLinesSync()
        .where((line) => line.trim().isNotEmpty)
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList();

    final frames = rows.where((r) => r['kind'] == 'frame').toList();
    final markers = rows.where((r) => r['kind'] == 'marker').toList();

    stdout.writeln('=== ${file.path} ===');
    stdout.writeln(
      'frames=${frames.length} markers=${markers.map((m) => "${m['name']}@${m['t']}").join(" | ")}',
    );

    // 通用分段：scenario_* / reader_settled 之后到 scenario_end 之间。
    final startMarkers = markers
        .where(
          (m) =>
              (m['name'] as String).startsWith('scenario_') &&
              (m['name'] as String) != 'scenario_end' &&
              (m['name'] as String) != 'scenario_error',
        )
        .toList();
    final end = markers.firstWhere(
      (m) => m['name'] == 'scenario_end',
      orElse: () => {'t': 1 << 62},
    );

    if (startMarkers.isNotEmpty) {
      _report(
        frames,
        'main',
        startMarkers.first['t'] as int,
        end['t'] as int,
      );
    }

    // 阅读页打开：reader_push → reader_settled。
    final push = markers.where((m) => m['name'] == 'reader_push').toList();
    final settled = markers.where((m) => m['name'] == 'reader_settled').toList();
    if (push.isNotEmpty && settled.isNotEmpty) {
      _report(
        frames,
        'reader_open',
        push.first['t'] as int,
        settled.first['t'] as int,
      );
      _report(
        frames,
        'reader_after',
        settled.first['t'] as int,
        end['t'] as int,
      );
    }
  }
}

void _report(
  List<Map<String, dynamic>> frames,
  String label,
  int startUs,
  int endUs,
) {
  final segment = frames
      .where((f) {
        final t = f['t'] as int;
        return t >= startUs && t <= endUs;
      })
      .toList();
  if (segment.isEmpty) {
    stdout.writeln('[$label] no frames');
    return;
  }
  final spanMs = (endUs - startUs) / 1000.0;
  final build = segment.map((f) => (f['build'] as int).toDouble()).toList();
  final raster = segment.map((f) => (f['raster'] as int).toDouble()).toList();
  final total = segment.map((f) => (f['total'] as int).toDouble()).toList();

  final overBuild = build.where((v) => v > 16700).length;
  final overRaster = raster.where((v) => v > 16700).length;
  final overTotal33 = total.where((v) => v > 33300).length;

  stdout.writeln(
    '[$label] frames=${segment.length} span=${spanMs.toStringAsFixed(0)}ms '
    'fps=${(segment.length * 1000 / spanMs).toStringAsFixed(1)} | '
    'build p50=${_p(build, 50)} p95=${_p(build, 95)} max=${_max(build)} | '
    'raster p50=${_p(raster, 50)} p95=${_p(raster, 95)} max=${_max(raster)} | '
    'total p95=${_p(total, 95)} max=${_max(total)} | '
    'frames>16.7ms build=$overBuild raster=$overRaster total>33ms=$overTotal33',
  );

  final sorted = [...segment]
    ..sort((a, b) => ((b['build'] as int) + (b['raster'] as int))
        .compareTo((a['build'] as int) + (a['raster'] as int)));
  final worst = sorted.take(8).map((f) {
    return 'b=${(f['build'] as int) ~/ 1000}ms r=${(f['raster'] as int) ~/ 1000}ms t=${(f['total'] as int) ~/ 1000}ms';
  }).join(' ; ');
  stdout.writeln('[$label] worst: $worst');
}

double _max(List<double> v) => v.reduce((a, b) => a > b ? a : b);

String _p(List<double> v, int pct) {
  if (v.isEmpty) return '-';
  final sorted = [...v]..sort();
  final index = ((sorted.length - 1) * pct / 100).round();
  return (sorted[index] / 1000).toStringAsFixed(1);
}
