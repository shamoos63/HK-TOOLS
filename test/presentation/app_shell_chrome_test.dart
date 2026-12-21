import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/core/theme/hud_theme.dart';
import 'package:hk_ipsw_manager/domain/entities/app_settings.dart';
import 'package:hk_ipsw_manager/presentation/providers/app_store_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/catalog_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/core_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/device_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/ipa_library_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/repository_providers.dart';
import 'package:hk_ipsw_manager/presentation/providers/ui_providers.dart';
import 'package:hk_ipsw_manager/presentation/shell/app_shell.dart';
import 'package:hk_ipsw_manager/presentation/shell/window_chrome.dart';
import 'package:hk_ipsw_manager/services/appstore/app_store_service.dart';
import 'package:hk_ipsw_manager/services/appstore/ipa_library.dart';
import 'package:hk_ipsw_manager/services/catalog/catalog_index.dart';

class _Settings extends SettingsController {
  @override
  AppSettings build() => const AppSettings(
    targetDirectory: '/tmp/hk_repo',
    checkToolsAtStartup: false,
  );
}

class _Devices extends DevicesController {
  @override
  DevicesState build() => const DevicesState();
}

class _Library extends IpaLibraryController {
  @override
  Future<List<IpaInfo>> build() async => const [];
}

class _Repo extends RepositoryController {
  @override
  RepositoryState build() => const RepositoryState();
}

class _Account extends StoreAccountController {
  @override
  Future<StoreAccount?> build() async => null;
}

void main() {
  setUp(() => debugForceWindowChrome = true);
  tearDown(() => debugForceWindowChrome = null);

  testWidgets('window buttons stay visible on every section', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [
        appSupportDirProvider.overrideWithValue('/tmp/hk_support'),
        downloadsDirProvider.overrideWithValue('/tmp/hk_downloads'),
        settingsProvider.overrideWith(_Settings.new),
        devicesProvider.overrideWith(_Devices.new),
        catalogIndexProvider.overrideWithValue(CatalogIndex.empty),
        repositoryProvider.overrideWith(_Repo.new),
        ipaLibraryProvider.overrideWith(_Library.new),
        libraryListingsProvider.overrideWith((ref) async => const {}),
        appStoreToolMissingProvider.overrideWithValue(true),
        storeAccountProvider.overrideWith(_Account.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: HudTheme.dark(), home: const AppShell()),
      ),
    );
    await tester.pump();
    tester.takeException();
    await tester.pump(const Duration(milliseconds: 50));
    tester.takeException();

    Future<void> expectButtons() async {
      for (final tip in ['Minimize', 'Maximize', 'Close']) {
        expect(find.byTooltip(tip), findsOneWidget);
      }
    }

    await expectButtons();
    // These sections used to collapse the header, which hid the window buttons.
    for (final section in [
      AppSection.whatsapp,
      AppSection.appStore,
      AppSection.ipaLibrary,
      AppSection.settings,
      AppSection.devices,
    ]) {
      container.read(sectionProvider.notifier).set(section);
      await tester.pump();
      tester.takeException();
      await tester.pump(const Duration(milliseconds: 280));
      tester.takeException();
      await expectButtons();
    }
  });
}
