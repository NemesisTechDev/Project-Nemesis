import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../screens/main_nav/navigation_controller.dart';
import '../../screens/profile/parental/parental_prompts.dart';
import '../jellyfin_services/media_service.dart';
import '../jellyfin_services/storage_service.dart';
import 'parental_models.dart';
import 'pin_vault.dart';
import 'viewing_time_service.dart';

/// Thrown when something the person asked for is blocked, so callers can treat
/// it like an ordinary failed request.
class ParentalBlockedException implements Exception {
  final Decision decision;
  ParentalBlockedException(this.decision);
  @override
  String toString() => 'Blocked by Parental Controls: ${decision.message}';
}

/// Device-level parental controls.
///
/// Everything here applies to the device, not to one sign-in: signing out
/// into Guest mode or signing into another account does not lift it. Only
/// the parental PIN (or the account owner via "Forgot PIN") can change it.
///
/// Where it bites (Nemesis / Jellyfin):
///  * every item list the server returns (home, libraries, search, favorites,
///    continue watching...) is filtered on its way in by
///    [ParentalResponseFilter], a Dio interceptor, so no screen needs its own
///    check;
///  * a blocked title cannot be opened (details screens call [checkItemJson]);
///  * playback is checked right before streaming starts
///    (PlayerManager.playMedia -> [authorizePlayback]);
///  * [ViewingTimeService] enforces daily limits and bedtime while watching.
///
/// The rules read what Jellyfin already says about each item: its
/// `OfficialRating`, `Genres`, `Tags`, name and overview.
class ParentalControls {
  ParentalControls._();
  static final ParentalControls instance = ParentalControls._();

  static const String _kSettings = 'parental_settings_v1';
  static const String _kPausedUntil = 'parental_paused_until_ms_v1';

  final ValueNotifier<ParentalSettings> settings =
      ValueNotifier(ParentalSettings.defaults);

  /// Whether a PIN is stored. Controls can be ON without one only in the
  /// recovery case (reinstall / restored backup): they stay enforced and
  /// the owner re-creates the PIN through "Forgot PIN".
  final ValueNotifier<bool> hasPin = ValueNotifier(false);

  /// When a parent switched restrictions off temporarily.
  final ValueNotifier<DateTime?> pausedUntil = ValueNotifier(null);

  /// Bumped whenever what is shown or allowed may have changed.
  final ValueNotifier<int> revision = ValueNotifier(0);

  final Set<String> _allowedOnce = {};
  Timer? _resumeTimer;
  bool _loaded = false;

  // ---------------------------------------------------------------- state

  bool get isPaused {
    final p = pausedUntil.value;
    return p != null && DateTime.now().isBefore(p);
  }

  /// Restrictions are being enforced right now.
  bool get isActive => settings.value.enabled && !isPaused;

  /// Content rules (maturity / genres / words / titles) are being enforced.
  bool get contentFilterActive => isActive && settings.value.hasContentRules;

  bool get timeRulesActive => isActive && settings.value.hasTimeRules;

  /// True when controls are on but the PIN is gone (needs recovery).
  bool get needsPinReset => settings.value.enabled && !hasPin.value;

  /// One-line status for the Settings tile.
  String get summary {
    final s = settings.value;
    if (!s.enabled) return 'Off - set a PIN, age limit and screen time';
    if (isPaused) return 'Paused';
    final parts = <String>[];
    if (s.hasMaturityLimit) parts.add(tierForLevel(s.maxLevel).name);
    if (s.blockedTitles.isNotEmpty ||
        s.blockedGenres.isNotEmpty ||
        s.blockedWords.isNotEmpty) {
      parts.add('custom blocks');
    }
    if (s.hasDailyLimit) parts.add('daily limit');
    if (s.bedtimeEnabled) parts.add('bedtime');
    return parts.isEmpty ? 'On' : 'On - ${parts.join(', ')}';
  }

