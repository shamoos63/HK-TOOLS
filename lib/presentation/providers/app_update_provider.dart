import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/update/app_update_service.dart';

enum AppUpdatePhase { idle, checking, available, downloading, failed }

class AppUpdateState {
  const AppUpdateState({
    this.phase = AppUpdatePhase.idle,
    this.release,
    this.progress,
    this.error,
    this.notice,
    this.dismissed = false,
  });

  final AppUpdatePhase phase;
  final AppRelease? release;
  final double? progress;
  final String? error;

  /// English source text shown under the sidebar check button.
  final String? notice;
  final bool dismissed;

  bool get visible =>
      !dismissed && release != null && phase != AppUpdatePhase.idle;

  AppUpdateState copyWith({
    AppUpdatePhase? phase,
    AppRelease? release,
    double? Function()? progress,
    String? Function()? error,
    String? Function()? notice,
    bool? dismissed,
  }) => AppUpdateState(
    phase: phase ?? this.phase,
    release: release ?? this.release,
    progress: progress != null ? progress() : this.progress,
    error: error != null ? error() : this.error,
    notice: notice != null ? notice() : this.notice,
    dismissed: dismissed ?? this.dismissed,
  );
}

final appUpdateServiceProvider = Provider<AppUpdateService>(
  (ref) => AppUpdateService(),
);

final appUpdateProvider = NotifierProvider<AppUpdateController, AppUpdateState>(
  AppUpdateController.new,
);

class AppUpdateController extends Notifier<AppUpdateState> {
  @override
  AppUpdateState build() => const AppUpdateState();

  /// Checks GitHub for a newer Windows release.
  ///
  /// The startup check stays quiet and runs only in a Windows release build.
  /// [manual] is the sidebar button: it runs everywhere and reports the result.
  Future<void> check({bool manual = false}) async {
    if (kIsWeb) return;
    if (!manual && (kDebugMode || !Platform.isWindows)) return;
    if (state.phase == AppUpdatePhase.downloading ||
        state.phase == AppUpdatePhase.checking) {
      return;
    }
    if (manual) {
      state = const AppUpdateState(phase: AppUpdatePhase.checking);
    }
    try {
      final release = await ref.read(appUpdateServiceProvider).latestRelease();
      final installed = await AppUpdateService.installedIdentity();
      final newer =
          release != null &&
          AppUpdateService.isNewer(
            release,
            currentVersion: installed.version,
            currentCommit: installed.commit,
            currentBuild: installed.build,
          );
      if (newer) {
        state = AppUpdateState(
          phase: AppUpdatePhase.available,
          release: release,
        );
        return;
      }
      if (!manual) return;
      state = AppUpdateState(
        notice: release == null
            ? 'No published update was found.'
            : "You're up to date.",
      );
    } on Object {
      // A missed startup check is not worth interrupting launch.
      if (!manual) return;
      state = const AppUpdateState(
        phase: AppUpdatePhase.failed,
        notice: 'Could not check for updates.',
      );
    }
  }

  void dismiss() => state = state.copyWith(dismissed: true);

  Future<void> install() async {
    final release = state.release;
    if (release == null || state.phase == AppUpdatePhase.downloading) return;
    state = state.copyWith(
      phase: AppUpdatePhase.downloading,
      progress: () => 0,
      error: () => null,
    );
    try {
      await ref
          .read(appUpdateServiceProvider)
          .downloadAndInstall(
            release,
            onProgress: (f) => state = state.copyWith(progress: () => f),
          );
      // Give the updater a moment to start before this process releases
      // the install folder.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      exit(0);
    } on Object catch (e) {
      state = state.copyWith(
        phase: AppUpdatePhase.failed,
        error: () => '$e',
        progress: () => null,
      );
    }
  }
}
