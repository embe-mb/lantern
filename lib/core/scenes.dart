/// Scenes.
///
/// A Zigbee scene lives in the bulbs and holds on/off, brightness and color,
/// but not an animation. So a scene here has two parts:
///
///  * a normal Zigbee scene, written to each light with its own values, which
///    wall remotes, Home Assistant and the Zigbee2MQTT page can also use;
///  * a "recipe" with everything the editor needs, animations included. It is
///    kept in the group's own options in Zigbee2MQTT, so every phone sees the
///    same scenes and Zigbee2MQTT's backup includes them.
library;

import 'dart:convert';

import 'color.dart';
import 'effects.dart';
import 'models.dart';

/// The group option holding the recipes, as one JSON string. (Zigbee2MQTT
/// merges objects, so a plain object could never have a scene removed.)
const recipeOption = 'lantern_scenes';

/// How one light should look.
class Look {
  const Look({this.on = true, this.brightness = 254, this.xy, this.mired, this.effect, this.speed = 0.5, this.tint = false});

  final bool on;
  final int brightness;
  final Xy? xy;
  final int? mired;
  final String? effect;
  final double speed;

  /// Whether the animation uses [xy] as its base color instead of its own.
  final bool tint;

  Look copyWith({bool? on, int? brightness, double? speed, bool? tint}) => Look(
      on: on ?? this.on, brightness: brightness ?? this.brightness, xy: xy, mired: mired,
      effect: effect, speed: speed ?? this.speed, tint: tint ?? this.tint);
  Look withXy(Xy v) => Look(on: true, brightness: brightness, xy: v, speed: speed);

  /// Base color for the running animation; null gives it back its own colors.
  Look withTint(Xy? v) => Look(on: true, brightness: brightness, xy: v ?? xy, mired: v == null ? mired : null, effect: effect, speed: speed, tint: v != null);
  Look withMired(int v) => Look(on: true, brightness: brightness, mired: v);
  Look withEffect(String? v) =>
      Look(on: true, brightness: brightness, xy: xy, mired: mired, effect: v, speed: speed, tint: false);

  /// This look on a light that may not be able to do all of it.
  Look fitTo(Device d) {
    if (effect == null || d.effectValues.contains(effect)) return this;
    final base = Look(on: on, brightness: brightness, xy: xy, mired: mired, speed: speed);
    if (tint && xy != null) return base;
    final color = effectById(effect!).palette.first;
    return d.hasColor ? Look(on: on, brightness: brightness, xy: colorToXy(color), speed: speed) : base;
  }

  /// Whether [state] shows this look's color. Lights round what they are told
  /// and keep it within what they can make, so only a clear difference counts.
  bool colorShownIn(Device d, Json state) {
    if (!on || effect != null) return true;
    final mode = state['color_mode'];
    if (mired != null && d.colorTemp != null) {
      final now = state[d.colorTemp!.property];
      if (d.hasColor && mode != null && mode != 'color_temp') return false;
      final want = mired!.clamp(d.colorTemp!.min ?? 0, d.colorTemp!.max ?? 1000);
      return now is! num || (now - want).abs() <= 15;
    }
    if (xy != null && d.hasColor) {
      if (mode == 'color_temp') return false;
      final now = state[d.colorProperty];
      if (now is! Map || now['x'] is! num || now['y'] is! num) return true;
      final want = xy!.toJson();
      return ((now['x'] as num) - (want['x'] as num)).abs() < .05 && ((now['y'] as num) - (want['y'] as num)).abs() < .05;
    }
    return true;
  }

  Json toJson() => {
        's': on ? 1 : 0,
        'b': brightness,
        if (xy != null) 'x': [xy!.toJson()['x'], xy!.toJson()['y']],
        if (mired != null) 't': mired,
        if (effect != null) 'e': effect,
        if (effect != null) 'v': (speed * 100).round() / 100,
        if (effect != null && tint) 'c': 1,
      };

  factory Look.fromJson(Json j) {
    final x = j['x'];
    return Look(
      on: j['s'] != 0,
      brightness: ((j['b'] as num?) ?? 254).round().clamp(1, 254),
      xy: x is List && x.length == 2 ? Xy((x[0] as num).toDouble(), (x[1] as num).toDouble()) : null,
      mired: (j['t'] as num?)?.round(),
      effect: j['e'] as String?,
      speed: ((j['v'] as num?) ?? 0.5).toDouble().clamp(0, 1),
      tint: j['c'] == 1,
    );
  }

