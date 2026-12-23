import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/branding.dart';

/// A Windows build published by the repository's Windows release workflow.
class AppRelease {
  const AppRelease({
    required this.version,
    required this.build,
    required this.commit,
    required this.downloadUrl,
    required this.sha256,
  });

  final String version;
  final int build;
  final String commit;
  final String downloadUrl;
  final String sha256;
}

/// Commit this build was made from. Empty for a local build.
const appCommit = String.fromEnvironment('HK_APP_COMMIT');

/// Published Windows builds.
final appReleasesPage = Uri.parse(
  'https://github.com/shamoos63/HK-TOOLS/releases',
);

/// Looks up the newest Windows release and installs it over this copy.
class AppUpdateService {
  AppUpdateService({http.Client? client, this.repo = 'shamoos63/HK-TOOLS'})
    : _client = client ?? http.Client();

  final http.Client _client;
  final String repo;

  /// The published release when it is newer than this copy, otherwise null.
  Future<AppRelease?> availableUpdate({
    String currentVersion = Branding.version,
    String currentCommit = appCommit,
  }) async {
    final release = await latestRelease();
    if (release == null) return null;
    if (isNewer(
      release,
      currentVersion: currentVersion,
      currentCommit: currentCommit,
    )) {
      return release;
    }
    return null;
  }

  Future<AppRelease?> latestRelease() async {
    final res = await _client
        .get(
          Uri.https('api.github.com', '/repos/$repo/releases', {
            'per_page': '100',
          }),
          headers: const {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'HK-Tools',
          },
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw HttpException('GitHub returned ${res.statusCode}.');
    }
    final releases = (jsonDecode(res.body) as List)
        .cast<Map<String, dynamic>>();
    for (final release in releases) {
      if (release['draft'] == true || release['prerelease'] == true) continue;
      final parsed = await _readRelease(release);
      if (parsed != null) return parsed;
    }
    return null;
  }

  /// `true` when [release] should replace the running copy.
  static bool isNewer(
    AppRelease release, {
    required String currentVersion,
    required String currentCommit,
  }) {
    final order = compareVersions(release.version, currentVersion);
    if (order > 0) return true;
    if (order < 0) return false;
    // Same marketing version. A later push rebuilds that version, so the
    // published commit is what decides. A copy with no commit stamp is not
    // the published build: local runs and older installs that missed the
    // stamp would otherwise be told they are current.
    if (release.commit.isEmpty) return false;
    if (currentCommit.isEmpty) return true;
    return release.commit != currentCommit;
  }

  /// Negative when [a] is older than [b].
  static int compareVersions(String a, String b) {
    List<int> parts(String v) => [
      for (final piece in v.split('+').first.split('.'))
        int.tryParse(piece) ?? 0,
    ];
    final left = parts(a);
    final right = parts(b);
    final n = left.length > right.length ? left.length : right.length;
    for (var i = 0; i < n; i++) {
      final l = i < left.length ? left[i] : 0;
      final r = i < right.length ? right[i] : 0;
      if (l != r) return l.compareTo(r);
    }
    return 0;
  }

  Future<AppRelease?> _readRelease(Map<String, dynamic> release) async {
    final assets = (release['assets'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final manifest = assets
        .where((a) => a['name'] == 'hk-tools-update.json')
        .firstOrNull;
    if (manifest == null) return null;
    final manifestUrl = manifest['browser_download_url'] as String?;
    if (manifestUrl == null) return null;
    final body = await _client
        .get(Uri.parse(manifestUrl), headers: const {'User-Agent': 'HK-Tools'})
        .timeout(const Duration(seconds: 20));
    if (body.statusCode != 200) return null;
    final json = jsonDecode(body.body) as Map<String, dynamic>;
    final assetName = json['asset'] as String?;
    final sha = (json['sha256'] as String?)?.toLowerCase();
    final version = json['version'] as String?;
    if (assetName == null || sha == null || version == null) return null;
    final zip = assets.where((a) => a['name'] == assetName).firstOrNull;
    final url = zip?['browser_download_url'] as String?;
    if (url == null) return null;
    return AppRelease(
      version: version,
      build: (json['build'] as num?)?.toInt() ?? 0,
      commit: json['commit'] as String? ?? '',
      downloadUrl: url,
      sha256: sha,
    );
  }

  /// Downloads [release], checks its SHA-256, and starts the updater.
  /// The caller then exits so the running files can be replaced.
  Future<void> downloadAndInstall(
    AppRelease release, {
    void Function(double fraction)? onProgress,
  }) async {
    if (!Platform.isWindows) {
      throw StateError('Updates install on Windows.');
    }
    final dir = Directory(p.join(Directory.systemTemp.path, 'hk-tools-update'))
      ..createSync(recursive: true);
    final zip = File(p.join(dir.path, 'update.zip'));
    final req = http.Request('GET', Uri.parse(release.downloadUrl))
      ..headers['User-Agent'] = 'HK-Tools';
    final res = await _client.send(req).timeout(const Duration(minutes: 10));
    if (res.statusCode != 200) {
      throw HttpException('Download failed (${res.statusCode}).');
    }
    final total = res.contentLength ?? 0;
    var received = 0;
    final sink = zip.openWrite();
    try {
      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call(received / total);
      }
    } finally {
      await sink.close();
    }
    final digest = sha256.convert(await zip.readAsBytes()).toString();
    if (digest != release.sha256) {
      zip.deleteSync();
      throw StateError('The update download did not match its checksum.');
    }

    final exe = Platform.resolvedExecutable;
    final dest = p.dirname(exe);
    final script = File(p.join(dir.path, 'apply-update.ps1'));
    await script.writeAsString('''
param()
\$ErrorActionPreference = 'Stop'
Wait-Process -Id $pid -Timeout 90 -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1
\$stage = Join-Path \$env:TEMP 'hk-tools-update\\stage'
if (Test-Path \$stage) { Remove-Item \$stage -Recurse -Force }
Expand-Archive -LiteralPath '${_ps(zip.path)}' -DestinationPath \$stage -Force
Copy-Item -Path (Join-Path \$stage '*') -Destination '${_ps(dest)}' -Recurse -Force
Start-Process -FilePath '${_ps(exe)}'
''');
    await Process.start('powershell.exe', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
    ], mode: ProcessStartMode.detached);
  }

  static String _ps(String value) => value.replaceAll("'", "''");
}
