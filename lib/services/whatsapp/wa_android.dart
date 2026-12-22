import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../device/device_toolchain.dart';
import '../../core/l10n/l10n.dart';

/// Pulls a WhatsApp backup straight off a USB-connected Android phone with
/// `adb`, the same way the commercial Android→iPhone transfer tools do:
///
///  1. The user turns on WhatsApp's end-to-end encrypted backup and picks
///     "Use 64-digit encryption key instead". WhatsApp shows the key on screen.
///  2. While the key is on screen we read it from the phone's UI hierarchy
///     (`uiautomator dump`), so nobody has to type 64 characters.
///  3. The user finishes the setup and taps "Back up". WhatsApp writes
///     `msgstore.db.crypt15` to shared storage (no root needed).
///  4. We `adb pull` it. That key decrypts it with [decryptWhatsAppDb]: the
///     64-digit key is the crypt15 root key that `WaBackupKey` already derives
///     from.
class AdbException implements Exception {
  AdbException(this.message);

  final String message;

  @override
  String toString() => message;
}

enum AndroidDeviceState { ready, unauthorized, offline, other }

class AndroidDevice {
  const AndroidDevice({required this.serial, required this.state, this.model});

  final String serial;
  final AndroidDeviceState state;
  final String? model;

  String get displayName =>
      (model == null || model!.isEmpty) ? serial : model!.replaceAll('_', ' ');
}

/// What `getprop`, `dumpsys battery` and `df` report about a phone.
class AndroidDeviceInfo {
  const AndroidDeviceInfo({
    required this.serial,
    this.manufacturer,
    this.brand,
    this.model,
    this.marketName,
    this.codename,
    this.deviceName,
    this.androidVersion,
    this.sdk,
    this.securityPatch,
    this.buildId,
    this.cpuAbi,
    this.batteryLevel,
    this.charging,
    this.batteryTempC,
    this.storageTotal,
    this.storageFree,
  });

  final String serial;
  final String? manufacturer;
  final String? brand;

  /// Model number, e.g. `SM-A536E`.
  final String? model;

  /// Marketing name when the phone reports one (Xiaomi, OnePlus, …).
  final String? marketName;

  /// Device codename, e.g. `a53x`.
  final String? codename;

  /// The name the owner gave the phone.
  final String? deviceName;
  final String? androidVersion;
  final int? sdk;
  final String? securityPatch;
  final String? buildId;
  final String? cpuAbi;
  final int? batteryLevel;
  final bool? charging;
  final double? batteryTempC;

  /// Bytes.
  final int? storageTotal;
  final int? storageFree;

  static final _prop = RegExp(r'^\[([^\]]+)\]: \[(.*)\]$');

