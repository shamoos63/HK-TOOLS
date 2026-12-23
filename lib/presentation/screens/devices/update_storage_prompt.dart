import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/utils/byte_format.dart';
import '../../../domain/entities/ios_device.dart';
import '../../../services/restore/update_storage.dart';
import '../../providers/device_providers.dart';
import 'device_widgets.dart';

/// Reads the iPhone's free space before an update.
///
/// Returns `true` when the update may start. Under 18 GB, or when the space
/// cannot be read, the user can still continue on their own responsibility.
Future<bool> confirmUpdateStorage(
  BuildContext context,
  WidgetRef ref,
  ConnectedDevice device,
) async {
  int? free;
  try {
    free = (await ref.read(deviceServiceProvider).storage(device))
        ?.availableData;
  } on Object {
    free = null;
  }
  if (UpdateStorage.enough(free)) return true;
  if (!context.mounted) return false;
  final unread = free == null;
  return confirmDialog(
    context,
    title: unread
        ? tr('Storage could not be checked')
        : tr('Storage is not enough'),
    message: unread
        ? tr(
            'HK Tools could not read free space on this iPhone. An update needs at least 18 GB free. Continue only if you know the phone has that space. You continue at your own responsibility.',
          )
        : trf(
            'This iPhone has {0} free. An update needs at least 18 GB free. You can continue, and you do so at your own responsibility. The update may fail and leave the iPhone in Recovery.',
            [formatBytes(free, decimals: 1)],
          ),
    confirmLabel: tr('Continue anyway'),
    danger: true,
  );
}
