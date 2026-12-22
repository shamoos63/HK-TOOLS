import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/hud_theme.dart';
import '../../../services/device/backup_insight.dart';
import '../../../domain/entities/ios_device.dart';
import '../../../services/whatsapp/wa_android.dart';
import '../../providers/device_providers.dart';
import '../../providers/whatsapp_android_providers.dart';
import '../../providers/whatsapp_providers.dart';
import '../../providers/whatsapp_transfer_providers.dart';
import '../../widgets/hud_widgets.dart';
import '../devices/backup_job_card.dart';
import '../devices/device_widgets.dart';
import '../../../core/l10n/l10n.dart';

/// Last step of the Android flow: write the chats onto a connected iPhone.
class WaTransferCard extends ConsumerStatefulWidget {
  const WaTransferCard({super.key});

  @override
  ConsumerState<WaTransferCard> createState() => _WaTransferCardState();
}

class _WaTransferCardState extends ConsumerState<WaTransferCard> {
  String? _udid;

  @override
  Widget build(BuildContext context) {
    final archive = ref.watch(waArchiveProvider).value;
    final android = ref.watch(waAndroidProvider);
    final mediaRoot = resolveAndroidMediaDir(
      mediaDir: android.mediaDir,
      dbPath: ref.watch(waInputsProvider).dbPath,
      workDir: ref.watch(waWorkDirProvider),
    );
    final flavor = android.flavor;
    final t = ref.watch(waTransferProvider);
    final job = ref.watch(backupJobProvider);
    final iphones = ref
        .watch(devicesProvider)
        .devices
        .where((d) => d.mode.isBooted && d.pairState == PairState.paired)
        .toList();
    final device =
        iphones.where((d) => d.udid == (_udid ?? t.udid)).firstOrNull ??
        iphones.firstOrNull;
    final app = flavor.label;

    Future<void> start() async {
      if (device == null || archive == null) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(trf('Move chats to {0}?', [device.displayName])),
          content: Text(
            trf(
              'The iPhone is backed up, the Android chats are added to its {0} data, and the backup is restored to it. Only {0}\'s data on the iPhone is replaced; photos, apps and settings aren\'t touched. The iPhone restarts at the end. Keep it unlocked and connected until it does.',
              [app],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(tr('Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(tr('Start')),
            ),
          ],
        ),
      );
      if (ok != true) return;
      await ref
          .read(waTransferProvider.notifier)
          .transfer(
            device,
            archive,
            business: flavor == WaFlavor.business,
            mediaRoot: mediaRoot,
          );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _BeforeYouStart(app: app),
        const SizedBox(height: 14),
        if (iphones.isEmpty)
          _Text(
            tr(
              'Connect an iPhone with a USB cable and tap "Trust" on it. Its name then appears here.',
            ),
          )
        else ...[
          Row(
            children: [
              Icon(Icons.phone_iphone_rounded, size: 16, color: HudColors.cyan),
              const SizedBox(width: 8),
              Text(
                tr('Move the chats to:'),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final d in iphones)
                HudChipTab(
                  label: d.displayName,
                  active: d.udid == device?.udid,
                  enabled: !t.running,
                  onTap: () => setState(() => _udid = d.udid),
                ),
            ],
          ),
          const SizedBox(height: 14),
          // Full-width, non-compact so the start button is easy to find.
          NeonButton(
            label: t.running
                ? tr('Transferring…')
                : device == null
                ? tr('Move to iPhone')
                : trf('Move to {0}', [device.displayName]),
            icon: Icons.swap_horiz_rounded,
            onPressed: t.running || device == null || archive == null
                ? null
                : start,
          ),
          if (archive == null && !t.running)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _Text(
                tr(
                  'Reading the chats… the button turns on when they\'re ready.',
                ),
              ),
            ),
          if (archive != null &&
              mediaRoot == null &&
              archive.messages.any((m) => m.isMedia))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _Text(
                tr(
                  'Photos and videos were not copied from the Android phone, so this move will include chat names and text only.',
                ),
              ),
            ),
        ],
        if (t.phase != WaTransferPhase.idle) ...[
          const SizedBox(height: 12),
          _Progress(state: t, job: job),
        ],
      ],
    );
  }
}

/// A clear, prominent checklist of what to do on the iPhone before moving the
/// chats onto it.
class _BeforeYouStart extends StatelessWidget {
  const _BeforeYouStart({required this.app});

  final String app;

