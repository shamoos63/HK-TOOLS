import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/hud_theme.dart';
import '../../../domain/entities/ios_device.dart';
import '../../../services/restore/full_storage_recovery.dart';
import '../../../services/restore/restore_runner.dart';
import '../../providers/core_providers.dart';
import '../../providers/device_providers.dart';
import '../../widgets/hud_widgets.dart';
import 'device_widgets.dart';
import 'update_storage_prompt.dart';

/// Separate Firmware-tab path for an iPhone that is stuck in Recovery after
/// an update failed because storage was full.
class FullStorageRecoveryCard extends ConsumerStatefulWidget {
  const FullStorageRecoveryCard({
    super.key,
    required this.device,
    required this.ipswPath,
    required this.ipswVersion,
    required this.signed,
    required this.downgrade,
  });

  final ConnectedDevice device;
  final String? ipswPath;
  final String? ipswVersion;
  final bool? signed;
  final bool downgrade;

  @override
  ConsumerState<FullStorageRecoveryCard> createState() =>
      _FullStorageRecoveryCardState();
}

class _FullStorageRecoveryCardState
    extends ConsumerState<FullStorageRecoveryCard> {
  String? _log;
  String? _sizeNote;
  int? _declaredMib;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void didUpdateWidget(covariant FullStorageRecoveryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ipswPath != widget.ipswPath ||
        oldWidget.device.id != widget.device.id) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
      _declaredMib = null;
      _sizeNote = null;
    });
    try {
      final logDir = p.join(ref.read(appSupportDirProvider), 'restore_logs');
      final log = await FullStorageRecovery.latestLog(logDir);
      final ipsw = widget.ipswPath;
      int? declared;
      String? note;
      if (ipsw != null) {
        final deviceClass =
            widget.device.info?.hardwareModel ??
            widget.device.recoveryInfo['MODEL'];
        final real = await FullStorageRecovery.cryptexSizeMib(
          ipsw,
          deviceClass: deviceClass,
        );
        final numbers = log == null
            ? null
            : FullStorageRecovery.readSpaceNumbers(log);
        final logFits = numbers != null && numbers.declaredMib == real;
        declared = FullStorageRecovery.suggestSizeMib(
          realSizeMib: real,
          log: log,
        );
        note = !logFits
            ? trf(
                'No space numbers in a restore log yet. The declared size is the firmware size plus {0} MiB.',
                [FullStorageRecovery.testedOverdeclareMib],
              )
            : trf(
                'From the last restore log: the phone needed {0} MB and had {1} MB free.',
                [numbers.neededMb, numbers.freeMb],
              );
      }
      if (!mounted) return;
      setState(() {
        _log = log;
        _declaredMib = declared;
        _sizeNote = note;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  bool get _inRecovery => widget.device.mode == DeviceMode.recovery;

  bool get _logMatches =>
      _log != null && FullStorageRecovery.isFullStorageFailure(_log!);

  bool get _canRecover =>
      _inRecovery &&
      widget.ipswPath != null &&
      widget.signed != false &&
      !widget.downgrade &&
      _declaredMib != null &&
      !_loading;

  @override
  Widget build(BuildContext context) {
    return DeviceCard(
      title: tr('Full storage recovery'),
      icon: Icons.sd_storage_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr(
              'Use this when an update failed because the iPhone was almost full, and the phone now only starts in Recovery mode. A normal update fails again at the same step. Erase and restore would start the phone, and it would delete the photos, apps and settings.',
            ),
            style: TextStyle(color: HudColors.textMuted, fontSize: 12.5),
          ),
          const SizedBox(height: 10),
          Text(
            tr('When to use it'),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          _line(
            tr(
              'A data-preserving update stopped, and the iPhone stayed in Recovery.',
            ),
          ),
          _line(
            tr(
              'The restore log says “Failed preallocation due to space” and install_splat failed.',
            ),
          ),
          _line(tr('The iPhone storage was nearly full before the update.')),
          _line(
            tr(
              'Use a signed firmware for this model, the same version as the failed update or newer. An older firmware is refused.',
            ),
          ),
          const SizedBox(height: 10),
          Text(
            tr('How it works'),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            tr(
              'The phone reserves the whole system image in one step. On a nearly full phone that reservation is refused, even though a smaller free-space check passed. HK Tools declares a larger system size, so that check fails and the phone runs its own cleanup of caches and other purgeable data. The real system image can then be installed. This is still a normal Apple-signed update. It does not erase the phone, and it does not bypass the passcode or Activation Lock.',
            ),
            style: TextStyle(color: HudColors.textMuted, fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          Text(
            tr(
              'The cleanup is what makes room. It usually removes caches and logs. It can also remove data the system has marked as purgeable. Keep the cable connected. The first start afterwards can take 5 to 10 minutes.',
            ),
            style: TextStyle(color: HudColors.warning, fontSize: 12.5),
          ),
          const SizedBox(height: 10),
          Text(
            tr('How to recover'),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          _line(tr('1. Leave the iPhone in Recovery and connect it by USB.')),
          _line(
            tr(
              '2. Select the signed firmware above. Download it first if it is not in the repository.',
            ),
          ),
          _line(
            tr(
              '3. If you do not yet have the space error in a log, run the check update once. It stops before writing the system image, and the phone stays in Recovery.',
            ),
          ),
          _line(
            tr(
              '4. Start the recovery. HK Tools finishes the same update without erasing.',
            ),
          ),
          const SizedBox(height: 10),
          if (!_inRecovery)
            Text(
              tr('Connect the iPhone in Recovery mode to use this recovery.'),
              style: TextStyle(color: HudColors.warning, fontSize: 12.5),
            ),
          if (widget.downgrade)
            Text(
              tr(
                'The selected firmware is older than the failed update. Pick the same version or a newer one.',
              ),
              style: TextStyle(color: HudColors.warning, fontSize: 12.5),
            ),
          if (_logMatches)
            Text(
              tr('The last restore log shows the full-storage failure.'),
              style: TextStyle(color: HudColors.success, fontSize: 12.5),
            )
          else if (_log != null)
            Text(
              tr(
                'The last restore log does not show the full-storage error. Run the check update if you are not sure this is the same failure.',
              ),
              style: TextStyle(color: HudColors.textMuted, fontSize: 12.5),
            ),
          if (_sizeNote != null) ...[
            const SizedBox(height: 6),
            Text(
              _sizeNote!,
              style: TextStyle(color: HudColors.textMuted, fontSize: 12.5),
            ),
          ],
          if (_declaredMib != null)
            Text(
              trf('Declared system size: {0} MiB', [_declaredMib!]),
              style: HudTheme.telemetry(size: 12, color: HudColors.textPrimary),
            ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: HudColors.danger, fontSize: 12.5),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              NeonButton(
                label: tr('Run the check update'),
                icon: Icons.fact_check_outlined,
                variant: NeonVariant.ghost,
                compact: true,
                onPressed: !_inRecovery || widget.ipswPath == null
                    ? null
                    : _confirmCheck,
              ),
              NeonButton(
                label: tr('Recover without erasing'),
                icon: Icons.healing_rounded,
                compact: true,
                onPressed: _canRecover ? _recover : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _line(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: Text(text, style: const TextStyle(fontSize: 12.5)),
  );

  Future<void> _confirmCheck() async {
    final ok = await confirmDialog(
      context,
      title: tr('Run the check update?'),
      message: tr(
        'This starts a normal update, with no erase. If the iPhone has this full-storage failure, the update stops and the phone stays in Recovery. Keep the cable connected.',
      ),
      confirmLabel: tr('Start update'),
    );
    if (!ok || !mounted) return;
    final space = await confirmUpdateStorage(context, ref, widget.device);
    if (!space || !mounted) return;
    await _start(erase: false, recovery: false);
  }

  Future<void> _recover() async {
    final ok = await confirmDialog(
      context,
      title: tr('Recover without erasing?'),
      message: tr(
        'HK Tools will finish the update and keep the data on the iPhone. The phone may clear caches and other purgeable data to make room. Do not unplug it. The first start can take several minutes.',
      ),
      confirmLabel: tr('Recover without erasing'),
    );
    if (!ok || !mounted) return;
    final space = await confirmUpdateStorage(context, ref, widget.device);
    if (!space || !mounted) return;
    await _start(erase: false, recovery: true);
  }

  Future<void> _start({required bool erase, required bool recovery}) async {
    final path = widget.ipswPath;
    if (path == null) return;
    final ctl = ref.read(restoreProvider.notifier);
    await ctl.start(
      RestoreRequest(
        ipswPath: path,
        device: widget.device,
        erase: erase,
        cacheDirectory: ctl.cacheDirectory,
        logFile: ctl.newLogFile(),
        cryptexSizeMib: recovery ? _declaredMib : null,
        fullStorageRecovery: recovery,
      ),
    );
  }
}
