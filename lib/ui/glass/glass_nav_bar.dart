import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import 'liquid_glass.dart';

// iOS 27 tab bar metrics, as FlClash's prism_ui dock measures them.
const double _barHeight = 62;
const double _barPadding = 4;
const double _iconSize = 23;
const double _labelSize = 10.5;
const double _labelGap = 2;
const double _labelInset = 2;
const double _contentLift = 1;
const double _lensGrowth = 8;
const double _lensMagnify = 0.16;
const double _liftSnap = 0.975;
const double _liftRelease = 0.04;
const double _pressGrowth = 1 / 8;
const double _maxPressGrowth = 16;
const double _hoverSwell = 0.4;
const double _hoverAlpha = 0.06;
const double _jellySpeed = 3;
const double _jellyStretch = 0.2;
const double _jellyBrake = 25;
const double _jellySquash = 0.15;
const double _jellyAspect = 1.4;
const double _jellyRest = 3e-3;
const double _glowReach = 28;
const double _glowGrowth = 3;
const double _glowPeak = 0.06;
const double _glowWash = 0.7;
const double _overdrag = 0.35;
const double _pullLimit = 7 / 32;
const double _pullStretch = 0.5;
const _flingProjection = Duration(milliseconds: 100);

final _trackSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 120),
);
final _pressSpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 311,
  ratio: 0.593,
);
final _followSpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 1024,
  ratio: 0.9,
);
final _liftSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 250),
);
final _travelSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 400),
  bounce: 0.15,
);
final _jellySpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 100,
  ratio: 0.4,
);
final _settleSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 500),
  bounce: 0.32,
);
final _hoverSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 260),
  bounce: 0.18,
);
final _fadeSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 200),
);
final _glowInSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 100),
);
final _glowOutSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 500),
);

double _rubberBand(double overshoot, double limit) {
  final pull = 1 - 1 / (overshoot.abs() * 0.55 / limit + 1);
  return limit * pull * overshoot.sign;
}

double _saturate(double value) => 1 - 2 / (math.exp(2 * value) + 1);

/// The bar's height, for the room its pages should leave at their foot.
double glassNavBarHeight(BuildContext context) {
  final bottom = MediaQuery.viewPaddingOf(context).bottom;
  return _shadowRoom + _barHeight + math.max(12, bottom);
}

const double _shadowRoom = 8;

