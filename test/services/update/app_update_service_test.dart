import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hk_ipsw_manager/core/branding.dart';
import 'package:hk_ipsw_manager/services/update/app_update_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('the version shown in the app is the version the release publishes', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final published = RegExp(
      r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
      multiLine: true,
    ).firstMatch(pubspec)?.group(1);
    expect(published, Branding.version);
  });

  test('a higher version is newer, and a rebuilt same version is too', () {
    const release = AppRelease(
      version: '3.1.0',
      build: 6,
      commit: 'bbb',
      downloadUrl: 'https://example.test/app.zip',
      sha256: 'abc',
    );
    expect(
      AppUpdateService.isNewer(
        release,
        currentVersion: '3.0.0',
        currentCommit: 'aaa',
      ),
      isTrue,
    );
    expect(
      AppUpdateService.isNewer(
        release,
        currentVersion: '3.1.0',
        currentCommit: 'aaa',
      ),
      isTrue,
    );
    expect(
      AppUpdateService.isNewer(
        release,
        currentVersion: '3.1.0',
        currentCommit: 'bbb',
      ),
      isFalse,
    );
    expect(
      AppUpdateService.isNewer(
        release,
        currentVersion: '3.1.0',
        currentCommit: '',
      ),
      isTrue,
    );
    expect(
      AppUpdateService.isNewer(
        release,
        currentVersion: '3.2.0',
        currentCommit: 'aaa',
      ),
      isFalse,
    );
  });

  test(
    'the newest app release is read and device-tool releases are skipped',
    () async {
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/releases')) {
          return http.Response(
            jsonEncode([
              {
                'draft': false,
                'prerelease': false,
                'assets': [
                  {'name': 'hk-tools-windows-device-tools.zip'},
                ],
              },
              {
                'draft': false,
                'prerelease': false,
                'assets': [
                  {
                    'name': 'hk-tools-update.json',
                    'browser_download_url':
                        'https://example.test/hk-tools-update.json',
                  },
                  {
                    'name': 'HK-Tools-3.1.0-windows.zip',
                    'browser_download_url': 'https://example.test/app.zip',
                  },
                ],
              },
            ]),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'version': '3.1.0',
            'build': 6,
            'commit': 'ccc',
            'asset': 'HK-Tools-3.1.0-windows.zip',
            'sha256': 'deadbeef',
          }),
          200,
        );
      });
      final release = await AppUpdateService(client: client).latestRelease();
      expect(release?.version, '3.1.0');
      expect(release?.downloadUrl, 'https://example.test/app.zip');
      expect(release?.sha256, 'deadbeef');
    },
  );
}
