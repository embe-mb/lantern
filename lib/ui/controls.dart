import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../core/color.dart';
import '../core/effects.dart';
import '../core/models.dart';
import '../core/scenes.dart';
import 'theme.dart';

/// Passes on at most one value per [period], and always the last one: a
/// dragged slider must not flood the Zigbee network.
class Throttle<T> {
  Throttle(this.send, {this.period = const Duration(milliseconds: 250)});
  final void Function(T) send;
  final Duration period;
  Timer? _timer;
  T? _pending;
  bool _has = false;

  void call(T value) {
    if (_timer != null) {
      _pending = value;
      _has = true;
      return;
    }
    send(value);
    _timer = Timer(period, _tick);
  }

  void _tick() {
    _timer = null;
    if (!_has) return;
    _has = false;
    call(_pending as T);
  }

  void dispose() {
    _timer?.cancel();
    if (_has) send(_pending as T);
    _has = false;
  }
}

/// A slider that keeps the finger's value while the home catches up.
class LiveSlider extends StatefulWidget {
  const LiveSlider({super.key, required this.value, required this.onChanged, this.min = 0, this.max = 1, this.divisions, this.gradient, this.label, this.activeColor});
  final double value, min, max;
  final int? divisions;
  final ValueChanged<double> onChanged;
  final List<Color>? gradient;
  final String? label;
  final Color? activeColor;
  @override
  State<LiveSlider> createState() => _LiveSliderState();
}

class _LiveSliderState extends State<LiveSlider> {
  double? _held;
  Timer? _release;
  late final _throttle = Throttle<double>((v) => widget.onChanged(v));

  @override
  void dispose() {
    _release?.cancel();
    _throttle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slider = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: widget.gradient == null ? 10 : 14,
        activeTrackColor: widget.gradient == null ? widget.activeColor : Colors.transparent,
        inactiveTrackColor: widget.gradient == null ? null : Colors.transparent,
        thumbColor: widget.gradient == null ? widget.activeColor : Colors.white,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 11),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 20),
        tickMarkShape: SliderTickMarkShape.noTickMark,
      ),
      child: Slider(
        value: (_held ?? widget.value).clamp(widget.min, widget.max),
        min: widget.min,
        max: widget.max,
        divisions: widget.divisions,
        semanticFormatterCallback: widget.label == null ? null : (v) => '${widget.label} ${((v - widget.min) / (widget.max - widget.min) * 100).round()}%',
        onChanged: (v) {
          _release?.cancel();
          setState(() => _held = v);
          _throttle(v);
        },
        onChangeEnd: (_) => _release = Timer(const Duration(milliseconds: 1500), () => setState(() => _held = null)),
      ),
    );
    if (widget.gradient == null) return slider;
    return Stack(alignment: Alignment.center, children: [
      Positioned.fill(
        left: 14,
        right: 14,
        child: Center(
          child: Container(
            height: 22,
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(11), gradient: LinearGradient(colors: widget.gradient!)),
          ),
        ),
      ),
      slider,
    ]);
  }
}

/// Hue around, saturation outwards.
class ColorWheel extends StatelessWidget {
  const ColorWheel({super.key, required this.color, required this.onChanged});
  final Color? color;
  final ValueChanged<Color> onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final size = math.min(box.maxWidth, 280.0);
        void pick(Offset p) {
          final d = p - Offset(size / 2, size / 2);
          final hue = (math.atan2(d.dy, d.dx) * 180 / math.pi + 360) % 360;
          onChanged(HSVColor.fromAHSV(1, hue, (d.distance / (size / 2)).clamp(0, 1), 1).toColor());
        }
        return Center(
          child: Semantics(
            label: 'Color wheel',
            // The eager recognizer claims every drag that starts on the wheel,
            // or the page behind would scroll instead.
            child: RawGestureDetector(
              gestures: {EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(EagerGestureRecognizer.new, (_) {})},
              child: Listener(
                onPointerDown: (e) => pick(e.localPosition),
                onPointerMove: (e) => pick(e.localPosition),
                child: CustomPaint(size: Size.square(size), painter: _WheelPainter(color)),
              ),
            ),
          ),
        );
      });
}

class _WheelPainter extends CustomPainter {
  _WheelPainter(this.color);
  final Color? color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final rect = Rect.fromCircle(center: c, radius: r);
    canvas.drawCircle(c, r, Paint()..shader = SweepGradient(colors: [for (var h = 0; h <= 360; h += 30) HSVColor.fromAHSV(1, h % 360.0, 1, 1).toColor()]).createShader(rect));
    canvas.drawCircle(c, r, Paint()..shader = const RadialGradient(colors: [Colors.white, Color(0x00FFFFFF)]).createShader(rect));
    if (color == null) return;
    final hsv = HSVColor.fromColor(color!);
    final a = hsv.hue * math.pi / 180;
    final p = c + Offset(math.cos(a), math.sin(a)) * (hsv.saturation * (r - 14));
    canvas.drawCircle(p, 15, Paint()..color = const Color(0x55000000)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
    canvas.drawCircle(p, 14, Paint()..color = Colors.white);
    canvas.drawCircle(p, 11, Paint()..color = color!);
  }