class GlassNavDestination {
  const GlassNavDestination({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
}

/// iOS 27's floating tab bar: a pill of frosted glass whose selection is a
/// lens that springs between destinations, lifts and magnifies under a press,
/// and slides across the bar with the finger.
class GlassNavBar extends StatefulWidget {
  const GlassNavBar({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
    this.glass = true,
  });

  final List<GlassNavDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool glass;

  @override
  State<GlassNavBar> createState() => _GlassNavBarState();
}

class _GlassNavBarState extends State<GlassNavBar>
    with TickerProviderStateMixin {
  late final _Spring _lens = _Spring(this, _selectedIndex.toDouble());
  late final _Spring _lift = _Spring(this, 0);
  late final _Spring _hover = _Spring(this, 0);
  late final _Spring _hoverShow = _Spring(this, 0);
  late final _Spring _swell = _Spring(this, 0);
  late final _Spring _stretch = _Spring(this, 0);
  late final _Spring _jelly = _Spring(this, 0, rest: _jellyRest);
  late final _Spring _glow = _Spring(this, 0);
  late final _Spring _glowSpread = _Spring(this, 0);
  final ValueNotifier<LiquidGlassGlow> _touchGlow = ValueNotifier(
    LiquidGlassGlow.none,
  );
  Offset _glowAt = Offset.zero;
  late final Listenable _barMotion = Listenable.merge([_swell, _stretch]);
  late final Listenable _motion = Listenable.merge([_lens, _lift, _jelly]);
  late final Listenable _hoverMotion = Listenable.merge([_hover, _hoverShow]);
  bool _lifted = false;
  int? _pointer;
  int? _pressedIndex;
  double _pressX = 0;
  bool _dragging = false;
  bool _dropping = false;
  VelocityTracker? _tracker;
  Offset? _cursor;

  int get _lastIndex => math.max(0, widget.destinations.length - 1);

  int get _selectedIndex => widget.selectedIndex.clamp(0, _lastIndex);

  _DockLayout _layout = _DockLayout.even(0, 0);

  @override
  void initState() {
    super.initState();
    _lens
      ..addListener(_wobble)
      ..addListener(_dropLift);
    _lift
      ..addListener(_dropLift)
      ..addListener(_noteLift);
    _glow.addListener(_shine);
    _glowSpread.addListener(_shine);
  }

  @override
  void didUpdateWidget(covariant GlassNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final rest = _selectedIndex.toDouble();
    if (_pressedIndex == null && _lens.target != rest) {
      _lens.springTo(rest, _travelSpring);
    }
  }

  @override
  void dispose() {
    _lens.dispose();
    _lift.dispose();
    _hover.dispose();
    _hoverShow.dispose();
    _swell.dispose();
    _stretch.dispose();
    _jelly.dispose();
    _glow.dispose();
    _glowSpread.dispose();
    _touchGlow.dispose();
    super.dispose();
  }

  void _wobble() {
    final velocity = _lens.velocity;
    final braking = math.max(0.0, -_lens.acceleration * velocity.sign);
    final target =
        _jellyStretch * _saturate(velocity.abs() / _jellySpeed) -
        _jellySquash * _saturate(braking / _jellyBrake);
    if (target != _jelly.target) {
      _jelly.springTo(target, _jellySpring);
    }
  }

  void _shine() {
    final glow = _glow.value;
    _touchGlow.value = LiquidGlassGlow(
      center: _glowAt,
      reach: _glowReach * (1 + _glowGrowth * _glowSpread.value),
      strength: _glowPeak * glow * glow,
      wash: _glowWash,
    );
  }

  void _noteLift() {
    final lifted = _lift.value > 0;
    if (lifted != _lifted) {
      setState(() => _lifted = lifted);
    }
  }

  // UIKit keeps the lens lifted until it has risen all the way and arrived.
  void _dropLift() {
    if (!_dropping || _pointer != null || _lift.value < _liftSnap) {
      return;
    }
    if ((_lens.target - _lens.value).abs() > _liftRelease) {
      return;
    }
    _dropping = false;
    _lift.springTo(0, _liftSpring);
  }

  double _positionAt(Offset localPosition) {
    final width = context.size!.width;
    final dx = Directionality.of(context) == TextDirection.ltr
        ? localPosition.dx
        : width - localPosition.dx;
    final position = _layout.positionOf(dx - _barPadding);
    if (position < 0) {
      return _rubberBand(position, _overdrag);
    }
    if (position > _lastIndex) {
      return _lastIndex + _rubberBand(position - _lastIndex, _overdrag);
    }
    return position;
  }

  int _indexAt(double position) =>
      _layout.indexAt(_layout.centerAt(position)).clamp(0, _lastIndex);

  void _showHover() {
    final cursor = _cursor;
    if (cursor == null || _pointer != null || widget.destinations.isEmpty) {
      return;
    }
    final position = _positionAt(cursor);
    final index = _indexAt(position);
    if (_hoverShow.target == 0 && _hoverShow.value == 0) {
      _hover.jumpTo(index.toDouble());
    } else {
      _hover.springTo(index.toDouble(), _hoverSpring);
    }
    _hoverShow.springTo(1, _fadeSpring);
  }

  void _settleSwell(SpringDescription spring) {
    final target = _cursor == null ? 0.0 : _hoverSwell;
    if (_pointer == null && _swell.target != target) {
      _swell.springTo(target, spring);
    }
  }

  void _handleHover(PointerHoverEvent event) {
    // The engine synthesizes a hover before a touch lands.
    if (event.kind == PointerDeviceKind.touch) {
      return;
    }
    _cursor = event.localPosition;
    _showHover();
    _settleSwell(_settleSpring);
  }

  void _handleExit(PointerExitEvent event) {
    _cursor = null;
    _hoverShow.springTo(0, _fadeSpring);
    _settleSwell(_settleSpring);
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_pointer != null || event.buttons & kPrimaryButton == 0) {
      return;
    }
    _pointer = event.pointer;
    _tracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.localPosition);
    _hoverShow.springTo(0, _fadeSpring);
    _swell.springTo(1, _pressSpring);
    _glowAt = event.localPosition;
    _glowSpread.jumpTo(0);
    _glow.springTo(1, _glowInSpring);
    _press(event.localPosition);
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer == _pointer) {
      _tracker?.addPosition(event.timeStamp, event.localPosition);
      _glowAt = event.localPosition;
      _shine();
      _slide(event.localPosition);
    }
  }

  void _handlePointerEnd(PointerEvent event) {
    if (event.pointer != _pointer) {
      return;
    }
    _pointer = null;
    final tracker = _tracker;
    _tracker = null;
    if (event is PointerUpEvent && tracker != null) {
      _fling(tracker.getVelocity().pixelsPerSecond.dx);
    }
    _release(commit: event is PointerUpEvent);
    _glow.springTo(0, _glowOutSpring);
    _glowSpread.springTo(1, _glowOutSpring);
    _stretch.springTo(0, _pressSpring);
    if (event.kind != PointerDeviceKind.touch) {
      _cursor = event.localPosition;
      _showHover();
    }
    _settleSwell(_pressSpring);
  }

  void _press(Offset localPosition) {
    if (widget.destinations.isEmpty) {
      return;
    }
    final index = _indexAt(_positionAt(localPosition));
    _pressedIndex = index;
    _pressX = localPosition.dx;
    _dragging = false;
    _dropping = false;
    _lift.springTo(1, _liftSpring);
    _lens.springTo(index.toDouble(), _travelSpring);
  }

  void _slide(Offset localPosition) {
    if (_pressedIndex == null) {
      return;
    }
    if (!_dragging) {
      if ((localPosition.dx - _pressX).abs() < kTouchSlop) {
        return;
      }
      _dragging = true;
    }
    final size = context.size!;
    final overshoot =
        localPosition.dx - localPosition.dx.clamp(0.0, size.width);
    _stretch.springTo(
      _rubberBand(overshoot, size.shortestSide * _pullLimit),
      _trackSpring,
    );
    final position = _positionAt(localPosition);
    _lens.springTo(position, _followSpring);
    final index = _indexAt(position);
    if (index != _pressedIndex) {
      HapticFeedback.selectionClick();
      _pressedIndex = index;
    }
  }

  /// Carries a drag let go mid-flick on to the next destination, at most one
  /// past the one under the finger.
  void _fling(double velocityX) {
    final pressed = _pressedIndex;
    if (!_dragging || pressed == null) {
      return;
    }
    final extent = _layout.pitchAt(_lens.target);
    final direction = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    final lead =
        velocityX /
        extent *
        direction *
        _flingProjection.inMicroseconds /
        Duration.microsecondsPerSecond;
    final index = (_lens.target + lead)
        .round()
        .clamp(pressed - 1, pressed + 1)
        .clamp(0, _lastIndex);
    if (index != pressed) {
      HapticFeedback.selectionClick();
      _pressedIndex = index;
    }
  }

  void _release({required bool commit}) {
    final index = _pressedIndex;
    if (index == null) {
      return;
    }
    _pressedIndex = null;
    _dragging = false;
    _dropping = true;
    _lens.springTo((commit ? index : _selectedIndex).toDouble(), _travelSpring);
    _dropLift();
    if (commit && index != widget.selectedIndex) {
      widget.onSelected(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final labelStyle = TextStyle(
      fontSize: _labelSize,
      height: 1.15,
      fontWeight: FontWeight.w500,
      color: colorScheme.onSurfaceVariant,
      letterSpacing: 0.2,
    );
    final bar = _DockSurface(
      glass: widget.glass,
      style: _barStyle(colorScheme),
      glow: _touchGlow,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _handlePointerDown,
        onPointerMove: _handlePointerMove,
        onPointerUp: _handlePointerEnd,
        onPointerCancel: _handlePointerEnd,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onHover: _handleHover,
          onExit: _handleExit,
          child: Padding(
            padding: const EdgeInsets.all(_barPadding),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final layout = _layout = _DockLayout.even(
                  constraints.maxWidth,
                  widget.destinations.length,
                );
                Rect lensRect() => layout.lensRect(
                  position: _lens.value,
                  stretch: _jelly.value,
                  height: constraints.maxHeight,
                  lift: _lift.value,
                );
                Widget items(_LensPart part) => Padding(
                  padding: EdgeInsets.symmetric(horizontal: layout.inset),
                  child: Row(
                    children: [
                      for (final (index, destination)
                          in widget.destinations.indexed)
                        SizedBox(
                          width: layout.cells[index],
                          child: _FloatingBarItem(
                            destination: destination,
                            selected: index == _selectedIndex,
                            index: index,
                            part: part,
                            lens: _lens,
                            slots: layout,
                            jelly: _jelly,
                            lift: _lift,
                            labelStyle: labelStyle,
                            onActivate: () => widget.onSelected(index),
                          ),
                        ),
                    ],
                  ),
                );
                final lensed =
                    widget.glass && _lifted && widget.destinations.isNotEmpty;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (widget.destinations.isNotEmpty)
                      AnimatedBuilder(
                        animation: _motion,
                        builder: (_, _) => _Lens(
                          rect: lensRect(),
                          lift: _lift.value,
                          glass: widget.glass,
                        ),
                      ),
                    if (widget.destinations.isNotEmpty)
                      AnimatedBuilder(
                        animation: _hoverMotion,
                        builder: (_, _) => _HoverHighlight(
                          start:
                              layout.centerAt(_hover.value) -
                              layout.lensAt(_hover.value) / 2,
                          width: layout.lensAt(_hover.value),
                          opacity: _hoverShow.value,
                        ),
                      ),
                    items(lensed ? _LensPart.outside : _LensPart.both),
                    if (lensed)
                      AnimatedBuilder(
                        animation: _motion,
                        builder: (_, child) =>
                            _LensContent(rect: lensRect(), child: child!),
                        child: items(_LensPart.inside),
                      ),
                    // 玻璃滑块画在最上层：把它下方的菜单图标/文字也当作背景捕获，
                    // 滑过哪个菜单，哪个菜单的图标和字就跟着玻璃一起折射弯曲。
                    if (widget.glass && widget.destinations.isNotEmpty)
                      AnimatedBuilder(
                        animation: _motion,
                        builder: (_, _) =>
                            _GlassLens(rect: lensRect(), lift: _lift.value),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    return AnimatedBuilder(
      animation: _barMotion,
      builder: (_, child) => _PressTransform(
        lift: _swell.value,
        pull: Offset(_stretch.value, 0),
        child: child,
      ),
      child: bar,
    );
  }
}

/// What the dock's parts stand on: a floating surface, or glass.
class _DockSurface extends StatelessWidget {
  const _DockSurface({
    required this.glass,
    required this.style,
    required this.glow,
    required this.child,
  });

  final bool glass;
  final LiquidGlassStyle style;
  final ValueListenable<LiquidGlassGlow> glow;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (glass) {
      return ValueListenableBuilder(
        valueListenable: glow,
        builder: (_, glow, child) => LiquidGlass(
          style: style,
          glow: glow,
          shadows: dockShadows(Theme.of(context).colorScheme),
          // Children stay inside the pill: a lifted lens is taller than the
          // bar and would otherwise show bare backdrop past its edge.
          child: ClipRRect(
            borderRadius: BorderRadius.circular(_barHeight / 2),
            child: child,
          ),
        ),
        child: child,
      );
    }
    final isNight = AppTheme.isNight;
    final radius = BorderRadius.circular(_barHeight / 2);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedRectangleBorder(borderRadius: radius),
        shadows: dockShadows(Theme.of(context).colorScheme),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: _frost,
          child: CustomPaint(
            painter: _FrostPane(night: isNight, radius: _barHeight / 2),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// A frosted pane's finish: a light tint over the blurred backdrop, a sheen
/// down from the top edge, a shade up from the bottom, and a lit rim. The
/// refraction of the shader path is not reproducible on Skia, but the pane
/// still has to read as glass rather than as a solid plate.
class _FrostPane extends CustomPainter {
  const _FrostPane({required this.night, required this.radius});

  final bool night;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final pane = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    if (night) {
      canvas.drawRRect(
        pane,
        Paint()..color = Colors.black.withValues(alpha: 0.26),
      );
      canvas.drawRRect(
        pane,
        Paint()..color = Colors.white.withValues(alpha: 0.055),
      );
    } else {
      canvas.drawRRect(
        pane,
        Paint()..color = Colors.white.withValues(alpha: 0.26),
      );
    }
    final sheen = Paint()
      ..shader =
          ui.Gradient.linear(Offset.zero, Offset(0, size.height * 0.62), [
            Colors.white.withValues(alpha: night ? 0.10 : 0.30),
            Colors.white.withValues(alpha: 0),
          ]);
    canvas.drawRRect(pane, sheen);
    final shade = Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, size.height),
        Offset(0, size.height * 0.55),
        [
          Colors.black.withValues(alpha: night ? 0.22 : 0.055),
          Colors.black.withValues(alpha: 0),
        ],
      );
    canvas.drawRRect(pane, shade);
    final rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = ui.Gradient.linear(
        Offset(size.width * 0.2, 0),
        Offset(size.width * 0.35, size.height),
        [
          Colors.white.withValues(alpha: night ? 0.34 : 0.92),
          Colors.white.withValues(alpha: night ? 0.10 : 0.34),
        ],
      );
    canvas.drawRRect(pane.deflate(0.5), rim);
  }

  @override
  bool shouldRepaint(covariant _FrostPane old) =>
      old.night != night || old.radius != radius;
}

/// Blur plus a little saturation, the way frosted glass keeps colours alive.
final ui.ImageFilter _frost = ui.ImageFilter.compose(
  outer: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
  inner: ui.ColorFilter.matrix(_saturation(1.5)),
);

List<double> _saturation(double s) => [
  0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s, 0, 0, //
  0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s, 0, 0, //
  0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s, 0, 0, //
  0, 0, 0, 1, 0,
];

/// A soft, wide drop in the manner of iOS rather than a Material elevation.
List<BoxShadow> dockShadows(ColorScheme colorScheme) {
  final strength = colorScheme.brightness == Brightness.dark ? 2.2 : 1.0;
  return [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.09 * strength),
      blurRadius: 28,
      offset: const Offset(0, 10),
    ),
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.03 * strength),
      blurRadius: 3,
      offset: const Offset(0, 1),
    ),
  ];
}

