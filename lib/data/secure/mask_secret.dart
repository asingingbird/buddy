/// Returns null for a missing key; hides short keys and limits visible ends.
String? maskSecret(String? key) {
  if (key == null || key.isEmpty) return null;
  if (key.length < 8) return '••••';
  if (key.length < 16) return '••••${key.substring(key.length - 4)}';
  return '${key.substring(0, 4)}…${key.substring(key.length - 4)}';
}
