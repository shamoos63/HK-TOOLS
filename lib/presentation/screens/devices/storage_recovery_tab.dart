import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/hud_theme.dart';
import '../../../domain/entities/ios_device.dart';
import '../../../services/catalog/catalog_index.dart';
import '../../../services/repository/ipsw_manifest_reader.dart';
import '../../../services/repository/repository_inventory.dart';
import '../../providers/catalog_providers.dart';
import '../../providers/device_providers.dart';
import '../../providers/repository_providers.dart';
import '../../widgets/hud_widgets.dart';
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
  _PickedFirmware? _picked;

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
    final picked = _picked;
    final selectedFile =
        candidates.where((f) => f.primary.path == _selected).firstOrNull ??
        candidates.where((f) {
          return releases
                  .where((g) => g.release.buildId == f.buildId)
                  .firstOrNull
                  ?.release
                  .signed ==
              true;
        }).firstOrNull;
    final selectedPath = picked?.path ?? selectedFile?.primary.path;
    final selectedVersion = picked?.version ?? selectedFile?.version;
    final selectedBuild = picked?.build ?? selectedFile?.buildId;
    final signed = selectedBuild == null
        ? null
        : picked?.signed ??
              releases
                  .where((g) => g.release.buildId == selectedBuild)
                  .firstOrNull
                  ?.release
                  .signed;
    final current = device.info?.productVersion;
    final downgrade =
        selectedVersion != null &&
        current != null &&
        CatalogIndex.compareVersions(selectedVersion, current) < 0;

    return ListView(
      children: [
        DeviceCard(
          title: tr('Fix Storage Issue'),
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
          trailing: NeonButton(
            label: tr('Pick firmware'),
            icon: Icons.folder_open_rounded,
            variant: NeonVariant.ghost,
            compact: true,
            onPressed: _pickFirmware,
          ),
          child: type == null
              ? Text(
                  tr('The device model could not be identified.'),
                  style: TextStyle(color: HudColors.warning),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (picked != null)
                      _FirmwareChoice(
                        title: '${picked.version} (${picked.build})',
                        detail: p.basename(picked.path),
                        selected: true,
                        onTap: () {},
                      ),
                    if (candidates.isEmpty && picked == null)
                      Text(
                        tr(
                          'No matching firmware is in the repository. Pick a signed IPSW, or download one on the Firmware tab first.',
                        ),
                        style: TextStyle(
                          color: HudColors.textMuted,
                          fontSize: 12.5,
                        ),
                      ),
                    for (final file in candidates)
                      _FirmwareChoice(
                        title: '${file.version} (${file.buildId})',
                        detail: p.basename(file.primary.path),
                        selected:
                            picked == null &&
                            file.primary.path == selectedFile?.primary.path,
                        onTap: () => setState(() {
                          _picked = null;
                          _selected = file.primary.path;
                        }),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 14),
        FullStorageRecoveryCard(
          device: device,
          ipswPath: selectedPath,
          ipswVersion: selectedVersion,
          signed: signed,
          downgrade: downgrade,
        ),
      ],
    );
  }

  Future<void> _pickFirmware() async {
    final file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(label: tr('Firmware'), extensions: ['ipsw']),
      ],
    );
    if (file == null || !mounted) return;
    try {
      final manifest = await IpswManifestReader.readFile(file.path);
      final device = widget.device;
      final type = device?.productType ?? device?.info?.productType;
      if (type != null && !manifest.supportedProductTypes.contains(type)) {
        throw Exception(
          trf('This IPSW is for {0}{1}, not {2}.', [
            manifest.supportedProductTypes.take(4).join(', '),
            manifest.supportedProductTypes.length > 4 ? '…' : '',
            type,
          ]),
        );
      }
      final releases = type == null
          ? const []
          : ref.read(catalogIndexProvider).groupsForDevice(type);
      setState(() {
        _picked = _PickedFirmware(
          path: file.path,
          version: manifest.productVersion,
          build: manifest.buildVersion,
          signed: releases
              .where((g) => g.release.buildId == manifest.buildVersion)
              .firstOrNull
              ?.release
              .signed,
        );
        _selected = file.path;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$e'),
          backgroundColor: HudColors.danger.withValues(alpha: 0.9),
        ),
      );
    }
  }
}

class _PickedFirmware {
  const _PickedFirmware({
    required this.path,
    required this.version,
    required this.build,
    required this.signed,
  });

  final String path;
  final String version;
  final String build;
  final bool? signed;
}

class _FirmwareChoice extends StatelessWidget {
  const _FirmwareChoice({
    required this.title,
    required this.detail,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String detail;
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
                child: Text(title, style: const TextStyle(fontSize: 13)),
              ),
              Text(
                detail,
                style: TextStyle(color: HudColors.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
