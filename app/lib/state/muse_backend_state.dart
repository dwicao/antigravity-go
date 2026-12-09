import 'dart:async';

import 'package:agy_client/agy_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../runtime/runtime_bridge.dart';
import '../runtime/runtime_models.dart';

/// Which CLI backend drives AI Agent turns.
enum AgentBackend { antigravity, muse }

class MuseBackendState {
  const MuseBackendState({
    this.backend = AgentBackend.antigravity,
    this.museModelId = 'muse-ember-1.1',
    this.museEffort = MuseEffort.high,
  });

  final AgentBackend backend;
  final String museModelId;
  final MuseEffort museEffort;

  bool get isMuse => backend == AgentBackend.muse;

  MuseBackendState copyWith({
    AgentBackend? backend,
    String? museModelId,
    MuseEffort? museEffort,
  }) {
    return MuseBackendState(
      backend: backend ?? this.backend,
      museModelId: museModelId ?? this.museModelId,
      museEffort: museEffort ?? this.museEffort,
    );
  }
}

final museBackendProvider =
    NotifierProvider<MuseBackendNotifier, MuseBackendState>(
  MuseBackendNotifier.new,
);

/// Install status of the on-device `muse` binary (separate from the `agy`
/// runtime: Muse ships its own ~400MB static binary via Meta's release channel).
class MuseInstallState {
  const MuseInstallState({
    this.installed = false,
    this.phase = 'uninstalled',
    this.progress = 0.0,
    this.message = 'Not installed',
    this.errorMessage,
    this.museVersion,
    this.binaryPath,
    this.busy = false,
  });

  final bool installed;
  final String phase;
  final double progress;
  final String message;
  final String? errorMessage;
  final String? museVersion;
  final String? binaryPath;
  final bool busy;

  MuseInstallState copyWith({
    bool? installed,
    String? phase,
    double? progress,
    String? message,
    String? errorMessage,
    bool clearError = false,
    String? museVersion,
    String? binaryPath,
    bool? busy,
  }) {
    return MuseInstallState(
      installed: installed ?? this.installed,
      phase: phase ?? this.phase,
      progress: progress ?? this.progress,
      message: message ?? this.message,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      museVersion: museVersion ?? this.museVersion,
      binaryPath: binaryPath ?? this.binaryPath,
      busy: busy ?? this.busy,
    );
  }
}

final museInstallProvider =
    NotifierProvider<MuseInstallNotifier, MuseInstallState>(
  MuseInstallNotifier.new,
);

class MuseBackendNotifier extends Notifier<MuseBackendState> {
  static const _backendKey = 'agy_agent_backend';
  static const _modelKey = 'muse_model_id';
  static const _effortKey = 'muse_effort';

  @override
  MuseBackendState build() {
    Future.microtask(_load);
    return const MuseBackendState();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted) return;
      final backendRaw = prefs.getString(_backendKey);
      final modelId =
          prefs.getString(_modelKey) ?? 'muse-ember-1.1';
      final effortRaw = prefs.getString(_effortKey);
      state = MuseBackendState(
        backend: backendRaw == 'muse'
            ? AgentBackend.muse
            : AgentBackend.antigravity,
        museModelId: modelId.isNotEmpty ? modelId : 'muse-ember-1.1',
        museEffort: MuseEffort.fromString(effortRaw ?? 'high'),
      );
    } catch (_) {}
  }

  Future<void> setBackend(AgentBackend backend) async {
    state = state.copyWith(backend: backend);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _backendKey,
        backend == AgentBackend.muse ? 'muse' : 'antigravity',
      );
    } catch (_) {}
  }

  Future<void> setModel(String modelId) async {
    final trimmed = modelId.trim();
    if (trimmed.isEmpty) return;
    state = state.copyWith(museModelId: trimmed);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_modelKey, trimmed);
    } catch (_) {}
  }

  Future<void> setEffort(MuseEffort effort) async {
    state = state.copyWith(museEffort: effort);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_effortKey, effort.cliValue);
    } catch (_) {}
  }
}

class MuseInstallNotifier extends Notifier<MuseInstallState> {
  StreamSubscription<RuntimeEvent>? _sub;

  @override
  MuseInstallState build() {
    _sub?.cancel();
    _sub = RuntimeBridge.instance.events.listen((evt) {
      if (!ref.mounted) return;
      if (evt.kind == 'muse_status' && evt.museStatus != null) {
        _applyStatusMap(evt.museStatus!);
      }
    });
    ref.onDispose(() => _sub?.cancel());
    Future.microtask(refresh);
    return const MuseInstallState();
  }

  void _applyStatusMap(Map<String, dynamic> m) {
    state = state.copyWith(
      installed: m['installed'] == true,
      phase: m['phase']?.toString() ?? state.phase,
      progress: (m['installProgress'] as num?)?.toDouble() ?? state.progress,
      message: m['statusMessage']?.toString() ?? state.message,
      errorMessage: m['errorMessage']?.toString(),
      clearError: m['errorMessage'] == null,
      museVersion: m['museVersion']?.toString() ?? state.museVersion,
      binaryPath: m['binaryPath']?.toString() ?? state.binaryPath,
      busy: (m['phase']?.toString() ?? state.phase) == 'installing',
    );
  }

  Future<void> refresh() async {
    try {
      final m = await RuntimeBridge.instance.museStatus();
      if (!ref.mounted) return;
      _applyStatusMap(m);
      if (state.phase != 'installing') {
        state = state.copyWith(busy: false);
      }
    } catch (_) {}
  }

  Future<void> install({String? channel}) async {
    if (state.busy || state.phase == 'installing') return;
    state = state.copyWith(
      busy: true,
      phase: 'installing',
      progress: 0.0,
      clearError: true,
    );
    try {
      await RuntimeBridge.instance.museInstallRuntime(channel: channel);
    } catch (_) {
      if (ref.mounted) {
        await refresh();
      }
    }
  }
}
