import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/core/theme/hud_theme.dart';
import 'package:hk_ipsw_manager/domain/entities/ios_device.dart';
import 'package:hk_ipsw_manager/presentation/providers/core_providers.dart';
import 'package:hk_ipsw_manager/presentation/screens/devices/restore_full_storage_card.dart';

void main() {
  testWidgets('firmware tab explains full storage recovery', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appSupportDirProvider.overrideWithValue('/tmp/hk_support')],
        child: MaterialApp(
          theme: HudTheme.dark(),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: FullStorageRecoveryCard(
              device: ConnectedDevice(
                id: 'ecid:1',
                mode: DeviceMode.recovery,
                connection: DeviceConnection.usb,
                ecid: 1,
                productType: 'iPhone16,1',
              ),
              ipswPath: null,
              ipswVersion: null,
              signed: null,
              downgrade: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Full storage recovery'), findsOneWidget);
    expect(find.text('When to use it'), findsOneWidget);
    expect(find.text('How it works'), findsOneWidget);
    expect(find.text('How to recover'), findsOneWidget);
    expect(find.text('Recover without erasing'), findsOneWidget);
    expect(
      find.textContaining('Failed preallocation due to space'),
      findsOneWidget,
    );
  });
}