  // ----------------------------------------------------------------- load

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      settings.value = ParentalSettings.decode(prefs.getString(_kSettings));
      final paused = prefs.getInt(_kPausedUntil);
      if (paused != null) {
        pausedUntil.value = DateTime.fromMillisecondsSinceEpoch(paused);
      }
    } catch (_) {}
    hasPin.value = await PinVault.hasPin();
    _armResumeTimer();
  }

  Future<void> save(ParentalSettings next) async {
    final before = settings.value;
    settings.value = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kSettings, next.encode());
    } catch (_) {}
    if (_affectsContent(before, next)) revision.value++;
  }

  static bool _affectsContent(ParentalSettings a, ParentalSettings b) =>
      a.enabled != b.enabled ||
      a.maxLevel != b.maxLevel ||
      a.blockUnrated != b.blockUnrated ||
      a.blockedGenres.length != b.blockedGenres.length ||
      !a.blockedGenres.containsAll(b.blockedGenres) ||
      a.blockedWords.join('\u0000') != b.blockedWords.join('\u0000') ||
      a.blockedTitles.map((t) => t.id).join(',') !=
          b.blockedTitles.map((t) => t.id).join(',');

  // ------------------------------------------------------------------ PIN

  Future<void> setPin(String pin) async {
    await PinVault.setPin(pin);
    hasPin.value = true;
  }

  /// Turns controls off and forgets the PIN and every rule.
  Future<void> removeAll() async {
    await PinVault.clearPin();
    hasPin.value = false;
    _allowedOnce.clear();
    await setPaused(null);
    await save(ParentalSettings.defaults);
    await ViewingTimeService.instance.resetToday();
    revision.value++;
  }

  // ---------------------------------------------------------------- pause

  Future<void> setPaused(Duration? length) async {
    final until = length == null ? null : DateTime.now().add(length);
    pausedUntil.value = until;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (until == null) {
        await prefs.remove(_kPausedUntil);
      } else {
        await prefs.setInt(_kPausedUntil, until.millisecondsSinceEpoch);
      }
    } catch (_) {}
    _armResumeTimer();
    revision.value++;
  }

  void _armResumeTimer() {
    _resumeTimer?.cancel();
    final p = pausedUntil.value;
    if (p == null) return;
    final left = p.difference(DateTime.now());
    if (left <= Duration.zero) {
      unawaited(setPaused(null));
      return;
    }
    _resumeTimer = Timer(left + const Duration(seconds: 1), () {
      unawaited(setPaused(null));
      refreshApp();
    });
  }

  // ----------------------------------------------------------- allow once

  void allowOnce(String baseId) => _allowedOnce.add(baseId);
  bool isAllowedOnce(String baseId) => _allowedOnce.contains(baseId);

  // ----------------------------------------------------------- app refresh

  /// Rebuilds the app from Home with fresh data, the same way a profile
  /// switch does, so no screen keeps showing lists from before the change.
  Future<void> refreshApp() async {
    try {
      await StorageService.clearAppDataCache();
      MediaService.resetUserCaches();
    } catch (_) {}
    final nav = ParentalPrompts.navigator;
    if (nav == null) return;
    NavigationController.instance.goToTab(NavTabs.home);
    nav.pushNamedAndRemoveUntil('/home', (route) => false);
  }

  // ------------------------------------------------------------ id helpers

  /// Jellyfin ids are used as they are (an episode / season is judged by its
  /// series, see [_baseOf]).
  static String? baseIdOf(String id) => id.trim().isEmpty ? null : id.trim();

  // --------------------------------------------------------------- facts

  /// Item types the content rules apply to. Music, live TV, people and the
  /// like are never filtered.
  static const Set<String> _judgedTypes = {
    'Movie',
    'Series',
    'Season',
    'Episode',
    'BoxSet',
    'Trailer',
    'Video',
    'MusicVideo',
  };

  /// Genre keys ([kBlockableGenres]) that the Jellyfin genre [names] belong
  /// to. Jellyfin / TMDB / TVDB name genres a little differently ("Science
  /// Fiction", "Action & Adventure"), so a few synonyms are folded in.
  static Set<String> _genreKeys(Iterable<String> names) {
    const synonyms = <String, String>{
      'science fiction': 'scifi',
      'sci-fi': 'scifi',
      'sci-fi & fantasy': 'scifi',
      'fantasy': 'scifi',
      'action & adventure': 'action',
      'action': 'action',
      'adventure': 'action',
      'tv movie': 'drama',
      'news': 'talk',
      'talk show': 'talk',
      'talk': 'talk',
      'kids': 'family',
      'children': 'family',
      'war & politics': 'war',
      'biography': 'history',
    };
    final keys = <String>{};
    for (final raw in names) {
      final n = raw.trim().toLowerCase();
      if (n.isEmpty) continue;
      keys.add(n);
      final syn = synonyms[n];
      if (syn != null) keys.add(syn);
      for (final g in kBlockableGenres) {
        if (g.label.toLowerCase() == n || g.key == n) keys.add(g.key);
      }
    }
    return keys;
  }

  /// Maturity level of a Jellyfin `OfficialRating` ("PG-13", "TV-MA",
  /// "GB-15", "DE-16", "R"...), or null when missing / not recognised.
  static int? levelOfOfficialRating(String? rating) {
    if (rating == null) return null;
    var r = rating.trim().toUpperCase();
    if (r.isEmpty) return null;
    String? country;
    final m = RegExp(r'^(US|GB|UK|DE)[-_ ](.+)$').firstMatch(r);
    if (m != null) {
      country = m.group(1) == 'UK' ? 'GB' : m.group(1);
      r = m.group(2)!;
    }
    if (country != null) return RatingScale.levelOf(country, r);
    for (final c in RatingScale.countries) {
      final level = RatingScale.levelOf(c, r);
      if (level != null) return level;
    }
    return null;
  }

  /// The id the blocked-title list and "allow once" use for [j]: an episode or
  /// season is judged as its series.
  static String? _baseOf(Map<String, dynamic> j) {
    final type = (j['Type'] ?? '').toString();
    final raw = (type == 'Episode' || type == 'Season')
        ? (j['SeriesId'] ?? j['Id'])
        : j['Id'];
    final s = raw?.toString();
    return (s == null || s.isEmpty) ? null : s;
  }

  TitleFacts _facts(Map<String, dynamic> j) {
    final type = (j['Type'] ?? '').toString();
    final label = (j['OfficialRating'] ?? '').toString().trim();
    final genres = <String>[
      for (final g in (j['Genres'] is List ? j['Genres'] as List : const []))
        g.toString(),
    ];
    final tags = <String>[
      for (final t in (j['Tags'] is List ? j['Tags'] as List : const []))
        t.toString(),
    ];
    // The name of an episode says little; its series name is what a parent
    // typed into the blocked words / titles.
    final name = type == 'Episode'
        ? '${j['SeriesName'] ?? ''} ${j['Name'] ?? ''}'
        : '${j['Name'] ?? ''}';
    return TitleFacts(
      id: _baseOf(j) ?? '',
      name: name,
      overview: '${j['Overview'] ?? ''}',
      genreNames: _genreKeys(genres),
      tags: tags,
      level: levelOfOfficialRating(label),
      ratingLabel: label.isEmpty ? null : label,
      ratingKnown: true,
    );
  }

  // ----------------------------------------------------- list filtering

  /// True when [j] is something the content rules apply to.
  bool _isJudged(Map<String, dynamic> j) =>
      _judgedTypes.contains((j['Type'] ?? '').toString());

  /// Judges one Jellyfin item map using only what it already carries. An
  /// episode / season with no rating of its own is allowed here (its series
  /// is judged in the lists, and again when it is opened or played - see
  /// [checkItemJson]).
  Decision decideLocal(Map<String, dynamic> j) {
    if (!contentFilterActive || !_isJudged(j)) return const Decision.allow();
    final base = _baseOf(j);
    if (base != null && isAllowedOnce(base)) return const Decision.allow();

    final s = settings.value;
    var facts = _facts(j);
    final type = (j['Type'] ?? '').toString();
    final inherits = type == 'Episode' || type == 'Season';

    final stat = ParentalPolicy.evaluateStatic(s, facts);
    if (!stat.allowed) return stat;
    if (!s.hasMaturityLimit) return const Decision.allow();

    if (inherits && facts.level == null) return const Decision.allow();
    return ParentalPolicy.evaluateRating(s, facts);
  }

  /// Removes everything the rules block from [items] (Jellyfin item maps),
  /// keeping order. Anything that is not a map is kept as it is.
  List<dynamic> filterItems(List<dynamic> items) {
    if (!contentFilterActive || items.isEmpty) return items;
    return [
      for (final e in items)
        if (e is! Map || decideLocal(Map<String, dynamic>.from(e)).allowed) e,
    ];
  }

  // ------------------------------------------------------- single checks

  /// Judges one item id by asking the server for the item.
  Future<Decision> checkId(String id) async {
    if (!contentFilterActive) return const Decision.allow();
    final base = baseIdOf(id);
    if (base == null || isAllowedOnce(base)) return const Decision.allow();
    try {
      final item = await MediaService.getItem(base);
      return checkItemJson(item);
    } catch (_) {
      // Could not check (offline): fail closed only when unrated titles are
      // blocked, otherwise stay out of the way.
      final s = settings.value;
      if (s.hasMaturityLimit && s.blockUnrated) {
        return const Decision.block(
          BlockReason.unrated,
          "Couldn't check this title's rating.",
        );
      }
      return const Decision.allow();
    }
  }

  /// Judges a Jellyfin-shaped item (details screen, player item, download).
  /// An episode or season with no rating of its own is judged by its series.
  Future<Decision> checkItemJson(Map<String, dynamic> j) async {
    if (!contentFilterActive) return const Decision.allow();

    final type = (j['Type'] ?? '').toString();
    var item = j;
    final label = (j['OfficialRating'] ?? '').toString().trim();
    if ((type == 'Episode' || type == 'Season') && label.isEmpty) {
      final seriesId = j['SeriesId']?.toString();
      if (seriesId != null && seriesId.isNotEmpty) {
        try {
          item = await MediaService.getItem(seriesId);
        } catch (_) {}
      }
    }

    if (!_isJudged(item) && item['Id'] == null) {
      // A file we know nothing about (e.g. opened from another app).
      final s = settings.value;
      if (s.hasMaturityLimit && s.blockUnrated) {
        return const Decision.block(
          BlockReason.unrated,
          'This video has no age rating.',
        );
      }
      return const Decision.allow();
    }

    // The ids of the original (episode) still matter for "blocked title".
    final merged = Map<String, dynamic>.from(item);
    if (!identical(item, j)) {
      merged['Type'] = 'Series';
      merged['Id'] = j['SeriesId'] ?? item['Id'];
    }
    return decideLocal(merged);
  }

  // --------------------------------------------------------- PIN gating

  /// Asks for the PIN before an account-level action (sign out, delete
  /// account) when the parent turned that lock on. True = go ahead.
  Future<bool> guardAccountAction(BuildContext context, String what) async {
    final s = settings.value;
    if (!s.enabled || isPaused || !s.lockAccountActions) return true;
    if (!hasPin.value) return true;
    return ParentalPrompts.verifyPin(context, reason: what);
  }

  /// Whether [area] (Downloads / Favorites) must be opened with the PIN
  /// right now: the parent switched that lock on, controls are enabled and
  /// not paused, and a PIN exists.
  bool isAreaLocked(LockedArea area) {
    final s = settings.value;
    if (!s.enabled || isPaused || !hasPin.value) return false;
    switch (area) {
      case LockedArea.downloads:
        return s.lockDownloads;
      case LockedArea.favorites:
        return s.lockFavorites;
    }
  }

  // ----------------------------------------------------------- playback

  /// The single question every playback path asks before streaming:
  /// "may this start right now?". Shows the block / lock screen itself when
  /// the answer is no, and returns true only if playback may proceed
  /// (including after a parent entered the PIN).
  Future<bool> authorizePlayback({
    String? titleId,
    Map<String, dynamic>? itemJson,
  }) async {
    if (!isActive) return true;

    // Bedtime / daily limit.
    final time = ViewingTimeService.instance.blockNow();
    if (time != null) {
      final unlocked = await ViewingTimeService.instance.showLock(time);
      if (!unlocked) return false;
    }

    if (!contentFilterActive) return true;
    Decision d;
    if (itemJson != null) {
      d = await checkItemJson(itemJson);
    } else if (titleId != null) {
      d = await checkId(titleId);
    } else {
      return true;
    }
    if (d.allowed) return true;

    final base = itemJson != null ? _baseOf(itemJson) : baseIdOf(titleId ?? '');
    final ok = await ParentalPrompts.showBlocked(d, titleId: base);
    if (ok && base != null) allowOnce(base);
    return ok;
  }
}
