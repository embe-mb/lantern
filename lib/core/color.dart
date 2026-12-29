/// Colour conversions between what bulbs report (CIE xy, mireds) and what a
/// screen shows (sRGB).
library;

import 'dart:math' as math;
import 'dart:ui' show Color;

class Xy {
  const Xy(this.x, this.y);
  final double x;
  final double y;

  Map<String, double> toJson() => {'x': _round(x), 'y': _round(y)};
  static double _round(double v) => (v * 10000).round() / 10000;

  @override
  bool operator ==(Object other) => other is Xy && _round(x) == _round(other.x) && _round(y) == _round(other.y);
  @override
  int get hashCode => Object.hash(_round(x), _round(y));
}

/// A light's brightness is shown separately, so this returns the hue at full
/// strength.
Color xyToColor(Xy c) {
  if (c.y <= 0) return const Color(0xFFFFFFFF);
  final bigX = c.x / c.y;
  final bigZ = (1 - c.x - c.y) / c.y;
  var r = bigX * 3.2404542 - 1.5371385 - bigZ * 0.4985314;
  var g = -bigX * 0.9692660 + 1.8760108 + bigZ * 0.0415560;
  var b = bigX * 0.0556434 - 0.2040259 + bigZ * 1.0572252;
  r = math.max(0, r);
  g = math.max(0, g);
  b = math.max(0, b);
  final top = math.max(r, math.max(g, b));
  if (top <= 0) return const Color(0xFFFFFFFF);
  return Color.from(alpha: 1, red: _gamma(r / top), green: _gamma(g / top), blue: _gamma(b / top));
}

Xy colorToXy(Color c) {
  final r = _linear(c.r), g = _linear(c.g), b = _linear(c.b);
  final x = r * 0.4124564 + g * 0.3575761 + b * 0.1804375;
  final y = r * 0.2126729 + g * 0.7151522 + b * 0.0721750;
  final z = r * 0.0193339 + g * 0.1191920 + b * 0.9503041;
  final sum = x + y + z;
  return sum == 0 ? const Xy(0.3127, 0.3290) : Xy(x / sum, y / sum);
}

double _gamma(double v) => v <= 0.0031308 ? 12.92 * v : 1.055 * math.pow(v, 1 / 2.4) - 0.055;
double _linear(double v) => v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

/// Tanner Helland's black-body approximation, good for 1000–12000 K.
Color miredToColor(num mired) {
  final t = 10000 / math.max(1, mired);
  final r = t <= 66 ? 255.0 : 329.698727446 * math.pow(t - 60, -0.1332047592);
  final g = t <= 66 ? 99.4708025861 * math.log(t) - 161.1195681661 : 288.1221695283 * math.pow(t - 60, -0.0755148492);
  final b = t >= 66 ? 255.0 : (t <= 19 ? 0.0 : 138.5177312231 * math.log(t - 10) - 305.0447927307);
  int c(num v) => v.clamp(0, 255).round();
  return Color.fromARGB(255, c(r), c(g), c(b));
}

int miredToKelvin(num mired) => (1000000 / math.max(1, mired) / 50).round() * 50;