  factory AndroidDeviceInfo.parse({
    required String serial,
    required String getprop,
    String battery = '',
    String df = '',
    String deviceName = '',
  }) {
    final props = <String, String>{};
    for (final l in const LineSplitter().convert(getprop)) {
      final m = _prop.firstMatch(l.trim());
      if (m != null && m.group(2)!.isNotEmpty) props[m.group(1)!] = m.group(2)!;
    }
    String? prop(List<String> keys) =>
        keys.map((k) => props[k]).whereType<String>().firstOrNull;

    final bat = <String, String>{};
    for (final l in const LineSplitter().convert(battery)) {
      final i = l.indexOf(':');
      if (i > 0) bat[l.substring(0, i).trim()] = l.substring(i + 1).trim();
    }
    final level = int.tryParse(bat['level'] ?? '');
    final scale = int.tryParse(bat['scale'] ?? '') ?? 100;
    final temp = int.tryParse(bat['temperature'] ?? '');

    int? total, free;
    final dfLines = const LineSplitter()
        .convert(df)
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (dfLines.length >= 2) {
      final cols = dfLines.last.trim().split(RegExp(r'\s+'));
      if (cols.length >= 4) {
        total = (int.tryParse(cols[1]) ?? 0) * 1024;
        free = (int.tryParse(cols[3]) ?? 0) * 1024;
        if (total == 0) total = null;
      }
    }
    final name = deviceName.trim();
    return AndroidDeviceInfo(
      serial: serial,
      manufacturer: prop([
        'ro.product.manufacturer',
        'ro.product.vendor.manufacturer',
      ]),
      brand: prop(['ro.product.brand', 'ro.product.vendor.brand']),
      model: prop(['ro.product.model', 'ro.product.vendor.model']),
      marketName: prop([
        'ro.product.marketname',
        'ro.product.vendor.marketname',
        'ro.vendor.oplus.market.name',
        'ro.config.marketing_name',
      ]),
      codename: prop(['ro.product.device', 'ro.product.vendor.device']),
      deviceName: name.isEmpty || name == 'null' ? null : name,
      androidVersion: prop(['ro.build.version.release']),
      sdk: int.tryParse(props['ro.build.version.sdk'] ?? ''),
      securityPatch: prop(['ro.build.version.security_patch']),
      buildId: prop(['ro.build.display.id']),
      cpuAbi: prop(['ro.product.cpu.abi']),
      batteryLevel: level == null ? null : (level * 100 / scale).round(),
      // BatteryManager status 2 = charging, 5 = full.
      charging: bat['status'] == null ? null : bat['status'] == '2',
      batteryTempC: temp == null ? null : temp / 10,
      storageTotal: total,
      storageFree: free,
    );
  }
}

enum WaFlavor {
  whatsapp('com.whatsapp', 'WhatsApp'),
  business('com.whatsapp.w4b', 'WhatsApp Business');

  const WaFlavor(this.package, this.label);

  final String package;
  final String label;

  /// Where each WhatsApp version keeps its local backups, newest layout first
  /// (Android 11+ scoped storage, then the legacy root folder).
  List<String> get databaseDirs => switch (this) {
    WaFlavor.whatsapp => const [
      '/sdcard/Android/media/com.whatsapp/WhatsApp/Databases',
      '/sdcard/WhatsApp/Databases',
    ],
    WaFlavor.business => const [
      '/sdcard/Android/media/com.whatsapp.w4b/WhatsApp Business/Databases',
      '/sdcard/WhatsApp Business/Databases',
    ],
  };
}

/// A backup file found on the phone.
class AndroidWaBackup {
  const AndroidWaBackup({
    required this.remotePath,
    required this.size,
    required this.modified,
    required this.flavor,
  });

  final String remotePath;
  final int size;
  final DateTime modified;
  final WaFlavor flavor;

  String get fileName => p.posix.basename(remotePath);

  /// `msgstore.db.crypt15` is the latest backup; dated files are older ones.
  bool get isLatest => fileName.startsWith('msgstore.db.');
}

/// A media type inside WhatsApp's `Media` folder (e.g. "WhatsApp Images"),
/// with its size on the phone, so the user can pick what to copy.
class WaMediaFolder {
  const WaMediaFolder(this.name, this.size);

  final String name;
  final int size;
}

class WaAndroidClient {
  WaAndroidClient({this.customDirectory});

  /// The device-tools folder chosen in Settings; also searched for `adb`.
  final String? customDirectory;

  String? _adb;
  static const _utf8 = Utf8Codec(allowMalformed: true);

  /// Folders searched for `adb`: the device-tools folders, then the Android
  /// SDK's platform-tools (Android Studio's default install location).
  List<String> get searchDirectories {
    final env = Platform.environment;
    final home = env['HOME'] ?? env['USERPROFILE'] ?? '';
    return [
      ...DeviceToolchain(customDirectory: customDirectory).searchDirectories,
      for (final k in ['ANDROID_HOME', 'ANDROID_SDK_ROOT'])
        if ((env[k] ?? '').isNotEmpty) p.join(env[k]!, 'platform-tools'),
      if (Platform.isMacOS)
        p.join(home, 'Library', 'Android', 'sdk', 'platform-tools'),
      if (Platform.isWindows)
        p.join(env['LOCALAPPDATA'] ?? '', 'Android', 'Sdk', 'platform-tools'),
      if (Platform.isLinux) p.join(home, 'Android', 'Sdk', 'platform-tools'),
      if (Platform.isMacOS) '/opt/homebrew/Caskroom/android-platform-tools',
    ];
  }

