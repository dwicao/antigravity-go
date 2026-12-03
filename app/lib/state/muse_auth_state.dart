import 'dart:async';

import 'package:agy_client/agy_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/muse_auth_service.dart';
import '../runtime/runtime_bridge.dart';
import '../runtime/runtime_models.dart';
import 'usage_state.dart';

final museAuthServiceProvider = Provider<MuseAuthService>(
  (ref) => MuseAuthService(),
);

final museAuthProvider =
    NotifierProvider<MuseAuthNotifier, MuseAuthStatus>(MuseAuthNotifier.new);

/// Auth state for the Muse Code subscription backend (`muse login`).
///
/// Independent from the Google/Antigravity [authProvider]: users can sign in
/// with a Muse Code Everyday Plan (or higher) and drive the same AI Agent
/// chat UI with subscription usage instead of Antigravity API usage.
class MuseAuthNotifier extends Notifier<MuseAuthStatus> {
  StreamSubscription<RuntimeEvent>? _sub;

  @override
  MuseAuthStatus build() {
    _sub?.cancel();
    _sub = RuntimeBridge.instance.events.listen((evt) {
      if (evt.kind == 'muse_auth_url' && evt.logLine != null) {
        final url = evt.logLine!.trim();
        state = state.copyWith(
          pendingBrowserUrl: url,
          awaitingApproval: true,
        );
        ref.read(museAuthServiceProvider).openBrowserUrl(url);
      } else if (evt.kind == 'muse_auth_completed') {
        Future.microtask(() async {
          await refresh(verifyWithCli: true);
          await ref.read(usageProvider.notifier).refreshFromRuntime();
        });
      } else if (evt.kind == 'muse_auth_error' && evt.logLine != null) {
        state = state.copyWith(
          awaitingApproval: false,
          errorMessage: evt.logLine,
        );
      }
    });
    ref.onDispose(() => _sub?.cancel());
    Future.microtask(_bootstrap);
    return const MuseAuthStatus.signedOut(initialized: false);
  }

  Future<void> _bootstrap() async {
    final svc = ref.read(museAuthServiceProvider);
    final cached = await svc.readCachedStatus();
    if (!ref.mounted) return;
    if (cached != null) {
      state = cached;
      await refresh(verifyWithCli: false);
      return;
    }
    await refresh(verifyWithCli: true);
  }

  Future<void> refresh({bool verifyWithCli = false}) async {
    final svc = ref.read(museAuthServiceProvider);
    final loaded = await svc.loadStatus(verifyWithCli: verifyWithCli);
    if (!ref.mounted) return;
    state = loaded.copyWith(initialized: true);
  }

  void markAuthenticatedFromTurn({String? email}) {
    if (state.isAuthenticated) return;
    final next = state.copyWith(
      isAuthenticated: true,
      initialized: true,
      email: email ?? state.email,
      displayName: email ?? state.displayName ?? 'Muse Subscription',
      awaitingApproval: false,
      errorMessage: null,
      lastAuthenticatedAt: DateTime.now(),
    );
    state = next;
    unawaited(ref.read(museAuthServiceProvider).cacheStatus(next));
    Future.microtask(() => refresh(verifyWithCli: false));
  }

  Future<void> startMuseLogin() async {
    state = state.copyWith(
      awaitingApproval: true,
      errorMessage: null,
    );
    await ref.read(museAuthServiceProvider).launchMuseLogin();
  }

  Future<void> saveMetaApiKey(String key) async {
    await ref.read(museAuthServiceProvider).saveMetaApiKey(key);
    await refresh();
  }

  Future<Map<String, dynamic>> probeUsage() {
    return ref.read(museAuthServiceProvider).probeUsage();
  }

  Future<Map<String, dynamic>> museStatus() {
    return ref.read(museAuthServiceProvider).museStatus();
  }

  Future<Map<String, dynamic>> runPreflight() async {
    try {
      return await RuntimeBridge.instance.museLoginPreflight();
    } catch (_) {
      return const {};
    }
  }

  Future<Map<String, dynamic>> runNetworkDiag() async {
    try {
      return await RuntimeBridge.instance.museNetworkDiag();
    } catch (_) {
      return const {};
    }
  }

  Future<Map<String, dynamic>> caBundleStatus() async {
    try {
      return await RuntimeBridge.instance.museCaBundleStatus();
    } catch (_) {
      return const {};
    }
  }

  Future<void> signOut() async {
    await ref.read(museAuthServiceProvider).signOut();
    if (!ref.mounted) return;
    state = const MuseAuthStatus.signedOut(initialized: true);
  }
}