LiquidGlassStyle _barStyle(ColorScheme colorScheme) {
  final night = colorScheme.brightness == Brightness.dark;
  if (night) {
    return LiquidGlassStyle(
      tint: Color.alphaBlend(
        Colors.white.withValues(alpha: 0.19),
        colorScheme.surface,
      ).withValues(alpha: 0.56),
      contrast: -0.4,
      blur: 0,
      haze: 0.72,
      hazeBlur: 15.6,
      saturation: 1.925,
      rim: 0.42,
    );
  }
  return LiquidGlassStyle(
    tint: Color.alphaBlend(
      Colors.white.withValues(alpha: 0.9),
      AppTheme.surface,
    ).withValues(alpha: 0.62),
    contrast: 0.4,
    blur: 0,
    haze: 0.72,
    hazeBlur: 15.6,
    saturation: 2.1,
    hairline: 0.35,
  );
}

/// Where the destinations rest along the bar: each takes a cell, the cells
/// tiling the bar between [inset]s, and its lens rests centered on its cell.
@immutable
class _DockLayout {
  _DockLayout({required this.inset, required this.cells, required this.lenses})
    : centers = _centersOf(inset, cells);

  factory _DockLayout.even(double span, int count) {
    if (count <= 0 || span <= 0) {
      return _DockLayout(inset: 0, cells: const [], lenses: const []);
    }
    if (count == 1) {
      return _DockLayout(
        inset: _barPadding,
        cells: [math.max(span - _barPadding * 2, 0)],
        lenses: [span],
      );
    }
    final lens = (span + _barPadding * 2 * (count - 1)) / count;
    final overlap = (lens * count - span) / (count - 1);
    return _DockLayout(
      inset: overlap / 2,
      cells: List.filled(count, math.max(lens - overlap, 0)),
      lenses: List.filled(count, lens),
    );
  }

