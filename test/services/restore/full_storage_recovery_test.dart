import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/core/utils/plist_xml.dart';
import 'package:hk_ipsw_manager/services/repository/ipsw_manifest_reader.dart';
import 'package:hk_ipsw_manager/services/restore/full_storage_recovery.dart';
import 'package:hk_ipsw_manager/services/restore/ipsw_entry_replace.dart';
import 'package:path/path.dart' as p;

import '../repository/fake_ipsw.dart';

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('hk_full_'));
  tearDown(() => tmp.delete(recursive: true));

  test('suggests the published size from a failed restore log', () {
    const log = '''
ramrod_splat_get_total_cryptex_size: Size of Cryptex1,SystemOS is 5752 MB
SpaceNeededForRestore: 6040 MB ContainerFreeSpace: 6634 MB
Transfer: Failed preallocation due to space. No hope in this succeeding, bailing.
CHECKPOINT FAILURE:(FAILURE:100) install_splat [0]D(failed to install splat)
''';
    expect(FullStorageRecovery.isFullStorageFailure(log), isTrue);
    final numbers = FullStorageRecovery.readSpaceNumbers(log);
    expect(numbers?.declaredMib, 5752);
    expect(numbers?.neededMb, 6040);
    expect(numbers?.freeMb, 6634);
    // 5752 + (6634 - 6040) + 150 = 6496
    expect(
      FullStorageRecovery.suggestSizeMib(realSizeMib: 5752, log: log),
      6496,
    );
    expect(
      FullStorageRecovery.suggestSizeMib(realSizeMib: 5752),
      5752 + FullStorageRecovery.testedOverdeclareMib,
    );
  });

  test('a declared size stays larger than this firmware', () {
    const previousRecovery = '''
Declaring Cryptex1,SystemOSSize as 6938 MiB
Size of Cryptex1,SystemOS is 6938 MB
SpaceNeededForRestore: 7218 MB ContainerFreeSpace: 6600 MB
Upgrade Install failed(ENOSPC) TotalSpace: 122070 MB InitialFreeSpace: 6600 MB FreeSpaceAfterCleanup: 6600 InitialDataVolumeUsage: 1112 MB DataVolumeUsageAfterCleanup: 1112 MB RequiredAdditionalSpace: 618 MB
''';
    // 6938 + (6600 - 7218) + 150 = 6470
    expect(
      FullStorageRecovery.suggestSizeMib(
        realSizeMib: 6190,
        log: previousRecovery,
      ),
      6470,
    );
    expect(FullStorageRecovery.isFullStorageFailure(previousRecovery), isTrue);
    expect(FullStorageRecovery.cleanupFreedNothing(previousRecovery), isTrue);
    const otherFirmware = '''
Size of Cryptex1,SystemOS is 4365 MB
SpaceNeededForRestore: 8000 MB ContainerFreeSpace: 6200 MB
''';
    expect(
      FullStorageRecovery.suggestSizeMib(realSizeMib: 6190, log: otherFirmware),
      6190 + FullStorageRecovery.testedOverdeclareMib,
    );
    const tight = '''
Size of Cryptex1,SystemOS is 6190 MB
SpaceNeededForRestore: 8000 MB ContainerFreeSpace: 6100 MB
''';
    expect(
      FullStorageRecovery.suggestSizeMib(realSizeMib: 6190, log: tight),
      6190 + FullStorageRecovery.testedOverdeclareMib,
    );
  });

  test('a working IPSW copy declares the larger update size', () async {
    final source = await writeFakeIpsw(
      p.join(tmp.path, 'phone.ipsw'),
      version: '27.0.1',
      build: '24A446',
      productTypes: ['iPhone16,1'],
      zip64: true,
      paddingBytes: 9 * 1024 * 1024,
    );
    final manifest = <String, Object?>{
      'BuildIdentities': [
        <String, Object?>{
          'Info': <String, Object?>{
            'DeviceClass': 'd73ap',
            'RestoreBehavior': 'Update',
            'Cryptex1,SystemOSSize': 5752,
          },
        },
      ],
      'ProductBuildVersion': '24A446',
      'ProductVersion': '27.0.1',
      'SupportedProductTypes': ['iPhone16,1'],
    };
    await replaceZipEntry(
      source.path,
      'BuildManifest.plist',
      Uint8List.fromList(utf8.encode(encodePlistXml(manifest))),
    );
    expect(
      await FullStorageRecovery.cryptexSizeMib(
        source.path,
        deviceClass: 'd73ap',
      ),
      5752,
    );

    final declared = await FullStorageRecovery.prepareIpswCopy(
      ipswPath: source.path,
      destination: p.join(tmp.path, 'declared.ipsw'),
      declaredMib: 6500,
      deviceClass: 'D73AP',
    );
    expect(
      await FullStorageRecovery.cryptexSizeMib(declared, deviceClass: 'd73ap'),
      6500,
    );
    // The repository IPSW keeps its original size.
    expect(
      await FullStorageRecovery.cryptexSizeMib(
        source.path,
        deviceClass: 'd73ap',
      ),
      5752,
    );
    final info = await IpswManifestReader.readFile(declared);
    expect(info.productVersion, '27.0.1');
  });
}
