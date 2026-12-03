import 'dart:convert';

import 'package:agy_client/agy_client.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/muse_auth_service.dart';
import '../remote/ssh_agy_runner.dart';
import '../runtime/runtime_bridge.dart';
import 'auth_state.dart';
import 'hosts_state.dart';
import 'muse_auth_state.dart';
import 'muse_backend_state.dart';
import 'settings_state.dart';

final usageProvider =
    NotifierProvider<UsageNotifier, UsageQuotaSnapshot>(UsageNotifier.new);

class UsageNotifier extends Notifier<UsageQuotaSnapshot> {
  static const _ledgerPrefsKey = 'agy_usage_ledger_v1';
  static const _lifetimePrefsKey = 'agy_lifetime_usage_stats_v1';
  static const _probeCachePrefsKey = 'agy_usage_probe_cache_v1';
  static const Duration _probeFreshnessWindow = Duration(seconds: 60);

  final UsageLedger _ledger = UsageLedger();
  LifetimeUsageStats _lifetime = LifetimeUsageStats.empty;
  ParsedUsageReport? _lastLiveProbe;
  String? _lastRawOutput;
  String? _lastProbeError;
  DateTime? _lastProbeAt;
  List<AccountQuotaReport> _accountReports = const [];
  Future<void>? _inFlightProbe;

  LifetimeUsageStats get lifetimeStats => _lifetime;
  DateTime? get lastProbeAt => _lastProbeAt;

  bool isProbeOlderThan(Duration window) {
    final last = _lastProbeAt;
    if (last == null) return true;
    return DateTime.now().difference(last) >= window;
  }

  UsageStatsSummary buildStatsSummary(
    StatsTimeframe timeframe, {
    DateTime? now,
  }) {
    return UsageStatsAggregator.build(
      ledger: _ledger,
      lifetime: _lifetime,
      timeframe: timeframe,
      now: now,
    );
  }

  @override
  UsageQuotaSnapshot build() {
    ref.listen<bool>(
      settingsProvider.select((s) => s.useG1Credits),
      (_, _) => _emit(),
    );
    Future.microtask(_loadLedger);
    return _ledger.buildSnapshot();
  }

