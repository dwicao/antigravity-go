/// Muse Code (`muse`) subscription backend models.
///
/// Covers Meta Muse Code authentication state, the live Muse model catalog
/// (Wonder / Ember / Spark coding families from the provider catalog,
/// including their `-contributor` variants), and the `muse exec --json`
/// JSONL event envelope (verified against muse 0.2.1+).
library;

/// Authentication methods supported by the Muse Code backend.
enum MuseAuthMethod {
  /// Browser OAuth flow via `muse login` (Meta account, subscription).
  browserSubscription('muse-subscription', 'Muse Subscription'),
  /// `META_API_KEY` / `muse auth set` stored key (pay-as-you-go).
  metaApiKey('meta-api-key', 'Meta API Key');

  const MuseAuthMethod(this.id, this.label);

  final String id;
  final String label;
}

/// Subscription plan tier for Muse Code.
enum MusePlanTier {
  everyday('Everyday Usage'),
  high('High Usage'),
  power('Power Usage'),
  maximum('Maximum Usage'),
  payAsYouGo('Pay-as-you-go'),
  unknown('Unknown');

  const MusePlanTier(this.label);

  final String label;

  static MusePlanTier fromString(String? raw) {
    final lower = raw?.toLowerCase() ?? '';
    if (lower.contains('maximum')) return MusePlanTier.maximum;
    if (lower.contains('power')) return MusePlanTier.power;
    if (lower.contains('high')) return MusePlanTier.high;
    if (lower.contains('everyday')) return MusePlanTier.everyday;
    if (lower.contains('pay')) return MusePlanTier.payAsYouGo;
    return MusePlanTier.unknown;
  }
}

/// Reasoning effort levels accepted by `muse exec --reasoning-effort`.
enum MuseEffort {
  none('none', 'None'),
  minimal('minimal', 'Minimal'),
  low('low', 'Low'),
  medium('medium', 'Medium'),
  high('high', 'High'),
  xhigh('xhigh', 'XHigh'),
  max('max', 'Max'),
  ultra('ultra', 'Ultra');

  const MuseEffort(this.cliValue, this.label);

  final String cliValue;
  final String label;

  static MuseEffort fromString(String? value) {
    return switch (value?.toLowerCase().trim()) {
      'none' => MuseEffort.none,
      'minimal' => MuseEffort.minimal,
      'low' => MuseEffort.low,
      'medium' => MuseEffort.medium,
      'high' => MuseEffort.high,
      'xhigh' || 'extra' || 'extra_high' => MuseEffort.xhigh,
      'max' => MuseEffort.max,
      'ultra' => MuseEffort.ultra,
      _ => MuseEffort.high,
    };
  }
}

/// Availability of the Muse Code CLI binary on this runtime.
enum MuseCliAvailability {
  /// `muse` binary found and executable.
  ready,
  /// Binary missing — install required.
  notInstalled,
  /// Platform probe failed.
  unknown,
}

/// Metadata for a Muse reasoning model.
class MuseModelInfo {
  const MuseModelInfo({
    required this.id,
    required this.displayName,
    this.description = '',
    this.contributorMode = false,
    this.isDefault = false,
    this.contextWindow = '1M',
  });

  final String id;
  final String displayName;
  final String description;
  final bool contributorMode;
  final bool isDefault;
  final String contextWindow;
}

/// Built-in Muse catalog mirroring the live provider catalog's visible
/// coding rows (muse-wonder-1.0, muse-ember-1.1, muse-ember-1.0,
/// muse-spark-1.3, muse-spark-1.2) plus contributor variants. Contributor
/// variants trade content usage for extra allowance (see
/// https://dev.meta.ai/docs/muse-code/subscriptions). The hidden
/// `muse-image-1.0` image-generation model is intentionally excluded:
/// it is not a coding/chat model and has no reasoning-effort variants.
class MuseModelCatalog {
  const MuseModelCatalog._();

  static const List<MuseModelInfo> builtIn = [
    MuseModelInfo(
      id: 'muse-ember-1.1',
      displayName: 'Muse Ember 1.1',
      description: 'Current Muse Ember coding model (Everyday Plan and up)',
      isDefault: true,
    ),
    MuseModelInfo(
      id: 'muse-wonder-1.0',
      displayName: 'Muse Wonder 1.0',
      description: 'Live catalog default Muse coding model',
    ),
    MuseModelInfo(
      id: 'muse-ember-1.0',
      displayName: 'Muse Ember 1.0',
      description: 'Previous Muse Ember coding model',
    ),
    MuseModelInfo(
      id: 'muse-spark-1.3',
      displayName: 'Muse Spark 1.3',
      description: 'Latest Muse Spark coding model (Everyday Plan and up)',
    ),
    MuseModelInfo(
      id: 'muse-spark-1.3-contributor',
      displayName: 'Muse Spark 1.3 Contributor',
      description:
          'Contributor mode: more included usage, content used for training',
      contributorMode: true,
    ),
    MuseModelInfo(
      id: 'muse-spark-1.2',
      displayName: 'Muse Spark 1.2',
      description: 'Previous Muse Spark coding model',
    ),
    MuseModelInfo(
      id: 'muse-spark-1.2-contributor',
      displayName: 'Muse Spark 1.2 Contributor',
      description:
          'Contributor mode: more included usage, content used for training',
      contributorMode: true,
    ),
    MuseModelInfo(
      id: 'muse-wonder-1.0-contributor',
      displayName: 'Muse Wonder 1.0 Contributor',
      description:
          'Contributor mode: more included usage, content used for training',
      contributorMode: true,
    ),
    MuseModelInfo(
      id: 'muse-spark-1.1',
      displayName: 'Muse Spark 1.1',
      description: 'Earlier Muse Spark coding model (legacy)',
    ),
  ];

