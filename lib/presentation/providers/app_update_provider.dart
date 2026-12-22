import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/update/app_update_service.dart';

enum AppUpdatePhase { idle, available, downloading, failed }

class AppUpdateState {
  const AppUpdateState({
    this.phase = AppUpdatePhase.idle,
    this.release,
    this.progress,
    this.error,
    this.dismissed = false,
  });

  final AppUpdatePhase phase;
  final AppRelease? release;
  final double? progress;
  final String? error;
  final bool dismissed;

  bool get visible =>
      !dismissed && release != null && phase != AppUpdatePhase.idle;

  AppUpdateState copyWith({
    AppUpdatePhase? phase,
    AppRelease? release,
    double? Function()? progress,
    String? Function()? error,
    bool? dismissed,
  }) => AppUpdateState(
    phase: phase ?? this.phase,
    release: release ?? this.release,
    progress: progress != null ? progress() : this.progress,
    error: error != null ? error() : this.error,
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

  /// Checks GitHub for a newer Windows release. Failures stay quiet.
  Future<void> check() async {
    if (kIsWeb || kDebugMode || !Platform.isWindows) return;
    if (state.phase == AppUpdatePhase.downloading) return;
    try {
      final release = await ref
          .read(appUpdateServiceProvider)
          .availableUpdate();
      if (release == null) return;
      state = AppUpdateState(phase: AppUpdatePhase.available, release: release);
    } on Object {
      // A missed check is not worth interrupting startup.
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
