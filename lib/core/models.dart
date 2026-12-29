/// Typed views over what Zigbee2MQTT publishes on `bridge/devices` and
/// `bridge/groups`. Everything the app can do is derived from `exposes`, so no
/// device model is hard-coded.
library;

typedef Json = Map<String, dynamic>;

class Expose {
  Expose(this.raw)
      : features = [
          for (final f in (raw['features'] as List? ?? const []))
            Expose((f as Map).cast<String, dynamic>()),
        ];

  final Json raw;
  final List<Expose> features;

  String get type => raw['type'] as String? ?? '';
  String get name => raw['name'] as String? ?? '';
  String get property => raw['property'] as String? ?? name;
  String get label => raw['label'] as String? ?? name;
  String get description => raw['description'] as String? ?? '';
  String get category => raw['category'] as String? ?? '';
  String get unit => raw['unit'] as String? ?? '';
  num? get min => raw['value_min'] as num?;
  num? get max => raw['value_max'] as num?;
  num? get step => raw['value_step'] as num?;
  Object? get valueOn => raw['value_on'];
  Object? get valueOff => raw['value_off'];
  List<String> get values => [for (final v in raw['values'] as List? ?? const []) '$v'];

  // Access bits: 1 = appears in state, 2 = can be set, 4 = can be read.
  int get access => raw['access'] as int? ?? 0;
  bool get inState => access & 1 != 0;
  bool get settable => access & 2 != 0;
  bool get readable => access & 4 != 0;

  Expose? feature(String name) {
    for (final f in features) {
      if (f.name == name) return f;
    }
    return null;
  }
}

class Device {
  Device(this.raw)
      : exposes = [
          for (final e in ((raw['definition'] as Map?)?['exposes'] as List? ?? const []))
            Expose((e as Map).cast<String, dynamic>()),
        ];

  final Json raw;
  final List<Expose> exposes;

  Map? get _definition => raw['definition'] as Map?;

  String get ieee => raw['ieee_address'] as String;
  String get name => raw['friendly_name'] as String? ?? ieee;
  bool get isCoordinator => raw['type'] == 'Coordinator';
  bool get isRouter => raw['type'] == 'Router';
  bool get supported => _definition != null;
  bool get disabled => raw['disabled'] == true;
  String get interview => raw['interview_state'] as String? ?? '';
  String get vendor => _definition?['vendor'] as String? ?? raw['manufacturer'] as String? ?? '';
  String get model => _definition?['model'] as String? ?? raw['model_id'] as String? ?? '';
  String get product => _definition?['description'] as String? ?? '';
  String get note => raw['description'] as String? ?? '';
  String get softwareBuild => raw['software_build_id'] as String? ?? '';
  bool get supportsOta => _definition?['supports_ota'] == true;

  late final Expose? light = _firstOf('light');
  late final Expose? _switch = _firstOf('switch');

  Expose? _firstOf(String type) {
    for (final e in exposes) {
      if (e.type == type) return e;
    }
    return null;
  }

  Expose? expose(String name) {
    for (final e in exposes) {
      if (e.name == name) return e;
    }
    return null;
  }

  bool get isLight => light != null;

  /// The on/off control of whatever this is, a purifier's fan included.
  Expose? get mainSwitch {
    if (power != null) return power;
    final fan = _firstOf('fan')?.feature('state');
    return fan != null && fan.settable ? fan : null;
  }

  /// Whether Zigbee2MQTT is told by the device itself when [property] changes.
  bool get reports => (raw['endpoints'] as Map? ?? const {}).values.any((e) => ((e as Map)['configured_reportings'] as List? ?? const []).isNotEmpty);

  /// The on/off feature of a light or plug: what a room can switch.
  Expose? get power => (light ?? _switch)?.feature('state');
  bool get switchable => power != null;

  Expose? get brightness => light?.feature('brightness');
  Expose? get colorTemp => light?.feature('color_temp');
  bool get hasColor => colorProperty != null;
  String? get colorProperty =>
      (light?.feature('color_xy') ?? light?.feature('color_hs'))?.property;

  List<String> get effectValues => expose('effect')?.values ?? const [];
  bool get hasEffectSpeed => expose('effect_speed') != null;
  bool get hasEffectColor => expose('effect_color') != null;
}

class SceneRef {
  const SceneRef(this.id, this.name);
  final int id;
  final String name;
}

class Group {
  Group(this.raw);
  final Json raw;

  int get id => raw['id'] as int;
  String get name => raw['friendly_name'] as String? ?? '$id';
  List<String> get memberIds => {
        for (final m in raw['members'] as List? ?? const []) (m as Map)['ieee_address'] as String,
      }.toList();
  List<SceneRef> get scenes => [
        for (final s in raw['scenes'] as List? ?? const [])
          SceneRef((s as Map)['id'] as int, s['name'] as String? ?? 'Scene ${s['id']}'),
      ]..sort((a, b) => a.id.compareTo(b.id));
}