  Future<void> _loadLedger() async {
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted) return;
    final raw = prefs.getString(_ledgerPrefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw) as List<dynamic>;
        for (final item in decoded.whereType<Map<String, dynamic>>()) {
          _ledger.add(UsageLedgerRecord.fromJson(item));
        }
      } catch (_) {
        // Ignore corrupt cache and rebuild cleanly.
      }
    }
    final lifetimeRaw = prefs.getString(_lifetimePrefsKey);
    if (lifetimeRaw != null && lifetimeRaw.isNotEmpty) {
      _lifetime = LifetimeUsageStats.decodeJson(lifetimeRaw);
    } else if (_ledger.records.isNotEmpty) {
      _lifetime = LifetimeUsageStats.fromRecords(_ledger.records);
      await prefs.setString(_lifetimePrefsKey, _lifetime.encodeJson());
    }
    final probeCacheRaw = prefs.getString(_probeCachePrefsKey);
    if (probeCacheRaw != null && probeCacheRaw.isNotEmpty && _lastLiveProbe == null) {
      try {
        final decoded = jsonDecode(probeCacheRaw);
        if (decoded is Map<String, dynamic>) {
          final cachedOutput = decoded['raw']?.toString() ?? '';
          final fetchedAtMs = (decoded['fetchedAtMs'] as num?)?.toInt();
          if (cachedOutput.isNotEmpty) {
            _lastRawOutput = UsageOutputParser.cleanProbeOutput(cachedOutput);
            _lastLiveProbe = UsageOutputParser.parseUsageText(cachedOutput);
            if (fetchedAtMs != null && fetchedAtMs > 0) {
              _lastProbeAt = DateTime.fromMillisecondsSinceEpoch(fetchedAtMs);
            }
          }
          final cachedAccounts = decoded['accounts'];
          if (cachedAccounts is List) {
            _accountReports = _parseAccountReportsFromMaps(
              cachedAccounts.whereType<Map>().map(
                    (m) => m.map((k, v) => MapEntry(k.toString(), v)),
                  ),
              fetchedAt: _lastProbeAt,
            );
          }
        }
      } catch (_) {}
    }
    _emit();
  }

  Future<void> _saveProbeCache(
    String rawOutput,
    DateTime fetchedAt, {
    List<Map<String, dynamic>> rawAccountMaps = const [],
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _probeCachePrefsKey,
        jsonEncode({
          'raw': rawOutput,
          'fetchedAtMs': fetchedAt.millisecondsSinceEpoch,
          if (rawAccountMaps.isNotEmpty) 'accounts': rawAccountMaps,
        }),
      );
    } catch (_) {}
  }

  List<AccountQuotaReport> _parseAccountReportsFromMaps(
    Iterable<Map<String, dynamic>> rawMaps, {
    DateTime? fetchedAt,
  }) {
    final useCredits = ref.read(settingsProvider).useG1Credits;
    final out = <AccountQuotaReport>[];
    for (final m in rawMaps) {
      final id = m['accountId']?.toString() ?? '';
      final displayName = m['displayName']?.toString() ?? 'Google Account';
      final email = m['email']?.toString();
      final tierRaw = m['planTier']?.toString();
      final tier = AntigravityPlanTier.values.firstWhere(
        (t) => t.name == tierRaw,
        orElse: () => AntigravityPlanTier.fromString(tierRaw),
      );
      final isActive = m['isActive'] == true;
      final rawOut = (m['rawOutput']?.toString() ?? '').trim();
      final err = m['error']?.toString();
      final cleaned =
          rawOut.isNotEmpty ? UsageOutputParser.cleanProbeOutput(rawOut) : null;
      final parsed =
          rawOut.isNotEmpty ? UsageOutputParser.parseUsageText(rawOut) : null;
      final snap = (isActive ? _ledger : UsageLedger()).buildSnapshot(
        liveProbe: parsed,
        useG1Credits: useCredits,
        now: fetchedAt?.toUtc(),
        rawProbeOutput: cleaned,
        lastProbeError: err,
      );
      out.add(
        AccountQuotaReport(
          accountId: id,
          displayName: displayName,
          email: email,
          planTier: tier,
          isActive: isActive,
          snapshot: snap,
          error: (err != null && err.trim().isNotEmpty) ? err.trim() : null,
        ),
      );
    }
    return out;
  }

  Future<void> recordTurn({
    required String modelId,
    required TokenUsage usage,
    String? sessionId,
  }) async {
    if (usage.totalTokens <= 0 &&
        usage.inputTokens <= 0 &&
        usage.outputTokens <= 0 &&
        usage.cacheReadTokens <= 0 &&
        usage.thinkingTokens <= 0) {
      return;
    }
    final record = UsageLedgerRecord(
      timestamp: DateTime.now().toUtc(),
      modelId: modelId,
      usage: usage,
      sessionId: sessionId,
    );
    _ledger.add(record);
    _lifetime = _lifetime.addRecord(record);
    _emit();
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted) return;
    await prefs.setString(
      _ledgerPrefsKey,
      jsonEncode(_ledger.records.map((r) => r.toJson()).toList()),
    );
    await prefs.setString(_lifetimePrefsKey, _lifetime.encodeJson());
  }

  Future<void> resetLifetimeStats() async {
    _lifetime = LifetimeUsageStats.empty;
    _emit();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_lifetimePrefsKey);
  }

  /// Probes `agy` (on-device or active SSH workstation) for live `/usage`, `/credits`, and `agy models`.
  /// Deduplicates concurrent calls and skips redundant probes within 60s unless [force] is true.
  Future<void> refreshFromRuntime({bool force = false}) async {
    final inFlight = _inFlightProbe;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    if (!force &&
        _lastLiveProbe != null &&
        _lastProbeAt != null &&
        DateTime.now().difference(_lastProbeAt!) < _probeFreshnessWindow) {
      return;
    }
    final future = _performProbe();
    _inFlightProbe = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightProbe, future)) {
        _inFlightProbe = null;
      }
    }
  }

  Future<void> _performProbe() async {
    _lastProbeError = null;
    try {
      // Muse Code subscription backend: `muse usage` instead of agy probes.
      // Stored as a single synthetic quota entry (remaining % + raw text).
      if (ref.read(museBackendProvider).isMuse) {
        await _performMuseProbe();
        if (!ref.mounted) return;
        _emit();
        return;
      }
      String combined = '';
      List<Map<String, dynamic>> multiAccountRaw = const [];
      final sshHost = ref.read(hostsProvider).activeSshHost;
      if (sshHost != null) {
        final (pwd, key) =
            await ref.read(hostsProvider.notifier).readCredentials(sshHost.id);
        combined = await SshAgyRunner.instance.probeUsage(
          host: sshHost,
          password: pwd,
          privateKeyPem: key,
        );
        _accountReports = const [];
      } else {
        multiAccountRaw = await RuntimeBridge.instance.probeAllAccountsUsage();
        if (multiAccountRaw.isNotEmpty) {
          final now = DateTime.now();
          _accountReports = _parseAccountReportsFromMaps(
            multiAccountRaw,
            fetchedAt: now,
          );
          final activeMap = multiAccountRaw.firstWhere(
            (m) => m['isActive'] == true,
            orElse: () => multiAccountRaw.first,
          );
          combined = activeMap['rawOutput']?.toString() ?? '';
        } else {
          combined = await RuntimeBridge.instance.probeUsage();
          _accountReports = const [];
        }
      }

      final trimmed = combined.trim();
      if (trimmed.isNotEmpty) {
        final now = DateTime.now();
        _lastRawOutput = UsageOutputParser.cleanProbeOutput(trimmed);
        _lastLiveProbe = UsageOutputParser.parseUsageText(trimmed);
        _lastProbeAt = now;
        await _saveProbeCache(
          trimmed,
          now,
          rawAccountMaps: multiAccountRaw,
        );
        if (UsageOutputParser.outputIndicatesAuthenticated(trimmed)) {
          final email = UsageOutputParser.extractEmail(trimmed);
          ref.read(authProvider.notifier).markAuthenticatedFromTurn(email: email);
        }
      } else if (_accountReports.isEmpty) {
        _lastProbeError =
            'No output from agy yet. Make sure the on-device runtime is installed and signed in.';
      } else {
        _lastProbeAt = DateTime.now();
        await _saveProbeCache(
          '',
          _lastProbeAt!,
          rawAccountMaps: multiAccountRaw,
        );
      }
    } catch (e) {
      _lastProbeError = e.toString();
    }
    if (!ref.mounted) return;
    _emit();
  }

  Future<void> _performMuseProbe() async {
    try {
      final svc = ref.read(museAuthServiceProvider);
      final sshHost = ref.read(hostsProvider).activeSshHost;
      final Map<String, dynamic> res;
      if (sshHost != null) {
        final creds =
            await ref.read(hostsProvider.notifier).readCredentials(sshHost.id);
        final raw = await SshAgyRunner.instance.probeMuseUsage(
          host: sshHost,
          password: creds.$1,
          privateKeyPem: creds.$2,
        );
        res = {'rawOutput': raw};
      } else {
        res = await svc.probeUsage();
      }
      final raw = res['rawOutput']?.toString() ?? '';
      final museQuota = MuseExecParser.parseUsageOutput(raw);
      final trimmed = raw.trim();
      if (trimmed.isEmpty && !museQuota.hasData) {
        final authed = await svc.loadStatus();
        _lastProbeError = authed.isAuthenticated
            ? 'No output from `muse usage` yet. Make sure the Muse CLI is installed and signed in.'
            : 'Muse backend is not signed in. Open Settings → Muse Code Subscription → Sign in with Meta Account.';
        _accountReports = const [];
      } else {
        double? remaining(double? used) =>
            used == null ? null : (100.0 - used).clamp(0.0, 100.0);
        final entry = ModelQuotaEntry(
          id: 'muse-subscription',
          label: 'Muse Subscription',
          group: QuotaGroup.gemini,
          fiveHourRemainingPct: remaining(museQuota.fiveHourPct),
          weeklyRemainingPct: remaining(museQuota.weeklyPct),
          fiveHourResetText: museQuota.fiveHourReset,
          weeklyResetText: museQuota.weeklyReset,
          statusNote: 'Everyday+ plan allowance via `muse usage`',
        );
        _lastRawOutput = trimmed.isNotEmpty ? trimmed : null;
        _lastLiveProbe = ParsedUsageReport(
          entries: [entry],
          overallFiveHourRemainingPct: remaining(museQuota.fiveHourPct),
          overallWeeklyRemainingPct: remaining(museQuota.weeklyPct),
          overallFiveHourResetText: museQuota.fiveHourReset,
          overallWeeklyResetText: museQuota.weeklyReset,
        );
        _accountReports = const [];
        _lastProbeAt = DateTime.now();
        await _saveProbeCache(trimmed, _lastProbeAt!);
        final museAuth = await svc.loadStatus();
        if (museAuth.isAuthenticated) {
          ref.read(museAuthProvider.notifier).markAuthenticatedFromTurn(
                email: museAuth.email,
              );
        }
      }
    } catch (e) {
      _lastProbeError = e.toString();
    }
  }

  @visibleForTesting
  void applyMultiAccountProbeReports(
    List<
        ({
          String accountId,
          String displayName,
          String? email,
          AntigravityPlanTier planTier,
          bool isActive,
          String rawOutput,
          String? error,
        })> reports,
  ) {
    final now = DateTime.now();
    final rawMaps = reports
        .map((r) => <String, dynamic>{
              'accountId': r.accountId,
              'displayName': r.displayName,
              'email': r.email,
              'planTier': r.planTier.name,
              'isActive': r.isActive,
              'rawOutput': r.rawOutput,
              'error': r.error,
            })
        .toList();
    _accountReports = _parseAccountReportsFromMaps(rawMaps, fetchedAt: now);
    if (reports.isNotEmpty) {
      final active = reports.firstWhere(
        (r) => r.isActive,
        orElse: () => reports.first,
      );
      if (active.rawOutput.trim().isNotEmpty) {
        _lastRawOutput = UsageOutputParser.cleanProbeOutput(active.rawOutput);
        _lastLiveProbe = UsageOutputParser.parseUsageText(active.rawOutput);
      }
    }
    _lastProbeError = null;
    _lastProbeAt = now;
    _emit();
  }

  void applyRawProbeOutput(String output) {
    _lastRawOutput = UsageOutputParser.cleanProbeOutput(output);
    _lastLiveProbe = UsageOutputParser.parseUsageText(output);
    _lastProbeError = null;
    _lastProbeAt = DateTime.now();
    _emit();
  }

  Future<void> toggleUseG1Credits(bool enabled) async {
    await ref.read(settingsProvider.notifier).setUseG1Credits(enabled);
    try {
      await RuntimeBridge.instance.writeCliSettings({'useG1Credits': enabled});
    } catch (_) {}
    _emit();
  }

  void _emit() {
    final useCredits = ref.read(settingsProvider).useG1Credits;
    state = _ledger.buildSnapshot(
      liveProbe: _lastLiveProbe,
      useG1Credits: useCredits,
      rawProbeOutput: _lastRawOutput,
      lastProbeError: _lastProbeError,
      accountReports: _accountReports,
    );
  }

  double get fiveHourEstimatedCostUsd =>
      _ledger.sumEstimatedCostUsd(UsageLedger.fiveHourWindow);

  double get weeklyEstimatedCostUsd =>
      _ledger.sumEstimatedCostUsd(UsageLedger.weeklyWindow);
}
