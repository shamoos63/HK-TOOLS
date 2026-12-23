import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/utils/plist.dart';
import '../../core/utils/plist_xml.dart';
import '../repository/ipsw_manifest_reader.dart';
import 'ipsw_entry_replace.dart';

/// A data-preserving update on a nearly full iPhone can fail with
/// "Failed preallocation due to space" and leave the phone in Recovery.
///
/// The phone's space check uses the cryptex size the computer declares.
/// Declaring a larger size makes that check fail, so the phone runs its
/// low-space cleanup, and the real cryptex then fits. The update itself is
/// still a normal signed update, without an erase.
///
/// Method: https://github.com/3SENN/iphone-stuck-in-recovery-full-storage
class FullStorageRecovery {
  /// Extra MiB used when no failed-restore log is available. This is the
  /// over-declaration that recovered the first published device.
  static const testedOverdeclareMib = 748;

  /// How far past free space the declared size should land.
  static const targetExcessMb = 150;

  static final _sizeLine = RegExp(
    r'(?:Size of Cryptex1,SystemOS is|Declaring Cryptex1,SystemOSSize as) (\d+) M',
  );
  static final _spaceLine = RegExp(
    r'SpaceNeededForRestore: (\d+) MB\s*ContainerFreeSpace: (\d+) MB',
  );

  /// True when [log] shows the full-storage install failure, or the space
  /// check that the recovery uses to start the phone's cleanup.
  static bool isFullStorageFailure(String log) {
    final text = log.toLowerCase();
    return text.contains('failed preallocation due to space') ||
        (text.contains('install_splat') && text.contains('preallocation')) ||
        text.contains('enospc for upgrade install') ||
        text.contains('upgrade install failed(enospc)');
  }

  /// True when the phone's space check failed and its cleanup freed nothing.
  static bool cleanupFreedNothing(String log) {
    final check = readCleanup(log);
    return check != null &&
        check.freeAfterMb == check.freeBeforeMb &&
        check.dataAfterMb == check.dataBeforeMb;
  }

  /// Space-check result from an upgrade install, when the log has one.
  static ({
    int freeBeforeMb,
    int freeAfterMb,
    int dataBeforeMb,
    int dataAfterMb,
    int requiredMb,
  })?
  readCleanup(String log) {
    final match = RegExp(
      r'InitialFreeSpace:\s*(\d+)\s*MB\s*'
      r'FreeSpaceAfterCleanup:\s*(\d+)\s*'
      r'InitialDataVolumeUsage:\s*(\d+)\s*MB\s*'
      r'DataVolumeUsageAfterCleanup:\s*(\d+)\s*MB\s*'
      r'RequiredAdditionalSpace:\s*(\d+)\s*MB',
    ).firstMatch(log);
    if (match == null) return null;
    return (
      freeBeforeMb: int.parse(match.group(1)!),
      freeAfterMb: int.parse(match.group(2)!),
      dataBeforeMb: int.parse(match.group(3)!),
      dataAfterMb: int.parse(match.group(4)!),
      requiredMb: int.parse(match.group(5)!),
    );
  }

  /// Real Update cryptex size in MiB for [deviceClass], or the only Update
  /// size when the class is unknown and the IPSW has one size.
  static Future<int> cryptexSizeMib(
    String ipswPath, {
    String? deviceClass,
  }) async {
    final sizes = await updateCryptexSizes(ipswPath);
    if (sizes.isEmpty) {
      throw StateError(
        'This firmware has no update size for the system image, so the '
        'full-storage recovery does not apply.',
      );
    }
    if (deviceClass != null) {
      final match = sizes.entries
          .where((e) => e.key.toLowerCase() == deviceClass.toLowerCase())
          .firstOrNull;
      if (match != null) return match.value;
    }
    final unique = sizes.values.toSet();
    if (unique.length == 1) return unique.first;
    throw StateError(
      'This firmware lists several system-image sizes. Connect the iPhone '
      'so its model can be matched, or run the update once to record a log.',
    );
  }

  static Future<Map<String, int>> updateCryptexSizes(String ipswPath) async {
    final manifest = await _manifest(ipswPath);
    final sizes = <String, int>{};
    final identities = manifest['BuildIdentities'];
    if (identities is! List) return sizes;
    for (final identity in identities) {
      if (identity is! Map) continue;
      final info = identity['Info'];
      if (info is! Map) continue;
      if (info['RestoreBehavior'] != 'Update') continue;
      final size = info['Cryptex1,SystemOSSize'];
      if (size is! int) continue;
      sizes['${info['DeviceClass'] ?? 'unknown'}'] = size;
    }
    return sizes;
  }