  static MuseModelInfo resolve(String modelId) {
    final normalized = modelId.toLowerCase().trim();
    for (final m in builtIn) {
      if (m.id.toLowerCase() == normalized ||
          m.displayName.toLowerCase() == normalized) {
        return m;
      }
    }
    return MuseModelInfo(
      id: modelId,
      displayName: modelId,
      description: 'Discovered Muse model from active subscription',
    );
  }

  /// Maps a Muse model id onto the legacy [MuseEffort]-style effort used
  /// elsewhere is unnecessary; Muse uses its own effort scale.
  static bool isKnown(String modelId) {
    final normalized = modelId.toLowerCase().trim();
    return builtIn.any((m) => m.id.toLowerCase() == normalized);
  }
}

/// Current authentication state of the Muse Code backend.
class MuseAuthStatus {
  const MuseAuthStatus({
    required this.isAuthenticated,
    this.initialized = true,
    this.method = MuseAuthMethod.browserSubscription,
    this.planTier = MusePlanTier.unknown,
    this.email,
    this.displayName,
    this.cliVersion,
    this.contributorMode,
    this.lastAuthenticatedAt,
    this.pendingBrowserUrl,
    this.awaitingApproval = false,
    this.errorMessage,
  });

  const MuseAuthStatus.signedOut({this.initialized = true})
      : isAuthenticated = false,
        method = MuseAuthMethod.browserSubscription,
        planTier = MusePlanTier.unknown,
        email = null,
        displayName = null,
        cliVersion = null,
        contributorMode = null,
        lastAuthenticatedAt = null,
        pendingBrowserUrl = null,
        awaitingApproval = false,
        errorMessage = null;

  final bool isAuthenticated;
  final bool initialized;
  final MuseAuthMethod method;
  final MusePlanTier planTier;
  final String? email;
  final String? displayName;
  final String? cliVersion;
  final bool? contributorMode;
  final DateTime? lastAuthenticatedAt;
  final String? pendingBrowserUrl;
  final bool awaitingApproval;
  final String? errorMessage;

  MuseAuthStatus copyWith({
    bool? isAuthenticated,
    bool? initialized,
    MuseAuthMethod? method,
    MusePlanTier? planTier,
    String? email,
    String? displayName,
    String? cliVersion,
    bool? contributorMode,
    DateTime? lastAuthenticatedAt,
    String? pendingBrowserUrl,
    bool? awaitingApproval,
    String? errorMessage,
  }) {
    return MuseAuthStatus(
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      initialized: initialized ?? this.initialized,
      method: method ?? this.method,
      planTier: planTier ?? this.planTier,
      email: email ?? this.email,
      displayName: displayName ?? this.displayName,
      cliVersion: cliVersion ?? this.cliVersion,
      contributorMode: contributorMode ?? this.contributorMode,
      lastAuthenticatedAt: lastAuthenticatedAt ?? this.lastAuthenticatedAt,
      pendingBrowserUrl: pendingBrowserUrl ?? this.pendingBrowserUrl,
      awaitingApproval: awaitingApproval ?? this.awaitingApproval,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }

  Map<String, dynamic> toJson() => {
        'isAuthenticated': isAuthenticated,
        'method': method.id,
        'planTier': planTier.name,
        if (email != null) 'email': email,
        if (displayName != null) 'displayName': displayName,
        if (cliVersion != null) 'cliVersion': cliVersion,
        if (contributorMode != null) 'contributorMode': contributorMode,
        if (lastAuthenticatedAt != null)
          'lastAuthenticatedAt': lastAuthenticatedAt!.toIso8601String(),
      };

  factory MuseAuthStatus.fromJson(Map<String, dynamic> json) {
    final methodId = json['method'] as String?;
    final method = MuseAuthMethod.values.firstWhere(
      (m) => m.id == methodId,
      orElse: () => MuseAuthMethod.browserSubscription,
    );
    final tierName = json['planTier'] as String?;
    final tier = MusePlanTier.values.firstWhere(
      (t) => t.name == tierName,
      orElse: () => MusePlanTier.unknown,
    );
    return MuseAuthStatus(
      isAuthenticated: json['isAuthenticated'] as bool? ?? false,
      method: method,
      planTier: tier,
      email: json['email'] as String?,
      displayName: json['displayName'] as String?,
      cliVersion: json['cliVersion'] as String?,
      contributorMode: json['contributorMode'] as bool?,
      lastAuthenticatedAt: json['lastAuthenticatedAt'] != null
          ? DateTime.tryParse(json['lastAuthenticatedAt'] as String)
          : null,
    );
  }
}

/// Quota snapshot parsed from `muse usage` output.
class MuseUsageQuota {
  const MuseUsageQuota({
    this.fiveHourPct,
    this.weeklyPct,
    this.fiveHourReset,
    this.weeklyReset,
    this.raw = '',
  });

  final double? fiveHourPct;
  final double? weeklyPct;
  final String? fiveHourReset;
  final String? weeklyReset;
  final String raw;

  bool get hasData =>
      fiveHourPct != null || weeklyPct != null || raw.trim().isNotEmpty;
}