  final double inset;
  final List<double> cells;
  final List<double> lenses;
  final List<double> centers;

  static List<double> _centersOf(double inset, List<double> cells) {
    final centers = <double>[];
    var start = inset;
    for (final cell in cells) {
      centers.add(start + cell / 2);
      start += cell;
    }
    return centers;
  }

  int get _last => cells.length - 1;

  double cellStart(int index) => centers[index] - cells[index] / 2;

  double pitchAt(double position) {
    if (_last < 1) {
      return cells.isEmpty ? 1 : cells.first;
    }
    final index = position.floor().clamp(0, _last - 1);
    return centers[index + 1] - centers[index];
  }

  double centerAt(double position) {
    if (cells.isEmpty) {
      return 0;
    }
    if (_last < 1) {
      return centers.first + position * pitchAt(0);
    }
    final index = position.floor().clamp(0, _last - 1);
    return centers[index] + (position - index) * pitchAt(position);
  }

  double lensAt(double position) {
    if (cells.isEmpty) {
      return 0;
    }
    final clamped = position.clamp(0.0, _last.toDouble());
    final index = clamped.floor();
    if (index >= _last) {
      return lenses[_last];
    }
    return ui.lerpDouble(lenses[index], lenses[index + 1], clamped - index)!;
  }

  /// The destination whose cell holds [dx], or the nearer end's past either.
  int indexAt(double dx) {
    var end = inset;
    for (var index = 0; index < _last; index++) {
      end += cells[index];
      if (dx < end) {
        return index;
      }
    }
    return math.max(_last, 0);
  }

