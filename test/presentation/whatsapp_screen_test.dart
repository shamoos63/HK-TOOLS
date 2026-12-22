import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/core/theme/hud_theme.dart';
import 'package:hk_ipsw_manager/presentation/providers/core_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/device_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/whatsapp_backup_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/whatsapp_providers.dart';
import 'package:hk_ipsw_manager/presentation/screens/whatsapp/whatsapp_screen.dart';
import 'package:hk_ipsw_manager/services/device/contacts_service.dart';
import 'package:hk_ipsw_manager/services/whatsapp/wa_parser.dart';

void main() {
  Future<void> show(WidgetTester tester, ProviderContainer container) async {
    tester.view.physicalSize = const Size(1180, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: HudTheme.dark(),
          home: const Scaffold(body: WhatsAppScreen()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('empty state until a backup is chosen', (tester) async {
    await show(
      tester,
      ProviderContainer(
        overrides: [appSupportDirProvider.overrideWithValue('/tmp/hk_support')],
      ),
    );
    expect(find.text('Backup'), findsOneWidget);
    expect(find.text('Key file'), findsNothing); // only for encrypted backups
    // The chats are on their own page, empty until a source is chosen.
    await tester.tap(find.text('Preview'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Nothing to preview yet'), findsOneWidget);
    await tester.tap(find.text('Go to Move & restore'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Backup'), findsOneWidget);
  });

  testWidgets('iPhone / backup source works without a connected iPhone', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        appSupportDirProvider.overrideWithValue('/tmp/hk_support'),
        downloadsDirProvider.overrideWithValue('/tmp/hk_downloads'),
        devicesProvider.overrideWith(_NoDevices.new), // no polling timer
        waAllBackupsProvider.overrideWith((ref) async => const []),
      ],
    );
    await show(tester, container);
    container.read(waSourceModeProvider.notifier).set(WaSourceMode.iphone);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('No iPhone connected'), findsOneWidget);
    expect(find.text('Choose backup folder…'), findsOneWidget);
  });

  testWidgets('shows chats and messages once inputs are ready', (tester) async {
    final container = ProviderContainer(
      overrides: [
        appSupportDirProvider.overrideWithValue('/tmp/hk_support'),
        downloadsDirProvider.overrideWithValue('/tmp/hk_downloads'),
        // The loaded backup now shows a "Move to iPhone" card that lists
        // connected iPhones; stub devices so no polling timer runs.
        devicesProvider.overrideWith(_NoDevices.new),
        // Override only the async archive; a plain .db path makes inputs ready.
        waArchiveProvider.overrideWith(
          (ref) async => WaParser.parseFile('test/fixtures/wa_msgstore.db'),
        ),
      ],
    );
    await show(tester, container);
    container
        .read(waInputsProvider.notifier)
        .setDb('test/fixtures/wa_msgstore.db');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    // A file backup can now be moved onto an iPhone from here.
    expect(find.text('Move the chats to an iPhone'), findsOneWidget);
    await tester.tap(find.text('Preview (2 chats)'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('2 chats · 4 messages'), findsOneWidget);
    expect(find.text('Family Group'), findsWidgets);
    expect(find.text('Export HTML'), findsOneWidget);

    await tester.tap(find.text('+15551234567').first);
    await tester.pump();
    expect(find.text('Hello from Android'), findsOneWidget);
    expect(find.text('Reply from me'), findsOneWidget);
  });

  testWidgets('a WhatsApp backup can be deleted from the list', (tester) async {
    final dir = Directory.systemTemp.createTempSync('hk_wa_backup_');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    File('${dir.path}/Info.plist').writeAsStringSync('backup');
    final source = ContactsSource(
      directory: dir.path,
      origin: 'HK Tools',
      deviceName: 'Test iPhone',
    );
    final container = ProviderContainer(
      overrides: [
        appSupportDirProvider.overrideWithValue('/tmp/hk_support'),
        downloadsDirProvider.overrideWithValue('/tmp/hk_downloads'),
        devicesProvider.overrideWith(_NoDevices.new),
        waAllBackupsProvider.overrideWith((ref) async => [source]),
      ],
    );
    await show(tester, container);
    container.read(waSourceModeProvider.notifier).set(WaSourceMode.iphone);
    await tester.pump();
    await tester.pump();
    expect(find.text('Test iPhone'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete this backup'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text('Delete the backup of Test iPhone?'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'DELETE');
    await tester.pump();
    await tester.tap(find.text('Delete backup'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(dir.existsSync(), isFalse);
  });
}

class _NoDevices extends DevicesController {
  @override
  DevicesState build() => const DevicesState();
}
