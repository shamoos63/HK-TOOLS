import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/hud_theme.dart';
import '../../../services/device/backup_insight.dart';
import '../../providers/device_providers.dart';
import '../../widgets/hud_widgets.dart';
import 'device_widgets.dart';

/// Overall backup / restore progress, the current step in plain words, and
/// a readable failure card. The raw tool log sits behind a toggle.
class BackupJobCard extends StatefulWidget {
  const BackupJobCard({super.key, required this.job, this.onCancel});

  final JobState job;
  final VoidCallback? onCancel;

  @override
  State<BackupJobCard> createState() => _BackupJobCardState();
}

class _BackupJobCardState extends State<BackupJobCard> {
  bool _showLog = false;

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    final restore = job.restore;
    final phase = BackupInsight.phase(job.log, restore: restore);
    final failure = job.status == JobStatus.failed
        ? BackupInsight.explain(job.log, restore: restore)
        : null;
    final color = switch (job.status) {
      JobStatus.succeeded => HudColors.success,
      JobStatus.failed => HudColors.danger,
      _ => HudColors.cyan,
    };
    final pct = ((job.progress ?? 0) * 100).floor();
    final (title, subtitle) = switch (job.status) {
      JobStatus.succeeded => (
        restore ? tr('Restore complete') : tr('Backup complete'),
        restore
            ? tr(
                'The iPhone is restarting. Keep it connected until it comes back.',
              )
            : tr('The backup is saved on this computer.'),
      ),
      JobStatus.failed => (failure!.title, failure.message),
      _ => (phase.title, phase.description),
    };

    return DeviceCard(
      title: job.title,
      icon: switch (job.status) {
        JobStatus.succeeded => Icons.check_circle_rounded,
        JobStatus.failed => Icons.error_rounded,
        _ => Icons.sync_rounded,
      },
      trailing: widget.onCancel == null
          ? HudPill(
              job.status == JobStatus.succeeded
                  ? tr('Completed')
                  : tr('Failed'),
              color: color,
            )
          : NeonButton(
              label: tr('Cancel'),
              variant: NeonVariant.danger,
              compact: true,
              onPressed: widget.onCancel,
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
                      title,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: HudColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (job.status == JobStatus.running)
                Text(
                  job.progress == null ? tr('Starting…') : '$pct%',
                  style: HudTheme.telemetry(
                    size: 28,
                    color: HudColors.textPrimary,
                  ).copyWith(fontWeight: FontWeight.w700),
                ),
            ],
          ),
          const SizedBox(height: 12),
          GlowProgressBar(
            value: job.status == JobStatus.running ? (job.progress ?? 0) : 1,
            height: 8,
            colors: [color, color],
          ),
          if (job.status == JobStatus.running) ...[
            const SizedBox(height: 10),
            Text(
              tr('Keep the iPhone unlocked and connected until this finishes.'),
              style: TextStyle(color: HudColors.warning, fontSize: 12.5),
            ),
          ],
          if (failure != null) ...[
            const SizedBox(height: 12),
            for (final tip in failure.tips)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: HudColors.warning,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        tip,
                        style: const TextStyle(fontSize: 12.5, height: 1.35),
                      ),
                    ),
                  ],
                ),
              ),
            if (failure.detail != null) ...[
              const SizedBox(height: 6),
              SelectableText(
                failure.detail!,
                style: HudTheme.telemetry(size: 11, color: HudColors.textMuted),
              ),
            ],
          ],
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => setState(() => _showLog = !_showLog),
              icon: Icon(
                _showLog
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.terminal_rounded,
                size: 18,
              ),
              label: Text(
                _showLog
                    ? tr('Hide technical details')
                    : tr('Show technical details'),
              ),
              style: TextButton.styleFrom(foregroundColor: HudColors.textMuted),
            ),
          ),
          if (_showLog)
            Container(
              height: 140,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: HudColors.overlay.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(8),
              ),
              child: ListView(
                reverse: true,
                children: [
                  for (final l in job.log.reversed.take(200))
                    Text(
                      l,
                      style: HudTheme.telemetry(
                        size: 11,
                        color: HudColors.textPrimary,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Compact failure text for WhatsApp transfer cards.
class ReadableFailure extends StatelessWidget {
  const ReadableFailure({super.key, required this.log, this.fallback});

  final List<String> log;
  final String? fallback;

  @override
  Widget build(BuildContext context) {
    final failure = BackupInsight.explain(
      log,
      restore: true,
      fallback: fallback,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          failure.title,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: HudColors.danger,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          failure.message,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.4,
            color: HudColors.danger,
          ),
        ),
        const SizedBox(height: 6),
        for (final tip in failure.tips)
          Text(
            '• $tip',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.35,
              color: HudColors.textMuted,
            ),
          ),
      ],
    );
  }
}
