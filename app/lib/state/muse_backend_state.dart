import 'package:agy_client/agy_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Which CLI backend drives AI Agent turns.
enum AgentBackend { antigravity, muse }

class MuseBackendState {
  const MuseBackendState({
    this.backend = AgentBackend.antigravity,
    this.museModelId = 'muse-spark-1.3',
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
          prefs.getString(_modelKey) ?? 'muse-spark-1.3';
      final effortRaw = prefs.getString(_effortKey);
      state = MuseBackendState(
        backend: backendRaw == 'muse'
            ? AgentBackend.muse
            : AgentBackend.antigravity,
        museModelId: modelId.isNotEmpty ? modelId : 'muse-spark-1.3',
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
