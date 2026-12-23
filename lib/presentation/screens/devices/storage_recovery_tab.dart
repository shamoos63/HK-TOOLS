import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/hud_theme.dart';
import '../../../core/utils/byte_format.dart';
import '../../../domain/entities/ios_device.dart';
import '../../../services/catalog/catalog_index.dart';
import '../../../services/repository/repository_inventory.dart';
import '../../providers/catalog_providers.dart';
import '../../providers/device_providers.dart';
import '../../providers/repository_providers.dart';
import 'device_widgets.dart';
import 'restore_full_storage_card.dart';
import 'restore_progress.dart';

/// Firmware repair for an iPhone stuck in Recovery after a full-storage update.
class StorageRecoveryTab extends ConsumerStatefulWidget {
  const StorageRecoveryTab({super.key, required this.device});

  final ConnectedDevice? device;

  @override
  ConsumerState<StorageRecoveryTab> createState() => _StorageRecoveryTabState();
}

class _StorageRecoveryTabState extends ConsumerState<StorageRecoveryTab> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final restore = ref.watch(restoreProvider);
    if (restore.status != JobStatus.idle) {
      return RestoreProgressView(state: restore);
    }
    final device = widget.device;
    if (device == null) return const SizedBox.shrink();

    final type = device.productType ?? device.info?.productType;
    final index = ref.watch(catalogIndexProvider);
    final inv = ref.watch(inventoryProvider);
    final releases = type == null ? const [] : index.groupsForDevice(type);
    final candidates = <PhysicalFile>[
      if (type != null)
        for (final file in inv.files)
          if (file.deviceIdentifiers.contains(type) &&
              file.integrity != Integrity.unreadable)
            file,
    ]..sort((a, b) => CatalogIndex.compareVersions(b.version, a.version));
    final selected =
        candidates.where((f) => f.primary.path == _selected).firstOrNull ??
        candidates.where((f) {
          return releases
                  .where((g) => g.release.buildId == f.buildId)
                  .firstOrNull
                  ?.release
                  .signed ==
              true;
        }).firstOrNull;
    final signed = selected == null
        ? null
        : releases
              .where((g) => g.release.buildId == selected.buildId)
              .firstOrNull
              ?.release
              .signed;
    final current = device.info?.productVersion;
    final downgrade =
        selected != null &&
        current != null &&
        CatalogIndex.compareVersions(selected.version, current) < 0;

    return ListView(
      children: [
        DeviceCard(
          title: tr('Storage'),
          icon: Icons.sd_storage_rounded,
          child: Text(
            tr(
              'Use this chip when an update stopped because the iPhone did not have enough free space. Pick the signed firmware, then recover without erasing.',
            ),
            style: TextStyle(color: HudColors.textMuted, fontSize: 12.5),
          ),
        ),
        const SizedBox(height: 14),
        DeviceCard(
          title: trf('Firmware for {0}', [device.displayName]),
          icon: Icons.system_update_alt_rounded,
          child: type == null
              ? Text(
                  tr('The device model could not be identified.'),
                  style: TextStyle(color: HudColors.warning),
                )
              : candidates.isEmpty
              ? Text(
                  tr(
                    'No matching firmware is in the repository. Download a signed IPSW on the Firmware tab first.',
                  ),
                  style: TextStyle(color: HudColors.textMuted, fontSize: 12.5),
                )
              : Column(
                  children: [
                    for (final file in candidates)
                      _FirmwareChoice(
                        file: file,
                        selected: file.primary.path == selected?.primary.path,
                        onTap: () =>
                            setState(() => _selected = file.primary.path),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 14),
        FullStorageRecoveryCard(
          device: device,
          ipswPath: selected?.primary.path,
          ipswVersion: selected?.version,
          signed: signed,
          downgrade: downgrade,
        ),
      ],
    );
  }
}

class _FirmwareChoice extends StatelessWidget {
  const _FirmwareChoice({
    required this.file,
    required this.selected,
    required this.onTap,
  });

  final PhysicalFile file;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            color: selected ? HudColors.cyan.withValues(alpha: 0.08) : null,
            border: Border.all(
              color: selected
                  ? HudColors.cyan.withValues(alpha: 0.45)
                  : HudColors.overlay.withValues(alpha: 0.06),
            ),
          ),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 18,
                color: selected ? HudColors.cyan : HudColors.textMuted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${file.version} (${file.buildId})',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              Text(
                formatBytes(file.size, decimals: 1),
                style: TextStyle(color: HudColors.textMuted, fontSize: 12),
              ),
              const SizedBox(width: 8),
              Text(
                p.basename(file.primary.path),
                style: TextStyle(color: HudColors.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