  @override
  Widget build(BuildContext context) {
    final steps = [
      trf('Install {0} on the iPhone from the App Store.', [app]),
      trf(
        'Open {0} on the iPhone and register it with the same phone number, then send yourself one message.',
        [app],
      ),
      tr(
        'Turn off Find My on the iPhone: Settings → your name → Find My → Find My iPhone.',
      ),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: HudColors.cyan.withValues(alpha: 0.06),
        border: Border.all(color: HudColors.cyan.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline_rounded, size: 18, color: HudColors.cyan),
              const SizedBox(width: 8),
              Text(
                tr('Before you start'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final (i, s) in steps.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 22,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: HudColors.cyan.withValues(alpha: 0.16),
                    ),
                    child: Text(
                      '${i + 1}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: HudColors.cyan,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      s,
                      style: const TextStyle(fontSize: 13.5, height: 1.45),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            margin: const EdgeInsets.only(top: 2),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: HudColors.overlay.withValues(alpha: 0.05),
            ),
            child: Text(
              trf(
                'Only {0}\'s data on the iPhone is replaced — your photos, apps and other settings are not touched. The iPhone restarts at the end, so keep it unlocked and connected until it finishes.',
                [app],
              ),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.45,
                color: HudColors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.state, required this.job});

  final WaTransferState state;
  final JobState job;

  @override
  Widget build(BuildContext context) {
    final r = state.result;
    switch (state.phase) {
      case WaTransferPhase.idle:
        return const SizedBox.shrink();
      case WaTransferPhase.backingUp:
      case WaTransferPhase.writing:
      case WaTransferPhase.restoring:
        return _Steps(state: state, job: job);
      case WaTransferPhase.done:
        return Text(
          trf(
            'Done: {0} messages in {1} chats moved, with {2} photos, videos, voice notes and documents and {4} calls{3}. When the iPhone has restarted, open WhatsApp and confirm your number if asked. If the chats don\'t appear, back up WhatsApp to iCloud on the iPhone (Settings → Chats → Chat Backup), reinstall WhatsApp and choose Restore Chat History.',
            [
              r!.messagesAdded > 0 ? r.messagesAdded : r.messagesSkipped,
              r.chatsCreated + r.chatsMerged,
              r.mediaFiles.length,
              r.mediaMissing > 0
                  ? trf(
                      ' ({0} media files weren\'t on the Android phone and show as labels)',
                      [r.mediaMissing],
                    )
                  : '',
              r.callsAdded,
            ],
          ),
          style: TextStyle(color: HudColors.success, fontSize: 12, height: 1.4),
        );
      case WaTransferPhase.failed:
        return ReadableFailure(
          log: job.restore && job.status == JobStatus.failed
              ? job.log
              : const [],
          fallback: state.error ?? tr('The transfer failed.'),
        );
    }
  }
}

class _Steps extends StatelessWidget {
  const _Steps({required this.state, required this.job});

  final WaTransferState state;
  final JobState job;

  @override
  Widget build(BuildContext context) {
    final r = state.result;
    final restoring = state.phase == WaTransferPhase.restoring;
    final phase = BackupInsight.phase(job.log, restore: restoring);
    final steps = [
      tr('Back up the iPhone'),
      tr('Add the chats to the iPhone backup'),
      trf('Restore to the iPhone ({0} messages)', [r?.messagesAdded ?? 0]),
    ];
    final current = switch (state.phase) {
      WaTransferPhase.backingUp => 0,
      WaTransferPhase.writing => 1,
      _ => 2,
    };
    // The merge step runs in an isolate with no file-by-file progress; the
    // backup and restore steps report a real percentage from the device tool.
    final indeterminate = current == 1;
    final pct = ((job.progress ?? 0) * 100).floor();
    final detailTitle = indeterminate ? tr('Merging the chats') : phase.title;
    final detailText = indeterminate
        ? tr(
            'Writing the Android chats into the backup on this computer. This runs offline and usually takes under a minute.',
          )
        : phase.description;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          Row(
            children: [
              Icon(
                i < current
                    ? Icons.check_circle_rounded
                    : i == current
                    ? Icons.sync_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 16,
                color: i <= current ? HudColors.cyan : HudColors.textMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  steps[i],
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: i == current
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: i <= current
                        ? HudColors.textPrimary
                        : HudColors.textMuted,
                  ),
                ),
              ),
              if (i < current)
                Text(
                  tr('Done'),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: HudColors.success,
                  ),
                ),
            ],
          ),
          // The detailed progress for the step that is running right now.
          if (i == current)
            Padding(
              padding: const EdgeInsetsDirectional.only(
                start: 24,
                top: 8,
                bottom: 10,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              detailTitle,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              detailText,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.4,
                                color: HudColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        indeterminate
                            ? tr('Working…')
                            : job.progress == null
                            ? tr('Starting…')
                            : '$pct%',
                        style: HudTheme.telemetry(
                          size: indeterminate ? 13 : 22,
                          color: HudColors.textPrimary,
                        ).copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (indeterminate)
                    const LinearProgressIndicator(minHeight: 6)
                  else
                    GlowProgressBar(
                      value: job.progress ?? 0,
                      height: 8,
                      colors: [HudColors.cyan, HudColors.cyan],
                    ),
                ],
              ),
            )
          else
            const SizedBox(height: 7),
        ],
        Text(
          tr('Keep the iPhone unlocked and connected until this finishes.'),
          style: TextStyle(color: HudColors.warning, fontSize: 12),
        ),
      ],
    );
  }
}

class _Text extends StatelessWidget {
  const _Text(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(color: HudColors.textMuted, fontSize: 12, height: 1.4),
  );
}