  @override
  bool shouldRepaint(_WheelPainter old) => old.color != color;
}

/// A moving impression of an animation, so it can be judged by eye.
class EffectPreview extends StatefulWidget {
  const EffectPreview(this.effect, {super.key, this.speed = .5, this.tint});
  final LightEffect effect;
  final double speed;
  final Color? tint;
  @override
  State<EffectPreview> createState() => _EffectPreviewState();
}

class _EffectPreviewState extends State<EffectPreview> with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(vsync: this, duration: const Duration(seconds: 600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _clock.stop() : _clock.repeat();
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tint;
    final palette = t == null ? widget.effect.palette : [Color.lerp(t, Colors.white, .35)!, t, Color.lerp(t, Colors.black, .7)!];
    return RepaintBoundary(child: CustomPaint(painter: _EffectPainter(_clock, palette, widget.effect.flicker, widget.speed), child: const SizedBox.expand()));
  }
}

class _EffectPainter extends CustomPainter {
  _EffectPainter(this.clock, this.palette, this.flicker, this.speed) : super(repaint: clock);
  final AnimationController clock;
  final List<Color> palette;
  final double flicker, speed;

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value * 600 * (.4 + speed * 1.2) * (.25 + flicker * 2.2);
    final rect = Offset.zero & size;
    canvas.clipRect(rect);
    canvas.drawRect(rect, Paint()..color = palette.last);
    for (var i = 0; i < 5; i++) {
      final p = i * 1.7;
      final glow = .55 + .45 * math.sin(t * 1.3 + p * 2.1) * math.sin(t * .7 + p);
      final at = Offset(size.width * (.5 + .42 * math.sin(t * .31 + p)), size.height * (.55 + .4 * math.cos(t * .23 + p * 1.3)));
      final r = size.longestSide * (.35 + .12 * math.sin(t * .5 + p));
      final color = palette[i % (palette.length - 1)];
      canvas.drawCircle(at, r, Paint()..shader = RadialGradient(colors: [color.withValues(alpha: glow.clamp(.15, 1)), color.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: at, radius: r)));
    }
  }

  @override
  bool shouldRepaint(_EffectPainter old) => old.palette != palette || old.speed != speed;
}

/// Everything one light can do, driven by what it says it supports.
class LookControls extends StatefulWidget {
  const LookControls({super.key, required this.device, required this.look, required this.onChanged});
  final Device device;
  final Look look;
  final ValueChanged<Look> onChanged;
  @override
  State<LookControls> createState() => _LookControlsState();
}

class _LookControlsState extends State<LookControls> {
  late Look _look = widget.look;
  late String _tab = _tabFor(widget.look);
  Timer? _settle;
  late final _throttle = Throttle<Look>((l) => widget.onChanged(l));

  List<LightEffect> get _animations => animationsOf(widget.device.effectValues);
  List<(String, IconData)> get _tabs => [
        if (widget.device.colorTemp != null) ('White', Icons.wb_incandescent_outlined),
        if (widget.device.hasColor) ('Color', Icons.palette_outlined),
        if (_animations.isNotEmpty) ('Animation', Icons.auto_awesome_outlined),
      ];

  String _tabFor(Look l) {
    if (l.effect != null) return 'Animation';
    if (l.xy != null && widget.device.hasColor) return 'Color';
    return _tabs.isEmpty ? '' : _tabs.first.$1;
  }

  @override
  void didUpdateWidget(LookControls old) {
    super.didUpdateWidget(old);
    if (_settle?.isActive != true) _look = widget.look;
  }

  @override
  void dispose() {
    _settle?.cancel();
    _throttle.dispose();
    super.dispose();
  }

