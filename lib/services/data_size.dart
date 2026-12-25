/// [bytes] as a person reads it: 512 MB, 3.7 GB.
String dataSize(int bytes) {
  const units = ['bytes', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  // 999.5 MB would show as 1000 MB
  while (unit < units.length - 1 && value >= (unit == 0 ? 1024 : 999.5)) {
    value /= 1024;
    unit++;
  }
  final digits = unit == 0 || value >= 99.95 ? 0 : 1;
  final text = value.toStringAsFixed(digits);
  return '${text.endsWith('.0') ? text.substring(0, text.length - 2) : text} '
      '${units[unit]}';
}
