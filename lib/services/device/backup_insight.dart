import '../../core/l10n/l10n.dart';

/// Plain-language progress and failures for `idevicebackup2` backup / restore.
abstract final class BackupInsight {
  /// Current step of a running backup or restore, from the tool log.
  static BackupPhase phase(List<String> log, {required bool restore}) {
    final blob = log.join('\n').toLowerCase();
    if (restore) {
      if (_has(blob, ['restore successful', 'restore finished'])) {
        return BackupPhase(
          tr('Finishing up'),
          tr(
            'The iPhone is restarting. Keep it connected until it comes back.',
          ),
        );
      }
      if (_has(blob, ['% finished', 'receiving files', 'restoring'])) {
        return BackupPhase(
          tr('Restoring to the iPhone'),
          tr('Copying the backup onto the iPhone. This is the longest step.'),
        );
      }
      if (_has(blob, ['starting restore', 'restore directory'])) {
        return BackupPhase(
          tr('Preparing the restore'),
          tr('Checking the backup and getting the iPhone ready.'),
        );
      }
      return BackupPhase(
        tr('Connecting to the iPhone'),
        tr('Unlock the iPhone and keep it connected over USB.'),
      );
    }
    if (_has(blob, ['backup successful', 'backup finished'])) {
      return BackupPhase(
        tr('Finishing the backup'),
        tr('Writing the backup index on this computer.'),
      );
    }
    if (_has(blob, ['% finished', 'sending files', 'receiving files'])) {
      return BackupPhase(
        tr('Copying from the iPhone'),
        tr(
          'Saving photos, messages, apps and settings. This can take a while.',
        ),
      );
    }
    if (_has(blob, ['starting backup', 'negotiated protocol'])) {
      return BackupPhase(
        tr('Preparing the backup'),
        tr('The iPhone is gathering what to send.'),
      );
    }
    return BackupPhase(
      tr('Connecting to the iPhone'),
      tr('Unlock the iPhone and keep it connected over USB.'),
    );
  }

  /// Why a backup or restore failed, in plain words.
  static BackupFailure explain(
    List<String> log, {
    required bool restore,
    String? fallback,
  }) {
    final blob = '${log.join('\n')}\n${fallback ?? ''}'.toLowerCase();
    for (final rule in _rules) {
      if (rule.needles.any(blob.contains)) {
        return BackupFailure(
          title: tr(rule.title),
          message: tr(rule.message),
          tips: [for (final t in rule.tips) tr(t)],
          detail: _detail(log, fallback),
        );
      }
    }
    return BackupFailure(
      title: restore ? tr('The restore failed') : tr('The backup failed'),
      message: restore
          ? tr(
              'The iPhone did not finish restoring. Keep it unlocked and connected, check that Find My is off, and try again.',
            )
          : tr(
              'The iPhone did not finish the backup. Keep it unlocked and connected, then try again.',
            ),
      tips: [
        tr('Unlock the iPhone and tap Trust if asked.'),
        if (restore)
          tr(
            'Turn off Find My: Settings → your name → Find My → Find My iPhone.',
          ),
        tr('Use a direct USB cable, not a hub.'),
      ],
      detail: _detail(log, fallback),
    );
  }

  static bool _has(String blob, List<String> needles) =>
      needles.any(blob.contains);

  static String? _detail(List<String> log, String? fallback) {
    for (final line in log.reversed) {
      final l = line.trim();
      if (l.isEmpty) continue;
      if (l.contains('%')) continue;
      return l;
    }
    final f = fallback?.trim();
    return (f == null || f.isEmpty) ? null : f;
  }
}

class BackupPhase {
  const BackupPhase(this.title, this.description);

  final String title;
  final String description;
}

class BackupFailure {
  const BackupFailure({
    required this.title,
    required this.message,
    required this.tips,
    this.detail,
  });

  final String title;
  final String message;
  final List<String> tips;
  final String? detail;
}

class _Rule {
  const _Rule(this.needles, this.title, this.message, this.tips);

  final List<String> needles;
  final String title;
  final String message;
  final List<String> tips;
}

const _rules = [
  _Rule(
    ['find my', 'findmy', 'mberrordomain/208', 'fmip', 'activation lock'],
    'Find My is on',
    'The iPhone refuses restores while Find My is on. Nothing on the iPhone was changed.',
    [
      'Open Settings → your name → Find My → Find My iPhone and turn it off.',
      'Then start the restore again. You can turn Find My back on afterwards.',
    ],
  ),
  _Rule(
    [
      'password',
      'passcode required',
      'backup is encrypted',
      'invalid password',
      'wrong password',
    ],
    'The backup password is needed',
    'This backup is encrypted, so the restore needs the password that was set when encryption was turned on.',
    [
      'Start the restore again and enter the backup password.',
      'If you do not have the password, this backup cannot be restored.',
    ],
  ),
  _Rule(
    [
      'device is locked',
      'password protected',
      'unlock the device',
      'device locked',
    ],
    'The iPhone is locked',
    'The computer cannot talk to a locked iPhone.',
    [
      'Unlock the iPhone with the passcode or Face ID.',
      'Leave it unlocked until the backup or restore finishes.',
    ],
  ),
  _Rule(
    [
      'could not connect to lockdownd',
      'invalid host id',
      'pairing',
      'not paired',
      'trust this computer',
    ],
    'The iPhone has not trusted this computer',
    'The iPhone must be unlocked and paired before a backup or restore can run.',
    [
      'Unlock the iPhone and tap Trust when asked.',
      'Unplug it, plug it back in, and try again.',
    ],
  ),
  _Rule(
    ['no space', 'not enough space', 'disk full', 'enospc'],
    'There is not enough free space',
    'The backup or restore stopped because this computer or the iPhone ran out of space.',
    [
      'Free space on this computer, then try again.',
      'On the iPhone, delete unused apps or photos if the restore needs more room.',
    ],
  ),
  _Rule(
    [
      'no device found',
      'device disconnected',
      'lost connection',
      'could not connect to device',
      'mux error',
    ],
    'The iPhone lost its connection',
    'The cable, a USB hub, or the iPhone locking itself interrupted the transfer.',
    [
      'Use a direct USB cable, not a hub or adapter.',
      'Unlock the iPhone, reconnect it, and try again.',
    ],
  ),
];
