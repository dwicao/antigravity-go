import 'dart:async';
import 'dart:convert';

import 'package:agy_client/agy_client.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../runtime/runtime_bridge.dart';

/// Handles Muse Code subscription sign-in (`muse login` browser/device flow),
/// optional `META_API_KEY` pay-as-you-go override, and cached auth state.
class MuseAuthService {
  MuseAuthService({
    RuntimeBridge? runtime,
    FlutterSecureStorage? secureStorage,
  })  : _runtime = runtime ?? RuntimeBridge.instance,
        _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const _apiKeyStorageKey = 'muse_meta_api_key';
  static const _authProfileKey = 'muse_auth_profile_json';

  final RuntimeBridge _runtime;
  final FlutterSecureStorage _secureStorage;

  Future<MuseAuthStatus?> readCachedStatus() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_authProfileKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final parsed = MuseAuthStatus.fromJson(decoded);
        if (parsed.isAuthenticated) {
          return parsed;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> cacheStatus(MuseAuthStatus status) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!status.isAuthenticated) {
        await prefs.remove(_authProfileKey);
        return;
      }
      await prefs.setString(_authProfileKey, jsonEncode(status.toJson()));
    } catch (_) {}
  }

  Future<String?> readMetaApiKey() async {
    try {
      return await _secureStorage.read(key: _apiKeyStorageKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveMetaApiKey(String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      try {
        await _secureStorage.delete(key: _apiKeyStorageKey);
      } catch (_) {}
      return;
    }
    await _secureStorage.write(key: _apiKeyStorageKey, value: trimmed);
  }

  Future<MuseAuthStatus> loadStatus({bool verifyWithCli = false}) async {
    final apiKey = await readMetaApiKey();
    final native = verifyWithCli
        ? await _runtime.museVerifyAuth(metaApiKey: apiKey)
        : await _runtime.museCheckAuthStatus(metaApiKey: apiKey);
    final isAuth = native['isAuthenticated'] == true;

    if (!isAuth) {
      final cached = await readCachedStatus();
      if (cached != null) return cached;
      return const MuseAuthStatus.signedOut(initialized: true);
    }

    final methodId = native['method']?.toString();
    final method = MuseAuthMethod.values.firstWhere(
      (m) => m.id == methodId,
      orElse: () => MuseAuthMethod.browserSubscription,
    );
    final planRaw = native['planTier']?.toString() ??
        native['subscriptionTier']?.toString();
    final plan = MusePlanTier.fromString(planRaw);
    final tier = (method == MuseAuthMethod.metaApiKey &&
            plan == MusePlanTier.unknown)
        ? MusePlanTier.payAsYouGo
        : plan;

    final status = MuseAuthStatus(
      isAuthenticated: true,
      initialized: true,
      method: method,
      planTier: tier,
      email: native['email']?.toString(),
      displayName: native['email']?.toString() ?? 'Muse Subscription',
      cliVersion: native['cliVersion']?.toString() ??
          native['museVersion']?.toString(),
      contributorMode: native['contributorMode'] as bool?,
      lastAuthenticatedAt: DateTime.now(),
    );
    await cacheStatus(status);
    return status;
  }

  Future<Map<String, dynamic>> museStatus() => _runtime.museStatus();

  Future<Map<String, dynamic>> probeUsage() async {
    final apiKey = await readMetaApiKey();
    return _runtime.museProbeUsage(metaApiKey: apiKey);
  }

  Future<void> launchMuseLogin() async {
    await _runtime.museStartLogin();
  }

  Future<void> openBrowserUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> signOut() async {
    try {
      await _secureStorage.delete(key: _apiKeyStorageKey);
    } catch (_) {}
    await cacheStatus(const MuseAuthStatus.signedOut(initialized: true));
    await _runtime.museLogout();
  }
}
