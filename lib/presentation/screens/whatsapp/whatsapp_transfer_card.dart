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
            mediaRoot: android.mediaDir,
          );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Text(
          trf(
            'Before you start, on the iPhone: install {0}, register it with the same phone number, and send one message. Turn off Find My (Settings → your name → Find My). Only the {1} chats change.',
            [app, app],
          ),
        ),
        const SizedBox(height: 8),
        if (iphones.isEmpty)
          _Text(tr('Connect and trust the iPhone to continue.'))
        else
          Row(
            children: [
              Icon(Icons.phone_iphone_rounded, size: 16, color: HudColors.cyan),
              const SizedBox(width: 6),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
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
              ),
              NeonButton(
                label: t.running ? tr('Transferring…') : tr('Move to iPhone'),
                icon: Icons.swap_horiz_rounded,
                compact: true,
                onPressed: t.running || device == null || archive == null
                    ? null
                    : start,
              ),
            ],
          ),
        if (t.phase != WaTransferPhase.idle) ...[
          const SizedBox(height: 10),
          _Progress(state: t, job: job),
        ],
      ],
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
              r!.messagesAdded,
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
    final phase = BackupInsight.phase(
      job.log,
      restore: state.phase == WaTransferPhase.restoring,
    );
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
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
                    ),
                  ),
                ),
              ],
            ),
          ),
        Text(
          current == 1
              ? tr(
                  'Writing the Android chats into the backup on this computer.',
                )
              : phase.description,
          style: TextStyle(fontSize: 12, color: HudColors.textMuted),
        ),
        const SizedBox(height: 6),
        if (current == 1)
          const LinearProgressIndicator(minHeight: 4)
        else
          GlowProgressBar(value: job.progress ?? 0, height: 6),
        const SizedBox(height: 6),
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
