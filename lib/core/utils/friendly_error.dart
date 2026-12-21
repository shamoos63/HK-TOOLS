import 'dart:io';

import '../l10n/l10n.dart';

/// Turns Dart / OS exceptions into a sentence the user can act on.
String friendlyError(Object error) {
  if (error is PathNotFoundException) {
    return tr(
      'A file could not be copied because the name or path is not valid on this computer. Try the transfer again; if it keeps failing, free some disk space and reconnect the phone.',
    );
  }
  if (error is FileSystemException) {
    final os = error.osError?.message;
    if (os != null && os.toLowerCase().contains('space')) {
      return tr(
        'There is not enough free space on this computer to finish. Free some space and try again.',
      );
    }
    return trf('A file operation failed: {0}', [error.message]);
  }
  final text = '$error'.trim();
  return text.isEmpty ? tr('unknown error') : text;
}