  /// Absolute path of `adb`, or `null` if it is not installed.
  String? resolveAdb() {
    if (_adb != null) return _adb;
    final name = Platform.isWindows ? 'adb.exe' : 'adb';
    for (final dir in searchDirectories) {
      final candidate = p.join(dir, name);
      if (File(candidate).existsSync()) return _adb = p.normalize(candidate);
    }
    return null;
  }

  bool get hasAdb => resolveAdb() != null;

  String _requireAdb() =>
      resolveAdb() ??
      (throw AdbException(
        tr(
          'adb was not found. Install Android platform-tools (macOS: "brew install --cask android-platform-tools"; Windows: "winget install Google.PlatformTools") or put adb in the device tools folder.',
        ),
      ));

  Future<ToolResult> _run(
    List<String> args, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final adb = _requireAdb();
    final process = await Process.start(adb, args);
    unawaited(process.stdin.close().catchError((_) {}));
    final out = StringBuffer();
    final err = StringBuffer();
    final outDone = process.stdout.transform(_utf8.decoder).forEach(out.write);
    final errDone = process.stderr.transform(_utf8.decoder).forEach(err.write);
    var timedOut = false;
    final code = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
        process.kill();
        return -1;
      },
    );
    await Future.wait([outDone, errDone])
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    return ToolResult(code, out.toString(), err.toString(), timedOut: timedOut);
  }

  Future<String> _shell(
    String serial,
    String command, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final r = await _run(['-s', serial, 'shell', command], timeout: timeout);
    if (r.timedOut) {
      throw AdbException(
        tr('The phone stopped responding. Reconnect the cable.'),
      );
    }
    return r.stdout;
  }

  /// Connected phones (`adb devices -l`).
  Future<List<AndroidDevice>> devices() async {
    final r = await _run(['devices', '-l']);
    if (!r.ok) throw AdbException(r.errorMessage);
    return parseDevices(r.stdout);
  }

  static List<AndroidDevice> parseDevices(String output) {
    final list = <AndroidDevice>[];
    for (final raw in const LineSplitter().convert(output)) {
      final line = raw.trim();
      if (line.isEmpty ||
          line.startsWith('List of devices') ||
          line.startsWith('*')) {
        continue;
      }
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final state = switch (parts[1]) {
        'device' => AndroidDeviceState.ready,
        'unauthorized' => AndroidDeviceState.unauthorized,
        'offline' => AndroidDeviceState.offline,
        _ => AndroidDeviceState.other,
      };
      String? model;
      for (final kv in parts.skip(2)) {
        if (kv.startsWith('model:')) model = kv.substring(6);
      }
      list.add(AndroidDevice(serial: parts[0], state: state, model: model));
    }
    return list;
  }

  /// Model, Android version, battery and storage of [serial] (one round
  /// trip per source; values a phone doesn't report stay `null`).
  Future<AndroidDeviceInfo> deviceInfo(String serial) async {
    final results = await Future.wait([
      _shell(serial, 'getprop'),
      _shell(serial, 'dumpsys battery').catchError((_) => ''),
      _shell(serial, 'df /data').catchError((_) => ''),
      _shell(serial, 'settings get global device_name').catchError((_) => ''),
    ]);
    return AndroidDeviceInfo.parse(
      serial: serial,
      getprop: results[0],
      battery: results[1],
      df: results[2],
      deviceName: results[3],
    );
  }

  /// Which WhatsApp versions are installed on [serial].
  Future<List<WaFlavor>> installedFlavors(String serial) async {
    final out = await _shell(serial, 'pm list packages com.whatsapp');
    final pkgs = {
      for (final l in const LineSplitter().convert(out))
        l.trim().replaceFirst('package:', ''),
    };
    return [
      for (final f in WaFlavor.values)
        if (pkgs.contains(f.package)) f,
    ];
  }

  /// Opens WhatsApp's Chat backup settings on the phone, or just launches
  /// WhatsApp when that screen can't be opened directly.
  Future<void> openWhatsApp(String serial, WaFlavor flavor) async {
    final out = await _shell(
      serial,
      'am start -n ${flavor.package}/com.whatsapp.backup.google.SettingsGoogleDrive 2>&1',
    );
    if (out.contains('Error') || out.contains('Exception')) {
      await _shell(
        serial,
        'monkey -p ${flavor.package} -c android.intent.category.LAUNCHER 1',
      );
    }
  }

  /// Reads the 64-digit backup key off the phone's screen. The phone must be
  /// showing WhatsApp's "Your 64-digit encryption key" page. Returns `null`
  /// when no key is visible.
  Future<String?> readKeyFromScreen(String serial, {int attempts = 3}) async {
    const remote = '/sdcard/hk_wa_ui.xml';
    // The first dump often catches the screen mid-animation (the paid tools
    // retry too), so try a few times.
    for (var i = 0; i < attempts; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 1500));
      await _shell(
        serial,
        'rm -f $remote; uiautomator dump $remote >/dev/null 2>&1',
        timeout: const Duration(seconds: 30),
      );
      final xml = await _shell(
        serial,
        'cat $remote 2>/dev/null; rm -f $remote',
      );
      final key = extractKeyFromUiDump(xml);
      if (key != null) return key;
    }
    return null;
  }

  /// Finds a 64-hex-digit key in a `uiautomator dump`. WhatsApp shows the key
  /// either as one text block or as 16 groups of 4; both are handled.
  static String? extractKeyFromUiDump(String xml) {
    final values = <String>[
      for (final m in RegExp(
        r'''(?:text|content-desc)="([^"]*)"''',
      ).allMatches(xml))
        _unescape(m.group(1)!),
    ];
    final whole = RegExp(r'^[0-9a-f]{64}$');
    final groupsOnly = RegExp(r'^(?:[0-9a-f]{4}\s*)+$');
    // One node holding the whole key (possibly spaced / line-broken).
    for (final v in values) {
      final compact = v.toLowerCase().replaceAll(RegExp(r'\s'), '');
      if (whole.hasMatch(compact)) return compact;
    }
    // The key split across nodes in 4-character groups, in screen order.
    final buffer = StringBuffer();
    for (final v in values) {
      final t = v.toLowerCase().trim();
      if (t.isNotEmpty && groupsOnly.hasMatch(t)) {
        buffer.write(t.replaceAll(RegExp(r'\s'), ''));
      }
    }
    final joined = buffer.toString();
    if (joined.length == 64) return joined;
    return null;
  }

  static String _unescape(String s) => s
      .replaceAll('&#10;', '\n')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');

  /// WhatsApp backups on the phone, newest first.
  Future<List<AndroidWaBackup>> findBackups(
    String serial, {
    List<WaFlavor> flavors = WaFlavor.values,
  }) async {
    final found = <AndroidWaBackup>[];
    for (final flavor in flavors) {
      for (final dir in flavor.databaseDirs) {
        // `stat` (toybox) prints size|mtime|path; the glob is outside the
        // quotes so the folder name may contain spaces.
        final out = await _shell(
          serial,
          "stat -c '%s|%Y|%n' '$dir'/msgstore*.db.crypt1* 2>/dev/null",
        );
        found.addAll(parseStat(out, flavor));
      }
    }
    found.sort((a, b) => b.modified.compareTo(a.modified));
    return found;
  }

  static List<AndroidWaBackup> parseStat(String output, WaFlavor flavor) => [
    for (final line in const LineSplitter().convert(output))
      if (line.split('|') case [final size, final mtime, ...final path]
          when int.tryParse(size.trim()) != null &&
              int.tryParse(mtime.trim()) != null)
        AndroidWaBackup(
          remotePath: path.join('|').trim(),
          size: int.parse(size.trim()),
          modified: DateTime.fromMillisecondsSinceEpoch(
            int.parse(mtime.trim()) * 1000,
          ),
          flavor: flavor,
        ),
  ];

  /// Polls until a backup newer than [since] appears (the user tapped "Back
  /// up" in WhatsApp) and its size stops changing. Throws on [timeout].
  Future<AndroidWaBackup> waitForNewBackup(
    String serial, {
    required DateTime since,
    List<WaFlavor> flavors = WaFlavor.values,
    Duration timeout = const Duration(minutes: 15),
    bool Function()? cancelled,
  }) async {
    final deadline = DateTime.now().add(timeout);
    AndroidWaBackup? last;
    while (DateTime.now().isBefore(deadline)) {
      if (cancelled?.call() ?? false) {
        throw AdbException(tr('Stopped waiting for the backup.'));
      }
      final latest = (await findBackups(
        serial,
        flavors: flavors,
      )).where((b) => b.isLatest && b.modified.isAfter(since)).firstOrNull;
      if (latest != null) {
        // Done once the file is stable across two polls.
        if (last != null &&
            last.remotePath == latest.remotePath &&
            last.size == latest.size &&
            last.modified == latest.modified) {
          return latest;
        }
        last = latest;
      }
      await Future<void>.delayed(const Duration(seconds: 3));
    }
    throw AdbException(
      tr(
        'No new backup appeared. In WhatsApp open Settings → Chats → Chat backup and tap "Back up", then try again.',
      ),
    );
  }

  /// The WhatsApp root folder (holding `Media/`) for [backup].
  static String whatsAppRootOf(AndroidWaBackup backup) =>
      p.posix.dirname(p.posix.dirname(backup.remotePath));

  /// Finds the readable `Media` folder on the phone and lists its media
  /// subfolders (photos, videos, voice notes…). Folders that only hold status
  /// updates or caches are left out. Throws if none can be read.
  ///
  /// The Media folder can be next to the backup's Databases folder, or at the
  /// scoped-storage / legacy locations of this WhatsApp; [backup] is optional
  /// so the list can be shown before a backup is even made.
  Future<({String root, List<String> folders})> _mediaRoot(
    String serial,
    WaFlavor flavor, [
    AndroidWaBackup? backup,
  ]) async {
    final appFolder = flavor == WaFlavor.business
        ? 'WhatsApp Business'
        : 'WhatsApp';
    final roots = <String>{
      if (backup != null) '${whatsAppRootOf(backup)}/Media',
      '/storage/emulated/0/Android/media/${flavor.package}/$appFolder/Media',
      '/sdcard/Android/media/${flavor.package}/$appFolder/Media',
      '/storage/emulated/0/$appFolder/Media',
    };
    final problems = <String>[];
    for (final root in roots) {
      // stderr is kept: a silent empty listing used to make the transfer
      // carry on without any media.
      final r = await _run(['-s', serial, 'shell', "ls -1 '$root'"]);
      final names = [
        for (final l in const LineSplitter().convert(r.stdout))
          if (l.trim().isNotEmpty &&
              !l.trim().startsWith('.') &&
              !l.contains('No such file') &&
              !l.contains('Permission denied') &&
              !l.contains('Statuses') &&
              !l.contains('Profile Photos') &&
              !l.contains('Backup Excluded'))
            l.trim(),
      ];
      if (names.isNotEmpty) return (root: root, folders: names);
      final why = '${r.stderr}\n${r.stdout}'.trim();
      problems.add('$root: ${why.isEmpty ? 'empty' : why.split('\n').first}');
    }
    throw AdbException(
      trf(
        'WhatsApp\'s Media folder could not be read on the phone ({0}). Keep the phone unlocked and try again.',
        [problems.join('; ')],
      ),
    );
  }

  /// Size in bytes of each media subfolder, measured on the phone with `du`
  /// (the lookups run together so a long list stays quick).
  Future<Map<String, int>> _folderSizes(
    String serial,
    String root,
    List<String> folders,
  ) async {
    final sizes = <String, int>{};
    await Future.wait([
      for (final f in folders)
        () async {
          final du = await _shell(serial, "du -sk '$root/$f' 2>/dev/null");
          sizes[f] =
              (int.tryParse(du.trim().split(RegExp(r'\s+')).first) ?? 0) * 1024;
        }(),
    ]);
    return sizes;
  }

  /// The media types on the phone (WhatsApp Images, Video, Voice Notes…) with
  /// their sizes, so the user can choose which ones to copy.
  Future<List<WaMediaFolder>> listMediaFolders(
    String serial,
    WaFlavor flavor, {
    AndroidWaBackup? backup,
  }) async {
    final (:root, :folders) = await _mediaRoot(serial, flavor, backup);
    final sizes = await _folderSizes(serial, root, folders);
    final list = [for (final f in folders) WaMediaFolder(f, sizes[f] ?? 0)];
    list.sort((a, b) => b.size.compareTo(a.size));
    return list;
  }

  /// Copies the phone's WhatsApp `Media` folder (photos, videos, voice notes,
  /// documents…) to `<localDir>/Media`, one subfolder at a time so progress can
  /// be reported. Pass [only] to copy just those media types (by folder name);
  /// `null` copies everything. Returns the number of bytes copied.
  Future<int> pullMedia(
    String serial,
    AndroidWaBackup backup,
    String localDir, {
    void Function(double fraction, String folder)? onProgress,
    Set<String>? only,
  }) async {
    final (:root, :folders) = await _mediaRoot(serial, backup.flavor, backup);
    final selected = only == null
        ? folders
        : [
            for (final f in folders)
              if (only.contains(f)) f,
          ];
    final sizes = await _folderSizes(serial, root, selected);
    final total = sizes.values.fold<int>(0, (a, b) => a + b);
    final out = Directory(p.join(localDir, 'Media'))
      ..createSync(recursive: true);
    var done = 0;
    final failed = <String>[];
    for (final f in selected) {
      onProgress?.call(total == 0 ? 0 : done / total, f);
      try {
        await _pullFolderWithProgress(
          serial,
          '$root/$f',
          out.path,
          trf('Copying "{0}"', [f]),
          onBytes: (bytes) {
            if (total == 0) return;
            onProgress?.call(
              ((done + bytes) / total).clamp(0, 1).toDouble(),
              f,
            );
          },
        );
      } on AdbException {
        // One subfolder failing (e.g. "AI Media", a virtual folder that
        // `ls` shows but `adb pull` can't stat) must not drop every other
        // photo and video. Skip it and keep copying the rest.
        failed.add(f);
      }
      done += sizes[f] ?? 0;
    }
    final copied = out
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .length;
    // Every folder failed: nothing usable copied, so let the caller fall back
    // to labels. A partial copy (some folders skipped) is kept.
    if (copied == 0 && total > 0) {
      throw AdbException(
        failed.isEmpty
            ? tr(
                'The media copy finished but no files arrived on this computer. Check the free disk space and try again.',
              )
            : trf(
                'WhatsApp\'s media could not be copied from the phone ({0}). Keep the phone unlocked and try again.',
                [failed.join(', ')],
              ),
      );
    }
    onProgress?.call(1, '');
    return total;
  }

  /// `adb pull` of one media folder that reports progress from the growing
  /// local copy and gives up on a folder that stops transferring for [stall],
  /// instead of hanging for hours on a USB hiccup. A folder with huge files
  /// used to leave the bar frozen between folders; this reports real progress.
  Future<void> _pullFolderWithProgress(
    String serial,
    String remote,
    String localParent,
    String what, {
    required void Function(int localBytes) onBytes,
    int attempts = 3,
    Duration stall = const Duration(minutes: 6),
  }) async {
    final adb = _requireAdb();
    final localFolder = Directory(
      p.join(localParent, p.posix.basename(remote)),
    );
    String? lastError;
    for (var i = 0; i < attempts; i++) {
      if (i > 0) {
        await _run([
          '-s',
          serial,
          'wait-for-device',
        ], timeout: const Duration(minutes: 2));
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      final process = await Process.start(adb, [
        '-s',
        serial,
        'pull',
        remote,
        localParent,
      ]);
      unawaited(process.stdin.close().catchError((_) {}));
      final err = StringBuffer();
      final outDone = process.stdout.transform(_utf8.decoder).drain<void>();
      final errDone = process.stderr
          .transform(_utf8.decoder)
          .forEach(err.write);
      var stalled = false;
      var lastBytes = -1;
      var lastGrowth = DateTime.now();
      final poll = Timer.periodic(const Duration(seconds: 2), (_) {
        final bytes = _dirSize(localFolder);
        onBytes(bytes);
        if (bytes != lastBytes) {
          lastBytes = bytes;
          lastGrowth = DateTime.now();
        } else if (DateTime.now().difference(lastGrowth) > stall) {
          stalled = true;
          process.kill();
        }
      });
      final code = await process.exitCode;
      poll.cancel();
      await Future.wait([outDone, errDone])
          .timeout(const Duration(seconds: 2), onTimeout: () => const []);
      onBytes(_dirSize(localFolder));
      if (code == 0 && !stalled) return;
      lastError = stalled
          ? tr('the copy stopped making progress')
          : (err.toString().trim().isEmpty
                ? tr('adb pull failed')
                : err.toString().trim().split('\n').last);
    }
    throw AdbException(trf('{0} failed: {1}', [what, lastError ?? '']));
  }

  /// Total bytes of the files under [dir] right now (used to follow a copy in
  /// progress); unreadable files are counted on a later poll.
  static int _dirSize(Directory dir) {
    if (!dir.existsSync()) return 0;
    var total = 0;
    for (final e in dir.listSync(recursive: true, followLinks: false)) {
      if (e is File) {
        try {
          total += e.lengthSync();
        } on FileSystemException {
          // A file still being written; it is counted on the next poll.
        }
      }
    }
    return total;
  }

  /// `adb pull` that survives the USB hiccups ("protocol fault") phones
  /// often have during long copies: waits for the phone and retries.
  Future<void> _pullWithRetry(
    String serial,
    String remote,
    String local,
    String what, {
    int attempts = 3,
  }) async {
    ToolResult? last;
    for (var i = 0; i < attempts; i++) {
      if (i > 0) {
        await _run([
          '-s',
          serial,
          'wait-for-device',
        ], timeout: const Duration(minutes: 2));
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      last = await _run([
        '-s',
        serial,
        'pull',
        remote,
        local,
      ], timeout: const Duration(hours: 3));
      if (last.ok) return;
    }
    throw AdbException(trf('{0} failed: {1}', [what, last!.errorMessage]));
  }

  /// Copies [backup] to [localDir] and returns the local path.
  Future<String> pull(
    String serial,
    AndroidWaBackup backup,
    String localDir,
  ) async {
    Directory(localDir).createSync(recursive: true);
    final local = p.join(localDir, backup.fileName);
    final f = File(local);
    if (f.existsSync()) f.deleteSync();
    await _pullWithRetry(
      serial,
      backup.remotePath,
      local,
      tr('Copying the backup'),
    );
    if (!f.existsSync()) {
      throw AdbException(tr('Copying the backup failed.'));
    }
    if (f.lengthSync() != backup.size) {
      throw AdbException(
        tr(
          'The copied backup is incomplete. Keep the phone connected and retry.',
        ),
      );
    }
    return local;
  }

  // ───────────────────────── restore to the phone ─────────────────────────

  /// Clears WhatsApp's data on the phone (`pm clear`), so on next launch it
  /// asks for the phone number and offers to restore the local backup.
  Future<void> clearApp(String serial, WaFlavor flavor) async {
    final out = await _shell(serial, 'pm clear ${flavor.package} 2>&1');
    if (!out.contains('Success')) {
      throw AdbException(
        trf('WhatsApp on the phone could not be reset: {0}', [out.trim()]),
      );
    }
  }

  /// Copies [local] (a file, or a folder whose contents are merged into
  /// [remoteDir]) onto the phone.
  Future<void> push(
    String serial,
    String local,
    String remote, {
    String what = 'Copying to the phone',
  }) async {
    final parent = FileSystemEntity.isDirectorySync(local)
        ? remote
        : p.posix.dirname(remote);
    await _shell(serial, "mkdir -p '$parent'");
    ToolResult? last;
    for (var i = 0; i < 3; i++) {
      if (i > 0) {
        await _run([
          '-s',
          serial,
          'wait-for-device',
        ], timeout: const Duration(minutes: 2));
      }
      // A folder is pushed as "<dir>/." so its contents merge into [remote].
      final src = FileSystemEntity.isDirectorySync(local)
          ? p.join(local, '.')
          : local;
      last = await _run([
        '-s',
        serial,
        'push',
        src,
        remote,
      ], timeout: const Duration(hours: 3));
      if (last.ok) return;
    }
    throw AdbException(trf('{0} failed: {1}', [tr(what), last!.errorMessage]));
  }

  /// Starts WhatsApp on the phone.
  Future<void> launch(String serial, WaFlavor flavor) => _shell(
    serial,
    'monkey -p ${flavor.package} -c android.intent.category.LAUNCHER 1',
  );

  /// `true` if [remotePath] exists on the phone.
  Future<bool> exists(String serial, String remotePath) async => (await _shell(
    serial,
    "[ -e '$remotePath' ] && echo yes",
  )).contains('yes');

  /// Installed version of [flavor] (`versionName`), or `null` if missing.
  Future<String?> installedVersion(String serial, WaFlavor flavor) async {
    final out = await _shell(
      serial,
      'dumpsys package ${flavor.package} | grep versionName',
    );
    final m = RegExp(r'versionName=(\S+)').firstMatch(out);
    return m?.group(1);
  }

  /// Copies the installed app's APK(s) (base + splits) to [localDir], so the
  /// same version can be installed again after uninstalling. Returns the
  /// local paths.
  Future<List<String>> saveApks(
    String serial,
    WaFlavor flavor,
    String localDir,
  ) async {
    final out = await _shell(serial, 'pm path ${flavor.package}');
    final remote = [
      for (final l in const LineSplitter().convert(out))
        if (l.trim().startsWith('package:')) l.trim().substring(8),
    ];
    if (remote.isEmpty) {
      throw AdbException(
        trf('{0} is not installed on the phone.', [flavor.label]),
      );
    }
    final dir = Directory(localDir);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    final local = <String>[];
    for (var i = 0; i < remote.length; i++) {
      final to = p.join(localDir, '$i-${p.posix.basename(remote[i])}');
      await _pullWithRetry(serial, remote[i], to, tr('Saving WhatsApp'));
      local.add(to);
    }
    return local;
  }

  /// Uninstalls [flavor] (its data and its `Android/media` folder go too).
  Future<void> uninstall(String serial, WaFlavor flavor) async {
    final r = await _run([
      '-s',
      serial,
      'uninstall',
      flavor.package,
    ], timeout: const Duration(minutes: 2));
    if (!'${r.stdout}${r.stderr}'.contains('Success')) {
      throw AdbException(
        trf('WhatsApp could not be removed from the phone: {0}', [
          r.errorMessage,
        ]),
      );
    }
  }

  /// Installs [apks] (one base APK, or base + splits) with all runtime
  /// permissions granted.
  Future<void> install(String serial, List<String> apks) async {
    final r = await _run([
      '-s',
      serial,
      if (apks.length == 1) 'install' else 'install-multiple',
      '-r',
      '-g',
      ...apks,
    ], timeout: const Duration(minutes: 5));
    if (!'${r.stdout}${r.stderr}'.contains('Success')) {
      throw AdbException(
        trf('WhatsApp could not be installed on the phone: {0}', [
          r.errorMessage,
        ]),
      );
    }
  }
}
