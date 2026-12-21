import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/hud_theme.dart';
import '../../../core/utils/byte_format.dart';
import '../../../domain/entities/ios_device.dart';
import '../../../services/device/backup_insight.dart';
import '../../../services/device/contacts_service.dart';
import '../../providers/backup_size_providers.dart';
import '../../providers/device_providers.dart';

import '../../providers/whatsapp_backup_providers.dart';
import '../../providers/whatsapp_ios_backup.dart';
import '../../providers/whatsapp_providers.dart';
import '../../widgets/hud_widgets.dart';
import '../devices/backup_job_card.dart';
import '../devices/device_widgets.dart';
import 'whatsapp_android_restore_steps.dart';

/// WhatsApp from an iPhone backup: the connected iPhone (back it up now), or
/// any existing backup made by HK Tools, Finder / iTunes or 3uTools. The
/// chats can be read on this computer and restored to a connected iPhone.
class WaBackupSource extends ConsumerWidget {
  const WaBackupSource({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final iphones = ref
        .watch(devicesProvider)
        .devices
        .where((d) => d.mode.isBooted && d.pairState == PairState.paired)
        .toList();
    final device = iphones.firstOrNull;
    final job = ref.watch(backupJobProvider);
    final backingUp = job.status == JobStatus.running;
    final backups = ref.watch(waAllBackupsProvider);
    final selected = ref.watch(waBackupDirProvider);

    /// Only WhatsApp (or WhatsApp Business) is saved, like Dr.Fone does.
    Future<void> backup(bool business) async {
      if (device == null) return;
      try {
        final dir = await backUpWhatsAppOnly(
          job: ref.read(backupJobProvider.notifier),
          jobState: () => ref.read(backupJobProvider),
          tools: ref.read(deviceToolchainProvider),
          service: ref.read(deviceServiceProvider),
          device: device,
          backupsRoot: p.join(ref.read(deviceDataDirProvider), 'Backups'),
          business: business,
        );
        ref.read(waBackupDirProvider.notifier).set(dir);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(SnackBar(content: Text('$e')));
        }
      }
      ref.invalidate(waAllBackupsProvider);
    }

    Future<void> chooseFolder() async {
      final dir = await getDirectoryPath(
        confirmButtonText: tr('Use this backup'),
      );
      if (dir == null) return;
      final found = BackupContacts.findBackups(dir, origin: 'Folder');
      if (found.isEmpty) {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              content: Text(
                tr(
                  'No iPhone backup in that folder. Pick the folder that contains Info.plist and Manifest.db, or the folder above it.',
                ),
              ),
            ),
          );
        }
        return;
      }
      final roots = ref.read(waExtraBackupRootsProvider);
      if (!roots.contains(dir)) {
        ref.read(waExtraBackupRootsProvider.notifier).set([...roots, dir]);
      }
      ref.read(waBackupDirProvider.notifier).set(found.first.directory);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlassPanel(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.phone_iphone_rounded,
                    size: 20,
                    color: device == null
                        ? HudColors.textMuted
                        : HudColors.cyan,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      device == null
                          ? tr(
                              'No iPhone connected. You can still open an existing backup.',
                            )
                          : device.displayName,
                      style: TextStyle(
                        fontSize: device == null ? 13 : 15,
                        fontWeight: device == null
                            ? FontWeight.w500
                            : FontWeight.w700,
                        color: device == null
                            ? HudColors.textMuted
                            : HudColors.textPrimary,
                      ),
                    ),
                  ),
                  if (device != null)
                    NeonButton(
                      label: backingUp
                          ? tr('Backing up…')
                          : tr('Back up WhatsApp'),
                      icon: Icons.backup_rounded,
                      variant: NeonVariant.ghost,
                      compact: true,
                      onPressed: backingUp ? null : () => backup(false),
                    ),
                  if (device != null && !backingUp) ...[
                    const SizedBox(width: 8),
                    NeonButton(
                      label: tr('Back up WhatsApp Business'),
                      icon: Icons.business_center_rounded,
                      variant: NeonVariant.ghost,
                      compact: true,
                      onPressed: () => backup(true),
                    ),
                  ],
                  const SizedBox(width: 8),
                  NeonButton(
                    label: tr('Choose backup folder…'),
                    icon: Icons.folder_open_rounded,
                    variant: NeonVariant.ghost,
                    compact: true,
                    onPressed: chooseFolder,
                  ),
                  HudIconButton(
                    icon: Icons.refresh_rounded,
                    tooltip: tr('Look for backups again'),
                    onPressed: () => ref.invalidate(waAllBackupsProvider),
                  ),
                ],
              ),
              if (job.status != JobStatus.idle && !job.restore) ...[
                const SizedBox(height: 12),
                BackupJobCard(job: job),
              ],
              const SizedBox(height: 12),
              Text(
                tr(
                  'Backups with WhatsApp on this computer (HK Tools, Finder / iTunes, 3uTools):',
                ),
                style: TextStyle(fontSize: 12.5, color: HudColors.textMuted),
              ),
              const SizedBox(height: 8),
              backups.when(
                loading: () => const LinearProgressIndicator(minHeight: 2),
                error: (e, _) => DeviceError(e),
                data: (list) => list.isEmpty
                    ? Text(
                        tr(
                          'No backup with WhatsApp found. Press "Back up WhatsApp" (only WhatsApp is saved, but the iPhone still sends everything, so it can take a while), or "Choose backup folder…" for an iTunes or 3uTools backup saved somewhere else. Backups must not be encrypted.',
                        ),
                        style: TextStyle(
                          color: HudColors.textMuted,
                          fontSize: 13,
                        ),
                      )
                    : ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 180),
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              for (final s in list)
                                _BackupRow(
                                  source: s,
                                  selected: s.directory == selected,
                                  onTap: s.encrypted
                                      ? null
                                      : () => ref
                                            .read(waBackupDirProvider.notifier)
                                            .set(s.directory),
                                  onDelete: backingUp
                                      ? null
                                      : () => _deleteBackup(context, ref, s),
                                ),
                            ],
                          ),
                        ),
                      ),
              ),
              if (selected != null) ...[
                const SizedBox(height: 14),
                _RestoreCard(backupDir: selected, iphones: iphones),
              ],
            ],
          ),
        ),
        if (selected != null) ...[
          const SizedBox(height: 14),
          GlassPanel(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('Move to Android'),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  tr(
                    'This is a separate step from restoring to an iPhone. The chats from the backup above are converted and put on an Android phone.',
                  ),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: HudColors.textMuted,
                  ),
                ),
                const SizedBox(height: 14),
                WaAndroidRestoreSteps(backupDir: selected),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

