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
  });

  final List<int> pins;
  final bool enabled;
  final int gpio;
  final String mac;
  // Older firmware has a fixed pulse output and cannot accept a mode field.
  final WakeMode? mode;
  WakeMode get effectiveMode => mode ?? WakeMode.pulse;

  static bool validMac(String mac) =>
      RegExp(r'^(?:[0-9A-F]{2}:){5}[0-9A-F]{2}$').hasMatch(mac) &&
      mac != '00:00:00:00:00:00' &&
      mac != 'FF:FF:FF:FF:FF:FF';

  static BluetoothWakeConfig? parse(Map<String, dynamic> json) {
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
    final mac = json['bt_wake_mac'];
    return BluetoothWakeConfig(
      choices,
      json['bt_wake_enabled'] == true && gpio is int && choices.contains(gpio),
      gpio is int && choices.contains(gpio) ? gpio : choices.first,
      mac is String && validMac(mac.toUpperCase()) ? mac.toUpperCase() : '',
      mode: mode,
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
});
