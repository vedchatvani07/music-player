import 'package:flutter/services.dart';

/// Strips leading spaces and `@` symbols while enforcing a capitalized first character.
String formatUsername(String raw) {
  final stripped = raw.trim().replaceFirst(RegExp(r'^@+'), '').trim();
  if (stripped.isEmpty) return '';
  return stripped[0].toUpperCase() + stripped.substring(1);
}

/// Live-typing normalizer that strips leading whitespace/`@` and capitalizes index 0
/// without clipping trailing spaces while editing.
String formatUsernameLive(String raw) {
  final stripped = raw.replaceFirst(RegExp(r'^\s+'), '').replaceFirst(RegExp(r'^@+'), '');
  if (stripped.isEmpty) return '';
  return stripped[0].toUpperCase() + stripped.substring(1);
}

/// TextInputFormatter enforcing an uppercase first character as the user types.
class UsernameFirstCapFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final formatted = formatUsernameLive(newValue.text);
    if (formatted == newValue.text) {
      return newValue;
    }
    final offset = formatted.length < newValue.selection.baseOffset
        ? formatted.length
        : newValue.selection.baseOffset.clamp(0, formatted.length);
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: offset),
    );
  }
}
