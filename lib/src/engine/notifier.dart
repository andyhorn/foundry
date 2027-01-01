import 'dart:io';

import '../config/foundry_config.dart';

/// Delivers OS desktop notifications and/or terminal bells when an agent
/// message arrives while the Issue/Run Agent Chat pane is not visible.
class Notifier {
  Notifier({
    this.config = const NotificationConfig(),
    this.runProcess,
    this.writeBell,
  });

  final NotificationConfig config;
  final Future<void> Function(String executable, List<String> args)? runProcess;
  final void Function()? writeBell;

  /// Sends a notification with [title] and [body] according to [config].
  Future<void> notify({
    required String title,
    required String body,
  }) async {
    if (config.bellEnabled) {
      if (writeBell != null) {
        writeBell!();
      } else {
        stdout.write('\x07');
      }
    }
    if (config.osEnabled) {
      await _sendOsNotification(title: title, body: body);
    }
  }

  Future<void> _sendOsNotification({
    required String title,
    required String body,
  }) async {
    final safeTitle = _escapeAppleScript(title);
    final safeBody = _escapeAppleScript(body);
    try {
      if (runProcess != null) {
        await runProcess!(
          'osascript',
          ['-e', 'display notification "$safeBody" with title "$safeTitle"'],
        );
        return;
      }
      if (!Platform.isMacOS) return;
      await Process.run(
        'osascript',
        ['-e', 'display notification "$safeBody" with title "$safeTitle"'],
      );
    } catch (_) {
      // Best-effort only; never fail a run because notification delivery failed.
    }
  }

  static String _escapeAppleScript(String value) => value
      .replaceAll('\\', '\\\\')
      .replaceAll('"', '\\"')
      .replaceAll('\n', ' ')
      .replaceAll('\r', ' ');
}
