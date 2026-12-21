import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/folder_size.dart';

/// Size of a backup folder on disk. Computed off the UI isolate.
final backupSizeProvider = FutureProvider.autoDispose.family<int, String>(
  (ref, directory) => folderSize(directory),
);
