import 'dart:io';
import 'dart:isolate';

/// Bytes used by every file under [path]. Missing folders count as 0.
Future<int> folderSize(String path) => Isolate.run(() => folderSizeSync(path));

int folderSizeSync(String path) {
  final dir = Directory(path);
  if (!dir.existsSync()) return 0;
  var total = 0;
  try {
    for (final e in dir.listSync(recursive: true, followLinks: false)) {
      if (e is File) {
        try {
          total += e.lengthSync();
        } on FileSystemException {
          // Skip unreadable files; a partial size is still useful.
        }
      }
    }
  } on FileSystemException {
    // Unreadable folder.
  }
  return total;
}
