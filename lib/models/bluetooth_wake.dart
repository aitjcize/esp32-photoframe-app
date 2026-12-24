enum WakeMode {
  pulse('XY-MBO26A'),
  link('XY-MBO6BA');

  const WakeMode(this.module);
  final String module;

  static WakeMode? parse(Object? value) => switch (value) {
    'pulse' => pulse,
    'link' => link,
    _ => null,
  };
}

/// Firmware lists the shared button first and any dedicated inputs after it.
class BluetoothWakeConfig {
  const BluetoothWakeConfig(
    this.pins,
    this.enabled,
    this.gpio,
    this.mac, {
    this.mode,
    this.builtin = false,
  });

  final List<int> pins;
  final bool enabled;
  final int gpio;
  final String mac;
  // The radio is part of the frame: no module to choose
  final bool builtin;
  // Older firmware has a fixed pulse output and cannot accept a mode field.
  final WakeMode? mode;
  WakeMode get effectiveMode => mode ?? WakeMode.pulse;

  static bool validMac(String mac) =>
      RegExp(r'^(?:[0-9A-F]{2}:){5}[0-9A-F]{2}$').hasMatch(mac) &&
      mac != '00:00:00:00:00:00' &&
      mac != 'FF:FF:FF:FF:FF:FF';

  static BluetoothWakeConfig? parse(Map<String, dynamic> json) {
    final builtin = json['bt_wake_builtin'] == true;
    final reported = json['bt_wake_mac'];
    final address = reported is String ? reported.toUpperCase() : '';
    final pins = json['bt_wake_pins'];
    if (pins is! List ||
        pins.isEmpty ||
        !pins.every((p) => p is int && p >= 0)) {
      return null;
    }
    final mode = WakeMode.parse(json['bt_wake_mode']);
    if (mode == null && json.containsKey('bt_wake_mode')) return null;
    final choices = pins.cast<int>().toSet().toList();
    final gpio = json['bt_wake_gpio'];
    return BluetoothWakeConfig(
      choices,
      json['bt_wake_enabled'] == true && gpio is int && choices.contains(gpio),
      gpio is int && choices.contains(gpio) ? gpio : choices.first,
      validMac(address) ? address : '',
      // Not the owner's to choose, nor to be sent back
      mode: builtin ? null : mode,
      builtin: builtin,
    );
  }

  Map<String, dynamic> toPatch() => {
    'bt_wake_enabled': enabled,
    if (mode != null) 'bt_wake_mode': mode!.name,
    'bt_wake_gpio': gpio,
    'bt_wake_mac': mac,
  };
}

/// The phone's BLE identifier can differ from the MAC (CoreBluetooth).
typedef WakeTarget = ({
  String frameId,
  String mac,
  String localId,
  WakeMode mode,
  String name,
});

/// How to wake the frame, as /api/system-info reports it while it can be. A
/// null address could not be read this time; an empty one was never entered.
/// Only built-in radios have a name.
typedef WakeRadio = ({String? mac, String name, WakeMode mode});

WakeRadio? parseWakeRadio(Map<String, dynamic> json) {
  final wake = json['bt_wake'];
  if (wake is! Map) return null;
  final mode = wake.containsKey('mode')
      ? WakeMode.parse(wake['mode'])
      : WakeMode.pulse;
  if (mode == null) return null;
  final mac = wake['mac'];
  final name = wake['name'];
  final address = mac is String ? mac.toUpperCase() : null;
  return (
    mac: address == '' || BluetoothWakeConfig.validMac(address ?? '')
        ? address
        : null,
    name: name is String ? name : '',
    mode: mode,
  );
}

/// The setup hotspot of the frame whose built-in radio is called [name], which
/// tells whose it is. Null for any other radio, and during setup.
String? setupSsidOfRadio(String name) {
  final suffix = RegExp(r'^Frame ([0-9A-F]{5})$').firstMatch(name)?[1];
  return suffix == null ? null : 'PhotoFrame - $suffix';
}

/// Whether [advertised] is the radio called [name], e.g. "Frame DAFC8",
/// which is "PF-DAFC8" while its frame is in WiFi setup.
bool isRadioName(String advertised, String name) {
  if (name.isEmpty) return false;
  final suffix = RegExp(r'^Frame ([0-9A-F]{5})$').firstMatch(name)?[1];
  return advertised == name || (suffix != null && advertised == 'PF-$suffix');
}
