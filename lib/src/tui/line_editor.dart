/// Pure in-process single-line text editing helper used by TUI input handlers.
abstract final class LineEditor {
  /// Applies [key] (and its printable [text]) to [buffer].
  ///
  /// Returns the updated buffer if the key was handled as text editing
  /// (`backspace`, `space`, or printable non-modifier text), or `null`
  /// otherwise so callers can fall through to other key bindings.
  static String? applyKey(
    String buffer, {
    required String key,
    required String text,
  }) {
    if (key == 'backspace') {
      return buffer.isEmpty ? buffer : buffer.substring(0, buffer.length - 1);
    }
    if (key == 'space') {
      return '$buffer ';
    }
    if (text.isNotEmpty &&
        !key.startsWith('ctrl+') &&
        !key.startsWith('alt+')) {
      return '$buffer$text';
    }
    return null;
  }
}