  void _set(Look l) {
    setState(() => _look = l);
    _settle?.cancel();
    _settle = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _look = widget.look);
    });
    _throttle(l);
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.device;
    final text = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (d.brightness != null) ...[
        Row(children: [
          Expanded(child: Text('Brightness', style: text.titleSmall)),
          Text(_look.on ? percent(_look.brightness) : 'Off', style: text.bodyMedium),
        ]),
        LiveSlider(label: 'Brightness', value: _look.brightness.toDouble(), min: 1, max: 254, onChanged: (v) => _set(_look.copyWith(on: true, brightness: v.round()))),
        const SizedBox(height: 8),
      ],
      if (_tabs.length > 1)
        SegmentedButton<String>(
          segments: [for (final (name, icon) in _tabs) ButtonSegment(value: name, label: Text(name), icon: Icon(icon))],
          selected: {_tab},
          showSelectedIcon: false,
          onSelectionChanged: (s) => setState(() => _tab = s.first),
        ),
      const SizedBox(height: 18),
      if (_tab == 'White') _white(d),
      if (_tab == 'Color') ColorWheel(color: _look.xy == null ? null : xyToColor(_look.xy!), onChanged: (c) => _set(_look.withXy(colorToXy(c)))),
      if (_tab == 'Animation') _animation(d),
    ]);
  }

  Widget _white(Device d) {
    final min = (d.colorTemp!.min ?? 153).toDouble(), max = (d.colorTemp!.max ?? 500).toDouble();
    final now = (_look.mired ?? 370).toDouble().clamp(min, max);
    return Column(children: [
      // Warm on the left: mireds run the other way.
      LiveSlider(
        label: 'Coolness',
        value: max - now,
        max: max - min,
        gradient: [for (var i = 0; i <= 6; i++) miredToColor(max - (max - min) * i / 6)],
        onChanged: (v) => _set(_look.withMired((max - v).round())),
      ),
      Text(_look.mired == null ? 'Warm to cool' : '${miredToKelvin(now)} K'),
      const SizedBox(height: 12),
      Wrap(spacing: 8, children: [
        for (final (name, mired) in const [('Candle warm', 500), ('Cozy', 400), ('Reading', 300), ('Bright', 230), ('Daylight', 160)])
          if (mired >= min - 20 && mired <= max + 20)
            ActionChip(
              avatar: CircleAvatar(backgroundColor: miredToColor(mired)),
              label: Text(name),
              onPressed: () => _set(_look.withMired(mired.clamp(min, max).round())),
            ),
      ]),
    ]);
  }

  Widget _animation(Device d) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final playing = _look.effect;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (playing != null) ...[
        if (d.hasEffectSpeed) ...[
          Row(children: [
            Expanded(child: Text('Speed', style: text.titleSmall)),
            const Text('slow to fast'),
          ]),
          LiveSlider(label: 'Speed', value: _look.speed, onChanged: (v) => _set(_look.copyWith(speed: v))),
        ],
        if (d.hasEffectColor) ...[
          Row(children: [
            Expanded(child: Text('Base color', style: text.titleSmall)),
            if (_look.tint) TextButton(onPressed: () => _set(_look.withTint(null)), child: const Text('Use its own colors')),
          ]),
          LiveSlider(
            label: 'Base color',
            value: _look.tint && _look.xy != null ? HSVColor.fromColor(xyToColor(_look.xy!)).hue : 0,
            max: 359,
            gradient: [for (var h = 0; h <= 360; h += 40) HSVColor.fromAHSV(1, h % 360.0, .85, 1).toColor()],
            onChanged: (v) => _set(_look.withTint(colorToXy(HSVColor.fromAHSV(1, v, .85, 1).toColor()))),
          ),
        ],
        OutlinedButton.icon(onPressed: () => _set(_look.withEffect(null)), icon: const Icon(Icons.stop), label: Text('Stop ${effectById(playing).name}')),
        const SizedBox(height: 14),
      ],
      GridView.extent(
        maxCrossAxisExtent: 190,
        childAspectRatio: 1.45,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          for (final e in _animations)
            Semantics(
              button: true,
              selected: playing == e.id,
              child: Material(
                clipBehavior: Clip.antiAlias,
                borderRadius: BorderRadius.circular(18),
                child: Stack(fit: StackFit.expand, children: [
                  EffectPreview(e, speed: playing == e.id ? _look.speed : .5, tint: playing == e.id && _look.tint ? lookColor(_look) : null),
                  const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, stops: [.25, 1], colors: [Color(0x00000000), Color(0xB0000000)]))),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.end, children: [
                      Text(e.name, style: text.titleSmall?.copyWith(color: Colors.white)),
                      Text(e.blurb, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: Colors.white.withValues(alpha: .85))),
                    ]),
                  ),
                  if (playing == e.id) DecoratedBox(decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: scheme.primary, width: 3))),
                  InkWell(onTap: () => _set(_look.withEffect(e.id))),
                ]),
              ),
            ),
        ],
      ),
    ]);
  }
}

/// A round swatch of a look; animations are drawn as a swirl of their colors.
class LookDot extends StatelessWidget {
  const LookDot(this.look, {super.key, this.size = 40, this.icon});
  final Look look;
  final double size;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final color = lookColor(look);
    final scheme = Theme.of(context).colorScheme;
    final palette = look.effect == null || look.tint ? null : effectById(look.effect!).palette;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color ?? scheme.surfaceContainerHighest,
        gradient: palette == null || !look.on ? null : SweepGradient(colors: [...palette, palette.first]),
        boxShadow: color == null ? null : [BoxShadow(color: color.withValues(alpha: .45), blurRadius: 10)],
      ),
      child: icon == null ? null : Icon(icon, size: size * .5, color: color == null ? scheme.onSurfaceVariant : (color.computeLuminance() > .4 ? Colors.black87 : Colors.white)),
    );
  }
}