Future<void> _deleteBackup(
  BuildContext context,
  WidgetRef ref,
  ContactsSource source,
) async {
  final size = await ref.read(backupSizeProvider(source.directory).future);
  if (!context.mounted) return;
  final name = source.deviceName ?? p.basename(source.directory);
  final ok = await confirmDialog(
    context,
    title: trf('Delete the backup of {0}?', [name]),
    message: trf(
      '{0} at {1} will be permanently deleted from this computer. The device itself is not affected.',
      [formatBytes(size, decimals: 1), source.directory],
    ),
    confirmLabel: tr('Delete backup'),
    danger: true,
    typeToConfirm: 'DELETE',
  );
  if (!ok || !context.mounted) return;
  try {
    final dir = Directory(source.directory);
    await dir.delete(recursive: true);
    final parent = dir.parent;
    final root = p.join(ref.read(deviceDataDirProvider), 'Backups');
    if (p.normalize(parent.path) != p.normalize(root) &&
        parent.existsSync() &&
        parent.listSync().isEmpty) {
      await parent.delete();
    }
    if (ref.read(waBackupDirProvider) == source.directory) {
      ref.read(waBackupDirProvider.notifier).set(null);
    }
    ref.invalidate(waAllBackupsProvider);
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(trf('Backup of {0} deleted', [name]))),
      );
    }
  } on Object catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('$e')));
    }
  }
}

class _BackupRow extends ConsumerWidget {
  const _BackupRow({
    required this.source,
    required this.selected,
    required this.onTap,
    this.onDelete,
  });

