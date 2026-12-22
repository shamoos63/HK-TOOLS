import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/core/theme/hud_theme.dart';
import 'package:hk_ipsw_manager/domain/entities/download_task.dart';
import 'package:hk_ipsw_manager/presentation/providers/app_update_provider.dart';
import 'package:hk_ipsw_manager/presentation/providers/catalog_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/device_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/download_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/ipa_library_providers.dart';
import 'package:hk_ipsw_manager/presentation/shell/sidebar.dart';
import 'package:hk_ipsw_manager/services/appstore/ipa_library.dart';
import 'package:hk_ipsw_manager/services/catalog/catalog_index.dart';
import 'package:hk_ipsw_manager/services/update/app_update_service.dart';

class _Devices extends DevicesController {
  @override
  DevicesState build() => const DevicesState();
}

class _Library extends IpaLibraryController {
  @override
  Future<List<IpaInfo>> build() async => const [];
}

class _Catalog extends CatalogController {
  @override
  Future<CatalogState> build() async => CatalogState(index: CatalogIndex.empty);
}

class _Updates extends AppUpdateService {
  @override
  Future<AppRelease?> latestRelease() async => null;
}

void main() {
  testWidgets('check for update sits above the author credit', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [
        devicesProvider.overrideWith(_Devices.new),
        catalogProvider.overrideWith(_Catalog.new),
        downloadTasksProvider.overrideWith(
          (ref) => Stream.value(const <DownloadTask>[]),
        ),
        ipaLibraryProvider.overrideWith(_Library.new),
        libraryListingsProvider.overrideWith((ref) async => const {}),
        appUpdateServiceProvider.overrideWithValue(_Updates()),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: HudTheme.dark(),
          home: const Scaffold(body: Sidebar()),
        ),
      ),
    );
    await tester.pump();

    final button = find.text('Check for update');
    final credit = find.textContaining('Made by');
    expect(button, findsOneWidget);
    expect(credit, findsOneWidget);
    expect(
      tester.getTopLeft(button).dy,
      lessThan(tester.getTopLeft(credit).dy),
    );

    await tester.tap(button);
    await tester.pump();
    await tester.pump();
    expect(find.text('No published update was found.'), findsOneWidget);
  });
}