  /// Where [dx] lies, in destinations: whole at their centers and in
  /// proportion between them.
  double positionOf(double dx) {
    if (cells.isEmpty) {
      return 0;
    }
    var index = 0;
    while (index < _last - 1 && dx > centers[index + 1]) {
      index++;
    }
    return index + (dx - centers[index]) / pitchAt(index.toDouble());
  }

  /// The lens's box when at [position], from the bar's inner start edge.
  Rect lensRect({
    required double position,
    required double stretch,
    required double height,
    required double lift,
  }) {
    final growth = _lensGrowth * 2 * lift;
    final width = (lensAt(position) + growth) * (1 + stretch);
    final lensHeight = (height + growth) * (1 - stretch * _jellyAspect);
    return Rect.fromLTWH(
      centerAt(position) - width / 2,
      (height - lensHeight) / 2,
      width,
      lensHeight,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _DockLayout &&
      other.inset == inset &&
      listEquals(other.cells, cells) &&
      listEquals(other.lenses, lenses);

  @override
  int get hashCode =>
      Object.hash(inset, Object.hashAll(cells), Object.hashAll(lenses));
}

/// A value that springs toward a target the finger may move every frame.
class _Spring extends ChangeNotifier implements ValueListenable<double> {
  _Spring(TickerProvider vsync, this._value, {this.rest = 1e-3}) {
    _ticker = vsync.createTicker(_tick);
  }

  final double rest;

  late final Ticker _ticker;
  double _value;
  double _target = 0;
  SpringSimulation? _simulation;
  SpringDescription? _spring;
  double _now = 0;
  double _start = 0;

  @override
  double get value => _value;

  double get target => _simulation == null ? _value : _target;

  double get velocity => _simulation?.dx(_now - _start) ?? 0;

  double get acceleration {
    final spring = _spring;
    if (_simulation == null || spring == null) {
      return 0;
    }
    return (spring.stiffness * (_target - _value) - spring.damping * velocity) /
        spring.mass;
  }

  void springTo(double target, SpringDescription spring) {
    _simulation = SpringSimulation(
      spring,
      _value,
      target,
      velocity,
      tolerance: Tolerance(
        distance: rest,
        velocity: rest * math.sqrt(spring.stiffness / spring.mass),
      ),
    );
    _spring = spring;
    _target = target;
    if (_ticker.isActive) {
      _start = _now;
      return;
    }
    _now = _start = 0;
    _ticker.start();
  }

  void jumpTo(double value) {
    _simulation = null;
    _ticker.stop();
    _value = value;
    notifyListeners();
  }

  void _tick(Duration elapsed) {
    _now = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final simulation = _simulation!;
    final time = _now - _start;
    if (simulation.isDone(time)) {
      _value = _target;
      _simulation = null;
      _ticker.stop();
    } else {
      _value = simulation.x(time);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

class _HoverHighlight extends StatelessWidget {
  const _HoverHighlight({
    required this.start,
    required this.width,
    required this.opacity,
  });

  final double start;
  final double width;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final alpha = _hoverAlpha * opacity.clamp(0.0, 1.0);
    if (alpha == 0) {
      return const SizedBox.shrink();
    }
    return Positioned(
      left: start,
      top: 0,
      bottom: 0,
      width: width,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: Theme.of(
            context,
          ).colorScheme.onSurface.withValues(alpha: alpha),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_barHeight / 2),
          ),
        ),
      ),
    );
  }
}

class _Lens extends StatelessWidget {
  const _Lens({required this.rect, required this.lift, required this.glass});

  final Rect rect;
  final double lift;
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final lifted = lift.clamp(0.0, 1.0);
    final platter = Colors.white.withValues(
      alpha: (AppTheme.isNight ? 0.10 : 0.18) * (1 - lifted),
    );
    final radius = BorderRadius.circular(rect.height / 2);
    if (!glass) {
      final isNight = AppTheme.isNight;
      return Positioned(
        left: rect.left,
        top: rect.top,
        width: rect.width,
        height: rect.height,
        child: ClipRRect(
          borderRadius: radius,
          child: CustomPaint(
            foregroundPainter: _LensPane(
              night: isNight,
              radius: rect.height / 2,
              lift: lifted,
            ),
            child: ColoredBox(color: platter),
          ),
        ),
      );
    }
    return Positioned(
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: platter,
          shape: RoundedRectangleBorder(borderRadius: radius),
        ),
      ),
    );
  }
}

