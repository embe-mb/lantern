/// Names and looks for the animations bulbs can run by themselves.
library;

import 'dart:ui' show Color;

class LightEffect {
  const LightEffect(this.id, this.name, this.blurb, this.palette, {this.flicker = 0.2});
  final String id;
  final String name;
  final String blurb;
  final List<Color> palette;

  /// 0 = slow drift, 1 = restless. Only steers the preview on screen.
  final double flicker;
}

const _effects = [
  LightEffect('candle', 'Candle', 'Soft, uneven flicker', [Color(0xFFFFB347), Color(0xFFFF7A1A), Color(0xFF7A2E05)], flicker: .8),
  LightEffect('fireplace', 'Fireplace', 'Deeper, livelier flames', [Color(0xFFFF8A2B), Color(0xFFE2401B), Color(0xFF5C1206)], flicker: 1),
  LightEffect('colorloop', 'Color loop', 'Drifts through every hue', [Color(0xFFFF4D6D), Color(0xFF4DD2FF), Color(0xFF9BFF5C)], flicker: .25),
  LightEffect('sunrise', 'Sunrise', 'Slowly brightens from deep red', [Color(0xFFFFD27A), Color(0xFFFF7E5F), Color(0xFF5B2A6E)], flicker: .05),
  LightEffect('sunset', 'Sunset', 'Slowly fades to a warm glow', [Color(0xFFFF9A56), Color(0xFFD6456B), Color(0xFF3B1C57)], flicker: .05),
  LightEffect('sparkle', 'Sparkle', 'Quick bright glints', [Color(0xFFFFFFFF), Color(0xFFFFE3A8), Color(0xFF8A7350)], flicker: .9),
  LightEffect('opal', 'Opal', 'Milky colors, slowly shifting', [Color(0xFFF4DDFF), Color(0xFFBDEBFF), Color(0xFFFFD9C2)], flicker: .15),
  LightEffect('glisten', 'Glisten', 'Gentle shimmer', [Color(0xFFE8F7FF), Color(0xFFA9D8FF), Color(0xFF6C8FD6)], flicker: .5),
  LightEffect('underwater', 'Underwater', 'Rippling blue and green', [Color(0xFF4FE0D0), Color(0xFF1E7FD0), Color(0xFF0A2E6B)], flicker: .35),
  LightEffect('cosmos', 'Cosmos', 'Deep violet and blue', [Color(0xFFB46BFF), Color(0xFF4B3BFF), Color(0xFF12083F)], flicker: .2),
  LightEffect('sunbeam', 'Sunbeam', 'Warm light through leaves', [Color(0xFFFFE27A), Color(0xFFFFB347), Color(0xFF8AA84B)], flicker: .3),
  LightEffect('enchant', 'Enchant', 'Pink and violet glow', [Color(0xFFFF8AD8), Color(0xFFA36BFF), Color(0xFF3FD0C9)], flicker: .35),
];

/// One-shot signals and stop commands: not something to pick as a mood.
const _notAnimations = {
  'blink', 'breathe', 'okay', 'channel_change', 'none', '', //
  'finish_effect', 'stop_effect', 'stop_hue_effect', 'stop_colorloop',
};

/// The animations a device offers, from its own `effect` list. Ones this app
/// has never heard of are still offered, under a tidied name.
List<LightEffect> animationsOf(List<String> effectValues) =>
    [for (final v in effectValues) if (!_notAnimations.contains(v)) effectById(v)];

bool isAnimation(Object? id) => id is String && !_notAnimations.contains(id) && !id.startsWith('unknown');

LightEffect effectById(String id) {
  for (final e in _effects) {
    if (e.id == id) return e;
  }
  final words = id.replaceAll('_', ' ');
  return LightEffect(id, words.isEmpty ? id : words[0].toUpperCase() + words.substring(1), 'Built into this light',
      const [Color(0xFFFFD9A0), Color(0xFFB08BFF), Color(0xFF3A3560)]);
}

/// The value that ends an animation on this device, or null if it has none.
String? stopValue(List<String> effectValues, String? running) {
  for (final v in ['stop_hue_effect', if (running == 'colorloop') 'stop_colorloop', 'none', 'stop_effect']) {
    if (effectValues.contains(v)) return v;
  }
  return null;
}
