import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/services/device/backup_insight.dart';

void main() {
  test('Find My restore errors are explained in plain language', () {
    final failure = BackupInsight.explain([
      'Starting Restore',
      'ERROR: MBErrorDomain/208 - Find My iPhone must be disabled.',
    ], restore: true);
    expect(failure.title, 'Find My is on');
    expect(failure.message, contains('Find My'));
    expect(failure.tips, isNotEmpty);
  });

  test('backup progress names the copying step', () {
    final phase = BackupInsight.phase([
      'Starting backup',
      '[====] 42% Finished',
    ], restore: false);
    expect(phase.title, 'Copying from the iPhone');
  });

  test('restore progress names the restore step', () {
    final phase = BackupInsight.phase([
      'Starting Restore',
      '[====] 10% Finished',
    ], restore: true);
    expect(phase.title, 'Restoring to the iPhone');
  });
}