/// Paints the lens's own glass over the wash: a lit rim, a clear dome, and a
/// shade at the foot, so the lens separates from the bar it rides in.
class _LensPane extends CustomPainter {
  const _LensPane({
    required this.night,
    required this.radius,
    required this.lift,
  });

  final bool night;
  final double radius;
  final double lift;

  @override
  void paint(Canvas canvas, Size size) {
    final pane = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final dome = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width * 0.35, size.height),
        [
          Colors.white.withValues(alpha: night ? 0.16 : 0.46),
          Colors.white.withValues(alpha: night ? 0.05 : 0.18),
        ],
      );
    canvas.drawRRect(pane, dome);
    final shade = Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, size.height),
        Offset(0, size.height * 0.62),
        [
          Colors.black.withValues(alpha: night ? 0.28 : 0.06),
          Colors.black.withValues(alpha: 0),
        ],
      );
    canvas.drawRRect(pane, shade);
    final rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..shader = ui.Gradient.linear(
        Offset(size.width * 0.2, 0),
        Offset(size.width * 0.4, size.height),
        [
          Colors.white.withValues(alpha: night ? 0.40 : 1.0),
          Colors.white.withValues(alpha: night ? 0.12 : 0.42),
        ],
      );
    canvas.drawRRect(pane.deflate(0.6), rim);
  }

  @override
  bool shouldRepaint(covariant _LensPane old) =>
      old.night != night || old.radius != radius || old.lift != lift;
}

/// The lens a selection rests in on glass: clear at rest, clearer and taller
/// as it lifts.
class _GlassLens extends StatelessWidget {
  const _GlassLens({required this.rect, required this.lift});

  final Rect rect;
  final double lift;

  @override
  Widget build(BuildContext context) {
    if (rect.isEmpty) {
      return const SizedBox.shrink();
    }
    final colorScheme = Theme.of(context).colorScheme;
    final strength = 0.55 + 0.45 * lift.clamp(0.0, 1.0);
    return Positioned(
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      child: IgnorePointer(
        child: LiquidGlass(
          style: LiquidGlassStyle.lens(colorScheme).scale(strength),
          shadows: _lensShadows(colorScheme, strength),
        ),
      ),
    );
  }
}

List<BoxShadow> _lensShadows(ColorScheme colorScheme, double lift) {
  final strength = colorScheme.brightness == Brightness.dark ? 2.2 : 1.0;
  return [
    BoxShadow(
      color: Colors.black.withValues(
        alpha: 0.045 * strength * lift.clamp(0.0, 1.0),
      ),
      blurRadius: 4,
      offset: const Offset(0, 8),
    ),
  ];
}

/// What a lifted lens on glass shows of the destinations under it, cut to the
/// lens's own shape.
class _LensContent extends StatelessWidget {
  const _LensContent({required this.rect, required this.child});