  /// Size to declare, in MiB.
  ///
  /// The space check moves one-for-one with the size declared on the last
  /// attempt, even when that attempt declared the wrong size. The next size
  /// is the one that puts the check [targetExcessMb] past free space. The
  /// result stays above [realSizeMib], because the phone installs the real
  /// system image. With no space numbers, the size is real size +
  /// [testedOverdeclareMib].
  static int suggestSizeMib({
    required int realSizeMib,
    String? log,
    int extraMib = 0,
  }) {
    final numbers = log == null ? null : readSpaceNumbers(log);
    final fromLog = numbers == null
        ? null
        : numbers.declaredMib +
              (numbers.freeMb - numbers.neededMb) +
              targetExcessMb;
    final floor = realSizeMib + testedOverdeclareMib;
    final value = fromLog != null && fromLog > realSizeMib ? fromLog : floor;
    return value + extraMib;
  }

  /// Last space check in [log]: declared cryptex size, space needed, free space.
  static ({int declaredMib, int neededMb, int freeMb})? readSpaceNumbers(
    String log,
  ) {
    int? declared;
    ({int declaredMib, int neededMb, int freeMb})? result;
    final combined = RegExp('${_sizeLine.pattern}|${_spaceLine.pattern}');
    for (final match in combined.allMatches(log)) {
      if (match.group(1) != null) {
        declared = int.parse(match.group(1)!);
      } else if (declared != null) {
        result = (
          declaredMib: declared,
          neededMb: int.parse(match.group(2)!),
          freeMb: int.parse(match.group(3)!),
        );
      }
    }
    return result;
  }

  /// Newest `restore_*.log` in [directory], or null.
  static Future<String?> latestLog(String directory) async {
    final dir = Directory(directory);
    if (!dir.existsSync()) return null;
    final logs =
        dir
            .listSync()
            .whereType<File>()
            .where((f) => p.basename(f.path).startsWith('restore_'))
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));
    if (logs.isEmpty) return null;
    return logs.first.readAsString();
  }

  /// True when this idevicerestore binary understands the size override.
  static Future<bool> toolSupportsOverride(String executable) async {
    final bytes = await File(executable).readAsBytes();
    return String.fromCharCodes(bytes)
        .contains('IDEVICERESTORE_CRYPTEX_SIZE_MIB');
  }

  /// Copy of [ipswPath] whose Update identity declares [declaredMib].
  /// The original IPSW is left unchanged.
  static Future<String> prepareIpswCopy({
    required String ipswPath,
    required String destination,
    required int declaredMib,
    String? deviceClass,
  }) async {
    final dest = File(destination);
    await dest.parent.create(recursive: true);
    if (dest.existsSync()) dest.deleteSync();
    if (Platform.isMacOS) {
      final cloned = await Process.run('cp', ['-c', ipswPath, destination]);
      if (cloned.exitCode != 0) await File(ipswPath).copy(destination);
    } else {
      await File(ipswPath).copy(destination);
    }

    final manifest = await _manifest(destination);
    final identities = manifest['BuildIdentities'];
    if (identities is! List) {
      throw StateError('BuildManifest.plist has no BuildIdentities.');
    }
    var changed = 0;
    for (final identity in identities) {
      if (identity is! Map) continue;
      final info = identity['Info'];
      if (info is! Map) continue;
      if (info['RestoreBehavior'] != 'Update') continue;
      if (info['Cryptex1,SystemOSSize'] is! int) continue;
      final klass = '${info['DeviceClass'] ?? ''}';
      if (deviceClass != null &&
          klass.isNotEmpty &&
          klass.toLowerCase() != deviceClass.toLowerCase()) {
        continue;
      }
      info['Cryptex1,SystemOSSize'] = declaredMib;
      changed++;
    }
    if (changed == 0) {
      throw StateError(
        'No update identity in this firmware matched the connected iPhone.',
      );
    }
    await replaceZipEntry(
      destination,
      'BuildManifest.plist',
      Uint8List.fromList(utf8.encode(encodePlistXml(manifest))),
    );
    return destination;
  }

  static Future<Map<String, Object?>> _manifest(String ipswPath) async {
    final raf = await File(ipswPath).open();
    try {
      final bytes = await IpswManifestReader.extractEntry(
        FileByteSource(raf),
        'BuildManifest.plist',
      );
      final parsed = parsePlistBytes(bytes);
      if (parsed is Map<String, Object?>) return parsed;
      if (parsed is Map) {
        return parsed.map((k, v) => MapEntry('$k', v));
      }
      throw const FormatException('BuildManifest.plist is not a dictionary');
    } finally {
      await raf.close();
    }
  }
}
