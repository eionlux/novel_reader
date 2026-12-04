import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Some Android devices fall back to Impeller's GLES backend, whose image
/// samplers read textures with the origin in a different corner than Vulkan's.
/// The liquid glass shader draws the backdrop out of a captured atlas, so on
/// those devices every pane shows a mirrored copy of what is behind it — most
/// visibly the dock, where the icons come out upside down.
///
/// The engine does not expose which backend is live, so this probes it once:
/// render a four-quadrant swatch, push it through the very same
/// `setImageSampler` path, and read back the four quadrant centres to see where
/// each corner of the source actually landed.
///
/// The answer is cached in settings so later starts pay nothing, and can be
/// corrected by hand from Settings if a driver ever fools the probe.
class GlassProbe {
  const GlassProbe._();

  static const int _red = 0;
  static const int _green = 1;
  static const int _blue = 2;
  static const int _white = 3;

  static const List<(int, int, int)> _palette = [
    (0xE0, 0x00, 0x00), // top left
    (0x00, 0xC0, 0x00), // top right
    (0x00, 0x30, 0xE0), // bottom left
    (0xFF, 0xFF, 0xFF), // bottom right
  ];

  /// What each corner reads as, per hypothesis: as drawn, mirrored in x,
  /// mirrored in y, mirrored in both.
  static const List<List<int>> _expected = [
    [_red, _green, _blue, _white],
    [_green, _red, _white, _blue],
    [_blue, _white, _red, _green],
    [_white, _blue, _green, _red],
  ];

  static const double _size = 32;
  static const int _sizePx = 32;
  static const int _quad = 16;
  static const int _mid = 8;
  /// Summed channel distance beyond which a texel is none of the four colours.
  static const int _tolerance = 180;

  static bool _resolved = false;
  static bool _flipX = false;
  static bool _flipY = false;

  static bool get known => _resolved;
  static bool get flipX => _flipX;
  static bool get flipY => _flipY;

  /// Bit 0 = mirrored in x, bit 1 = mirrored in y. -1 means never probed.
  static int get bits => (_flipX ? 1 : 0) | (_flipY ? 2 : 0);

  /// Applies a stored or hand-picked answer without touching the GPU.
  static void apply(int? stored) {
    if (stored == null || stored < 0) return;
    _flipX = stored & 1 != 0;
    _flipY = stored & 2 != 0;
    _resolved = true;
  }

  /// Resolves the orientation, preferring [cached] so a normal start does no
  /// GPU work at all. Returns the flip bits, or null when this device gave no
  /// trustworthy answer; the caller should then keep whatever it had and may
  /// try again on the next start.
  static Future<int?> detect({int? cached}) async {
    if (cached != null && cached >= 0) {
      apply(cached);
      return bits;
    }
    if (_resolved) return bits;

    ui.Image? source;
    ui.Image? sampled;
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      void quad(double left, double top, Color color) {
        canvas.drawRect(
          Rect.fromLTWH(left, top, _quad.toDouble(), _quad.toDouble()),
          Paint()..color = color,
        );
      }

      quad(0, 0, const Color(0xFFE00000));
      quad(_quad.toDouble(), 0, const Color(0xFF00C000));
      quad(0, _quad.toDouble(), const Color(0xFF0030E0));
      quad(_quad.toDouble(), _quad.toDouble(), const Color(0xFFFFFFFF));
      source = recorder.endRecording().toImageSync(_sizePx, _sizePx);

      final program = await ui.FragmentProgram.fromAsset('shaders/probe.frag');
      final shader = program.fragmentShader()
        ..setImageSampler(0, source)
        ..setFloat(0, _size)
        ..setFloat(1, _size);

      final target = ui.PictureRecorder();
      Canvas(target).drawRect(
        const Rect.fromLTWH(0, 0, _size, _size),
        Paint()..shader = shader,
      );
      sampled = target.endRecording().toImageSync(_sizePx, _sizePx);

      final data = await sampled.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (data == null) return null;

      // Sample the middle of each quadrant, well away from the seams where
      // filtering blends two colours together.
      final got = [
        _nearest(data, _mid, _mid),
        _nearest(data, _quad + _mid, _mid),
        _nearest(data, _mid, _quad + _mid),
        _nearest(data, _quad + _mid, _quad + _mid),
      ];

      var best = -1;
      var bestScore = 0;
      for (var hypothesis = 0; hypothesis < _expected.length; hypothesis++) {
        var score = 0;
        for (var corner = 0; corner < 4; corner++) {
          if (got[corner] == _expected[hypothesis][corner]) score++;
        }
        if (score > bestScore) {
          bestScore = score;
          best = hypothesis;
        }
      }
      if (bestScore < 3) {
        debugPrint('glass probe inconclusive: $got');
        return null;
      }

      _flipX = best == 1 || best == 3;
      _flipY = best == 2 || best == 3;
      _resolved = true;
      debugPrint('glass probe: flipX=$_flipX flipY=$_flipY corner=$best ($got)');
      return bits;
    } catch (e, st) {
      debugPrint('glass probe failed: $e');
      debugPrint('$st');
      return null;
    } finally {
      source?.dispose();
      sampled?.dispose();
    }
  }

  static int _nearest(ByteData data, int x, int y) {
    final offset = (y * _sizePx + x) * 4;
    final r = data.getUint8(offset);
    final g = data.getUint8(offset + 1);
    final b = data.getUint8(offset + 2);
    var best = -1;
    var bestDistance = 0;
    for (var i = 0; i < _palette.length; i++) {
      final (pr, pg, pb) = _palette[i];
      final distance = (r - pr).abs() + (g - pg).abs() + (b - pb).abs();
      if (best < 0 || distance < bestDistance) {
        bestDistance = distance;
        best = i;
      }
    }
    return bestDistance > _tolerance ? -1 : best;
  }
}

/// The uniform pair the shader expects at the end of its list.
List<double> glassFlipUniforms() => [
  GlassProbe.flipX ? 1.0 : 0.0,
  GlassProbe.flipY ? 1.0 : 0.0,
];