  final Rect rect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: ClipPath(
            clipper: _LensClip(rect, Directionality.of(context)),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _LensClip extends CustomClipper<Path> {
  const _LensClip(this.rect, this.textDirection);

  final Rect rect;
  final TextDirection textDirection;

  @override
  Path getClip(Size size) {
    final rect = textDirection == TextDirection.ltr
        ? this.rect
        : Rect.fromLTRB(
            size.width - this.rect.right,
            this.rect.top,
            size.width - this.rect.left,
            this.rect.bottom,
          );
    return Path()..addRSuperellipse(
      BorderRadius.circular(rect.height / 2).toRSuperellipse(rect),
    );
  }

  @override
  bool shouldReclip(_LensClip oldClipper) =>
      rect != oldClipper.rect || textDirection != oldClipper.textDirection;
}

enum _LensPart { both, outside, inside }

class _FloatingBarItem extends StatelessWidget {
  const _FloatingBarItem({
    required this.destination,
    required this.selected,
    required this.index,
    required this.part,
    required this.lens,
    required this.slots,
    required this.jelly,
    required this.lift,
    required this.labelStyle,
    required this.onActivate,
  });

  final GlassNavDestination destination;
  final bool selected;
  final int index;

  /// Only [_LensPart.inside] is drawn bare: it stands over the lens, while
  /// the destination it copies takes the presses and the focus.
  final _LensPart part;
  final _Spring lens;
  final _DockLayout slots;
  final ValueListenable<double> jelly;
  final ValueListenable<double> lift;
  final TextStyle labelStyle;
  final VoidCallback onActivate;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final color = selected ? colorScheme.primary : colorScheme.onSurfaceVariant;
    final inner = Padding(
      padding: const EdgeInsets.fromLTRB(
        _labelInset,
        0,
        _labelInset,
        _contentLift,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            selected ? destination.activeIcon : destination.icon,
            size: _iconSize,
            color: color,
          ),
          const SizedBox(height: _labelGap),
          Text(
            destination.label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: labelStyle.copyWith(
              color: color,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
    // With no lens involved a destination is just itself: clipping it to a
    // lens that is not drawn would only cut a hole in it, one per cell.
    final content = part == _LensPart.both
        ? inner
        : _LensTint(
            part: part,
            lens: lens,
            slots: slots,
            jelly: jelly,
            lift: lift,
            index: index,
            color: colorScheme.primary,
            textDirection: Directionality.of(context),
            child: inner,
          );
    if (part == _LensPart.inside) {
      return content;
    }
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: destination.label,
      excludeSemantics: true,
      onTap: onActivate,
      child: content,
    );
  }
}

/// Paints what lies under the lens in [color], magnified as the lens lifts,
/// and the rest as it is, cut to the lens's own shape.
class _LensTint extends SingleChildRenderObjectWidget {
  const _LensTint({
    required this.part,
    required this.lens,
    required this.slots,
    required this.jelly,
    required this.lift,
    required this.index,
    required this.color,
    required this.textDirection,
    super.child,
  });

  final _LensPart part;
  final _Spring lens;
  final _DockLayout slots;
  final ValueListenable<double> jelly;
  final ValueListenable<double> lift;
  final int index;
  final Color color;
  final TextDirection textDirection;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderLensTint(
      part: part,
      lens: lens,
      slots: slots,
      jelly: jelly,
      lift: lift,
      index: index,
      color: color,
      textDirection: textDirection,
    );
  }

  @override
  void updateRenderObject(BuildContext context, _RenderLensTint renderObject) {
    renderObject
      ..part = part
      ..lens = lens
      ..slots = slots
      ..jelly = jelly
      ..lift = lift
      ..index = index
      ..color = color
      ..textDirection = textDirection;
  }
}

class _RenderLensTint extends RenderProxyBox {
  _RenderLensTint({
    required _LensPart part,
    required _Spring lens,
    required _DockLayout slots,
    required ValueListenable<double> jelly,
    required ValueListenable<double> lift,
    required int index,
    required Color color,
    required TextDirection textDirection,
  }) : _part = part,
       _lens = lens,
       _slots = slots,
       _jelly = jelly,
       _lift = lift,
       _index = index,
       _color = color,
       _textDirection = textDirection;

  final _outside = LayerHandle<ClipPathLayer>();
  final _inside = LayerHandle<ClipPathLayer>();
  final _tint = LayerHandle<ColorFilterLayer>();
  final _outsideMotion = LayerHandle<TransformLayer>();
  final _insideMotion = LayerHandle<TransformLayer>();

  _LensPart _part;
  set part(_LensPart value) {
    if (value == _part) {
      return;
    }
    _part = value;
    markNeedsPaint();
  }

  _Spring _lens;
  set lens(_Spring value) {
    if (value == _lens) {
      return;
    }
    if (attached) {
      _lens.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _lens = value;
    markNeedsPaint();
  }

  _DockLayout _slots;
  set slots(_DockLayout value) {
    if (value == _slots) {
      return;
    }
    _slots = value;
    markNeedsPaint();
  }

  ValueListenable<double> _jelly;
  set jelly(ValueListenable<double> value) {
    if (value == _jelly) {
      return;
    }
    if (attached) {
      _jelly.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _jelly = value;
    markNeedsPaint();
  }

  ValueListenable<double> _lift;
  set lift(ValueListenable<double> value) {
    if (value == _lift) {
      return;
    }
    if (attached) {
      _lift.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _lift = value;
    markNeedsPaint();
  }

  int _index;
  set index(int value) {
    if (value == _index) {
      return;
    }
    _index = value;
    markNeedsPaint();
  }

  Color _color;
  set color(Color value) {
    if (value == _color) {
      return;
    }
    _color = value;
    markNeedsPaint();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) {
      return;
    }
    _textDirection = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _lens.addListener(markNeedsPaint);
    _jelly.addListener(markNeedsPaint);
    _lift.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _lens.removeListener(markNeedsPaint);
    _jelly.removeListener(markNeedsPaint);
    _lift.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _outside.layer = null;
    _inside.layer = null;
    _tint.layer = null;
    _outsideMotion.layer = null;
    _insideMotion.layer = null;
    super.dispose();
  }

  Rect get _lensBounds {
    final rect = _slots
        .lensRect(
          position: _lens.value,
          stretch: _jelly.value,
          height: size.height,
          lift: _lift.value,
        )
        .shift(Offset(-_slots.cellStart(_index), 0));
    return _textDirection == TextDirection.ltr
        ? rect
        : Rect.fromLTRB(
            size.width - rect.right,
            rect.top,
            size.width - rect.left,
            rect.bottom,
          );
  }

  Matrix4? _motion(double scale) {
    if (scale == 1) {
      return null;
    }
    final center = size.center(Offset.zero);
    return Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(center.dx * (1 - scale), center.dy * (1 - scale), 0);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final motion = _part == _LensPart.inside
        ? _motion(1 + _lensMagnify * _lift.value)
        : null;
    if (motion != null) {
      transform.multiply(motion);
    }
  }

  void _paintMoved(
    PaintingContext context,
    Offset offset,
    Matrix4? motion,
    LayerHandle<TransformLayer> handle,
  ) {
    if (motion == null) {
      handle.layer = null;
      super.paint(context, offset);
      return;
    }
    handle.layer = context.pushTransform(
      needsCompositing,
      offset,
      motion,
      super.paint,
      oldLayer: handle.layer,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      return;
    }
    final rest = _motion(1);
    final magnified = _motion(1 + _lensMagnify * _lift.value);
    final bounds = Offset.zero & size;
    Rect moved(Matrix4? motion) =>
        motion == null ? bounds : MatrixUtils.transformRect(motion, bounds);
    final lensBounds = _lensBounds;
    // The lens rests [_barPadding] past its destination, over the edges of
    // the neighbours where nothing is drawn.
    final reached = Rect.fromLTRB(
      lensBounds.left + _barPadding,
      lensBounds.top,
      lensBounds.right - _barPadding,
      lensBounds.bottom,
    );
    final outside = _part != _LensPart.inside;
    final inside = _part != _LensPart.outside;
    if (!reached.overlaps(moved(rest)) && !reached.overlaps(moved(magnified))) {
      _outside.layer = null;
      _inside.layer = null;
      _tint.layer = null;
      _insideMotion.layer = null;
      if (outside) {
        _paintMoved(context, offset, rest, _outsideMotion);
      } else {
        _outsideMotion.layer = null;
      }
      return;
    }
    final reach = moved(rest).expandToInclude(bounds).inflate(_labelInset);
    final lens = Path()
      ..addRSuperellipse(
        BorderRadius.circular(
          lensBounds.height / 2,
        ).toRSuperellipse(lensBounds),
      );
    if (outside) {
      _outside.layer = context.pushClipPath(
        needsCompositing,
        offset,
        reach,
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(reach)
          ..addPath(lens, Offset.zero),
        (context, offset) => _paintMoved(context, offset, rest, _outsideMotion),
        oldLayer: _outside.layer,
      );
    } else {
      _outside.layer = null;
      _outsideMotion.layer = null;
    }
    if (inside) {
      _inside.layer = context.pushClipPath(
        needsCompositing,
        offset,
        lensBounds,
        lens,
        (context, offset) =>
            _paintTinted(context, offset, lensBounds, magnified),
        oldLayer: _inside.layer,
      );
    } else {
      _inside.layer = null;
      _tint.layer = null;
      _insideMotion.layer = null;
    }
  }

  void _paintTinted(
    PaintingContext context,
    Offset offset,
    Rect lensBounds,
    Matrix4? motion,
  ) {
    final filter = ColorFilter.mode(_color, BlendMode.srcIn);
    if (needsCompositing) {
      _tint.layer = context.pushColorFilter(
        offset,
        filter,
        (context, offset) =>
            _paintMoved(context, offset, motion, _insideMotion),
        oldLayer: _tint.layer,
      );
      return;
    }
    _tint.layer = null;
    final canvas = context.canvas
      ..saveLayer(lensBounds.shift(offset), Paint()..colorFilter = filter);
    _paintMoved(context, offset, motion, _insideMotion);
    canvas.restore();
  }
}

class _PressTransform extends SingleChildRenderObjectWidget {
  const _PressTransform({
    required this.lift,
    double? press,
    required this.pull,
    super.child,
  }) : press = press ?? lift;

  final double lift;
  final double press;
  final Offset pull;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderPressTransform(lift: lift, press: press, pull: pull);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPressTransform renderObject,
  ) {
    renderObject
      ..lift = lift
      ..press = press
      ..pull = pull;
  }
}

class _RenderPressTransform extends RenderProxyBox {
  _RenderPressTransform({
    required double lift,
    required double press,
    required Offset pull,
  }) : _lift = lift,
       _press = press,
       _pull = pull;

  double _lift;
  double _press;
  Offset _pull;
  double maxGrowth = _maxPressGrowth;

  set lift(double value) {
    if (value == _lift) {
      return;
    }
    _lift = value;
    markNeedsPaint();
  }

  set press(double value) {
    if (value == _press) {
      return;
    }
    _press = value;
    markNeedsPaint();
  }

  set pull(Offset value) {
    if (value == _pull) {
      return;
    }
    _pull = value;
    markNeedsPaint();
  }

  Matrix4 get _transform {
    final panel = Offset.zero & size;
    final swell = 1 + _lift * _growthOf(panel.longestSide, maxGrowth);
    final scaleX = swell * (1 + _pull.dx.abs() / panel.width * _pullStretch);
    final scaleY = swell * (1 + _pull.dy.abs() / panel.height * _pullStretch);
    final center = panel.center;
    return Matrix4.diagonal3Values(scaleX, scaleY, 1)..setTranslationRaw(
      center.dx * (1 - scaleX) + _pull.dx,
      center.dy * (1 - scaleY) + _pull.dy,
      0,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty || (_lift == 0 && _pull == Offset.zero)) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _transform,
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer? : null,
    );
  }

  // Keeps a pointer the swell has grown over, so a trembling one cannot flicker.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final bounds = Offset.zero & size;
    if (bounds.contains(position) || (_lift == 0 && _pull == Offset.zero)) {
      return super.hitTest(result, position: position);
    }
    if (!MatrixUtils.transformRect(_transform, bounds).contains(position)) {
      return false;
    }
    return super.hitTest(
      result,
      position: Offset(
        clampDouble(position.dx, 0, size.width - precisionErrorTolerance),
        clampDouble(position.dy, 0, size.height - precisionErrorTolerance),
      ),
    );
  }
}

double _growthOf(double side, double maxGrowth) =>
    math.min(_pressGrowth * 2, maxGrowth / side);
