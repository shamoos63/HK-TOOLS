import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/branding.dart';
import '../../core/l10n/l10n.dart';
import '../../core/theme/hud_theme.dart';
import '../../services/update/app_update_service.dart';
import '../providers/app_update_provider.dart';
import '../widgets/hud_widgets.dart';

/// Shown when the Windows release on GitHub is newer than this copy.
class UpdateBanner extends ConsumerWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdateProvider);
    if (!update.visible) return const SizedBox.shrink();
    final version = update.release!.version;
    final downloading = update.phase == AppUpdatePhase.downloading;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: GlassPanel(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        child: Row(
          children: [
            Icon(
              Icons.system_update_alt_rounded,
              size: 18,
              color: HudColors.cyan,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                update.phase == AppUpdatePhase.failed
                    ? trf('The update could not be installed ({0}).', [
                        update.error ?? '',
                      ])
                    : downloading
                    ? trf('Downloading HK Tools {0}… {1}%', [
                        version,
                        ((update.progress ?? 0) * 100).round(),
                      ])
                    : trf('HK Tools {0} is ready to install.', [version]),
                style: TextStyle(fontSize: 13, color: HudColors.textPrimary),
              ),
            ),
            if (!downloading) ...[
              TextButton(
                onPressed: () => ref.read(appUpdateProvider.notifier).dismiss(),
                child: Text(tr('Later')),
              ),
              const SizedBox(width: 4),
              if (Platform.isWindows)
                NeonButton(
                  label: tr('Update now'),
                  icon: Icons.download_rounded,
                  compact: true,
                  onPressed: () =>
                      ref.read(appUpdateProvider.notifier).install(),
                )
              else
                NeonButton(
                  label: tr('View release'),
                  icon: Icons.open_in_new_rounded,
                  compact: true,
                  onPressed: () => Branding.open(appReleasesPage),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