  /// What a light is doing now.
  factory Look.fromState(Device d, Json state) {
    final color = state[d.colorProperty];
    Xy? xy;
    if (color is Map && color['x'] is num && color['y'] is num) {
      xy = Xy((color['x'] as num).toDouble(), (color['y'] as num).toDouble());
    }
    final temp = state[d.colorTemp?.property];
    final byTemp = temp is num && (state['color_mode'] == 'color_temp' || xy == null);
    final effect = state['effect'];
    final bri = state[d.brightness?.property];
    return Look(
      on: state[d.power?.property] == (d.power?.valueOn ?? 'ON'),
      brightness: bri is num ? bri.round().clamp(1, 254) : 254,
      xy: byTemp ? null : xy,
      mired: byTemp ? temp.round() : null,
      effect: isAnimation(effect) && d.effectValues.contains(effect) ? effect as String : null,
      speed: state['effect_speed'] is num ? (state['effect_speed'] as num).toDouble().clamp(0, 1) : 0.5,
    );
  }
}

class Recipe {
  const Recipe({required this.name, required this.looks, this.transition = 1, this.direct});
  final String name;
  final Map<String, Look> looks; // by IEEE address
  /// Lights that did not store the scene themselves (some have room for only
  /// a handful), so the app sets them one by one. Null if that is not known.
  final Set<String>? direct;
  bool isDirect(String ieee) => direct?.contains(ieee) ?? true;
  Recipe withDirect(Set<String>? v) => Recipe(name: name, looks: looks, transition: transition, direct: v);

  final int transition; // whole seconds: fractions need a command not every bulb knows

  Json toJson() => {'n': name, 'tr': transition, if (direct != null) 'd': direct!.toList(), 'l': {for (final e in looks.entries) e.key: e.value.toJson()}};
  factory Recipe.fromJson(Json j) => Recipe(
        name: j['n'] as String? ?? '',
        transition: ((j['tr'] as num?) ?? 1).round(),
        direct: j['d'] is List ? {for (final i in j['d'] as List) '$i'} : null,
        looks: {
          for (final e in ((j['l'] as Map?) ?? const {}).entries)
            e.key as String: Look.fromJson((e.value as Map).cast<String, dynamic>()),
        },
      );
}

String encodeRecipes(Map<int, Recipe> recipes) =>
    jsonEncode({'v': 1, 'scenes': {for (final e in recipes.entries) '${e.key}': e.value.toJson()}});

Map<int, Recipe> decodeRecipes(Object? option) {
  if (option is! String || option.isEmpty) return {};
  try {
    final scenes = (jsonDecode(option) as Map)['scenes'] as Map;
    return {
      for (final e in scenes.entries) int.parse(e.key as String): Recipe.fromJson((e.value as Map).cast<String, dynamic>()),
    };
  } catch (_) {
    return {}; // Written by hand or by a newer version: fall back to plain scenes.
  }
}

/// The `scene_add` value for one light. Zigbee2MQTT silently drops anything
/// but these fields, animations included.
Json sceneAddPayload({required Device device, required int sceneId, required int groupId, required String name, required int transition, required Look look}) => {
      'ID': sceneId,
      'group_id': groupId,
      'name': name,
      'transition': transition,
      'state': look.on ? 'ON' : 'OFF',
      if (look.on && device.brightness != null) 'brightness': look.brightness,
      if (look.on && look.mired != null && device.colorTemp != null)
        'color_temp': look.mired
      else if (look.on && look.xy != null && device.hasColor)
        'color': look.xy!.toJson(),
    };

/// The messages that give a light this look, to be sent in this order with a
/// short gap between them.
///
/// An animation must not share a message with a color or brightness:
/// Zigbee2MQTT would start it and then send the plain color, which stops it.
/// Starting one also resets the brightness, so brightness goes last.
List<Json> lookMessages(Device d, Look look, {String? running, num? transition}) {
  final power = d.power?.property ?? 'state';
  if (!look.on) return [{power: d.power?.valueOff ?? 'OFF'}];
  final effect = look.effect;
  if (effect != null && d.effectValues.contains(effect)) return effectMessages(d, look);

  final stop = isAnimation(running) ? stopValue(d.effectValues, running) : null;
  return [
    if (stop != null) {'effect': stop},
    {
      power: d.power?.valueOn ?? 'ON',
      if (d.brightness != null) d.brightness!.property: look.brightness,
      if (look.mired != null && d.colorTemp != null)
        d.colorTemp!.property: look.mired
      else if (look.xy != null && d.hasColor)
        d.colorProperty!: look.xy!.toJson(),
      if (transition != null && d.isLight) 'transition': transition,
    },
  ];
}

List<Json> effectMessages(Device d, Look look) => [
      {'effect': look.effect, if (d.hasEffectSpeed) 'effect_speed': look.speed},
      if (look.tint && look.xy != null && d.hasEffectColor)
        {'effect_color': look.xy!.toJson(), if (d.hasEffectSpeed) 'effect_speed': look.speed},
      if (d.brightness != null) {d.brightness!.property: look.brightness},
    ];