  final ContactsSource source;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = source;
    final origin = tr(s.origin);
    final size = ref.watch(backupSizeProvider(s.directory)).value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: selected
                ? HudColors.cyan.withValues(alpha: 0.14)
                : HudColors.overlay.withValues(alpha: 0.04),
            border: Border.all(
              color: selected
                  ? HudColors.cyan.withValues(alpha: 0.5)
                  : Colors.transparent,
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.deviceName ?? p.basename(s.directory),
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      [
                        if (s.date != null) _fmt(s.date!),
                        ?s.productType,
                        if (size != null) formatBytes(size, decimals: 1),
                      ].join('  ·  '),
                      style: TextStyle(
                        fontSize: 12,
                        color: HudColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (s.encrypted)
                HudPill(
                  tr('Encrypted: can\'t be read'),
                  color: HudColors.warning,
                  icon: Icons.lock_rounded,
                ),
              const SizedBox(width: 6),
              HudPill(origin, color: HudColors.textMuted),
              HudIconButton(
                icon: Icons.folder_rounded,
                tooltip: tr('Show in folder'),
                onPressed: () => revealPath(s.directory),
              ),
              HudIconButton(
                icon: Icons.delete_outline_rounded,
                tooltip: tr('Delete this backup'),
                color: HudColors.danger,
                onPressed: onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _fmt(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }
}

/// Restore the selected backup's WhatsApp to a connected iPhone.
class _RestoreCard extends ConsumerStatefulWidget {
  const _RestoreCard({required this.backupDir, required this.iphones});

  final String backupDir;
  final List<ConnectedDevice> iphones;

  @override
  ConsumerState<_RestoreCard> createState() => _RestoreCardState();
}

class _RestoreCardState extends ConsumerState<_RestoreCard> {
  String? _udid;
  bool _business = false;

  @override
  Widget build(BuildContext context) {
    final restore = ref.watch(waBackupRestoreProvider);
    final job = ref.watch(backupJobProvider);
    final flavors =
        ref.watch(waBackupFlavorsProvider(widget.backupDir)).value ??
        const <bool>[];
    final iphones = widget.iphones;
    final device =
        iphones.where((d) => d.udid == _udid).firstOrNull ??
        iphones.firstOrNull;
    final business = flavors.contains(_business)
        ? _business
        : (flavors.firstOrNull ?? false);
    final app = business ? tr('WhatsApp Business') : tr('WhatsApp');

    Future<void> start() async {
      if (device == null) return;
      final ok = await confirmDialog(
        context,
        title: trf('Restore {0} to {1}?', [app, device.displayName]),
        message: trf(
          '{0} on {1} is replaced with the chats, media and account from this backup. Only {0} changes: photos, apps and settings stay as they are. The iPhone restarts at the end. Keep it unlocked and connected until it does.',
          [app, device.displayName],
        ),
        confirmLabel: tr('Restore'),
      );
      if (!ok) return;
      await ref
          .read(waBackupRestoreProvider.notifier)
          .restore(device, widget.backupDir, business: business);
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: HudColors.overlay.withValues(alpha: 0.04),
        border: Border.all(color: HudColors.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.settings_backup_restore_rounded,
                size: 20,
                color: HudColors.success,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr('Restore WhatsApp from this backup to an iPhone'),
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (flavors.length > 1)
                for (final b in const [false, true])
                  HudChipTab(
                    label: b ? tr('WhatsApp Business') : tr('WhatsApp'),
                    active: business == b,
                    enabled: !restore.running,
                    onTap: () => setState(() => _business = b),
                  ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            tr(
              'Install WhatsApp on the iPhone first (don\'t register it yet) and turn off Find My. The chats, photos, voice notes and the account come from the backup.',
            ),
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: HudColors.textMuted,
            ),
          ),
          if (device != null &&
              ref.watch(findMyProvider(device.id)).value == true) ...[
            const SizedBox(height: 8),
            Text(
              tr(
                'Find My is on. Turn it off before restoring: Settings → your name → Find My → Find My iPhone.',
              ),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: HudColors.warning,
              ),
            ),
          ],
          const SizedBox(height: 10),
          if (iphones.isEmpty)
            Text(
              tr('Connect and trust the iPhone to restore to.'),
              style: TextStyle(fontSize: 13, color: HudColors.warning),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final d in iphones)
                  HudChipTab(
                    label: d.displayName,
                    active: d.udid == device?.udid,
                    enabled: !restore.running,
                    onTap: () => setState(() => _udid = d.udid),
                  ),
                NeonButton(
                  label: restore.running
                      ? tr('Restoring…')
                      : trf('Restore to {0}', [device!.displayName]),
                  icon: Icons.restore_rounded,
                  onPressed: restore.running ? null : start,
                ),
              ],
            ),
          if (restore.running) ...[
            const SizedBox(height: 10),
            _RestoreProgress(app: app, restore: restore, job: job),
          ],
          if (restore.phase == WaRestorePhase.done) ...[
            const SizedBox(height: 10),
            Text(
              trf(
                'Done. When the iPhone has restarted, open {0} and confirm your phone number. The chats from the backup are there.',
                [app],
              ),
              style: TextStyle(fontSize: 12.5, color: HudColors.success),
            ),
          ],
          if (restore.phase == WaRestorePhase.failed) ...[
            const SizedBox(height: 10),
            ReadableFailure(
              log: job.restore && job.status == JobStatus.failed
                  ? job.log
                  : const [],
              fallback: restore.error ?? tr('The restore failed.'),
            ),
          ],
        ],
      ),
    );
  }
}

class _RestoreProgress extends StatelessWidget {
  const _RestoreProgress({
    required this.app,
    required this.restore,
    required this.job,
  });

  final String app;
  final WaRestoreState restore;
  final JobState job;

  @override
  Widget build(BuildContext context) {
    final preparing = restore.phase == WaRestorePhase.preparing;
    final phase = BackupInsight.phase(job.log, restore: true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                preparing
                    ? trf('1/2 Taking {0} out of the backup…', [app])
                    : trf('2/2 {0}', [phase.title]),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (!preparing)
              Text(
                job.progress == null
                    ? tr('Starting…')
                    : '${(job.progress! * 100).floor()}%',
                style: HudTheme.telemetry(
                  size: 14,
                  color: HudColors.textPrimary,
                ).copyWith(fontWeight: FontWeight.w700),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          preparing
              ? tr('Building a WhatsApp-only copy of this backup.')
              : phase.description,
          style: TextStyle(fontSize: 12.5, color: HudColors.textMuted),
        ),
        const SizedBox(height: 6),
        preparing
            ? const LinearProgressIndicator(minHeight: 4)
            : GlowProgressBar(value: job.progress ?? 0, height: 6),
        const SizedBox(height: 6),
        Text(
          tr('Keep the iPhone unlocked and connected until this finishes.'),
          style: TextStyle(color: HudColors.warning, fontSize: 12.5),
        ),
      ],
    );
  }
}
