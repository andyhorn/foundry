/// Pure in-process single-line text editing helper used by TUI input handlers.
abstract final class LineEditor {
  /// Applies [key] (and its printable [text]) to [buffer].
  ///
  /// Returns the updated buffer if the key was handled as text editing
  /// (`backspace`, `space`, printable non-modifier text, word deletion via
  /// `ctrl`/`super`/`meta`/`cmd` + `backspace` or `ctrl+w`, and whole-line
  /// deletion via `ctrl+u`), or `null` otherwise so callers can fall through
  /// to other key bindings. Word and line deletion return a non-null string
  /// even on an empty buffer, so callers never fall through for those keys.
  static String? applyKey(
    String buffer, {
    required String key,
    required String text,
  }) {
    final normalized = key.toLowerCase();
    if (normalized == 'backspace') {
      final runes = buffer.runes.toList();
      if (runes.isEmpty) return buffer;
      return String.fromCharCodes(runes.sublist(0, runes.length - 1));
    }
    if (normalized == 'space') {
      return '$buffer ';
    }
    if (normalized == 'ctrl+backspace' ||
        normalized == 'super+backspace' ||
        normalized == 'meta+backspace' ||
        normalized == 'cmd+backspace' ||
        normalized == 'ctrl+w') {
      return _deleteWord(buffer);
    }
    if (normalized == 'ctrl+u') {
      return '';
    }
    if (text.isNotEmpty &&
        !normalized.startsWith('ctrl+') &&
        !normalized.startsWith('alt+') &&
        !normalized.startsWith('super+') &&
        !normalized.startsWith('meta+') &&
        !normalized.startsWith('cmd+')) {
      return '$buffer$text';
    }
    return null;
  }

  /// Deletes the trailing word from [buffer]: first any trailing space
  /// characters, then the preceding contiguous non-space run, preserving
  /// the separator space before the word. Operates on runes so surrogate
  /// pairs (e.g. emoji) are not split.
  static String _deleteWord(String buffer) {
    final runes = buffer.runes.toList();
    var end = runes.length;
    while (end > 0 && runes[end - 1] == 0x20) {
      end--;
    }
    while (end > 0 && runes[end - 1] != 0x20) {
      end--;
    }
    return String.fromCharCodes(runes.sublist(0, end));
  }
}
