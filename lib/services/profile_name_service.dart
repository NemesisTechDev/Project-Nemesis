import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'jellyfin_services/jellyfin_client.dart';

/// The name the person chose for their profile on the Edit Profile page.
///
/// By default the app shows the Jellyfin account's own username. A name typed
/// on the Edit Profile page is shown instead - in Profile & Settings and the
/// landscape side rail.
///
/// It is a DISPLAY name only and is kept apart from the Jellyfin username on
/// purpose: the real username is what signing in, the saved quick-switch
/// accounts and "Delete account" (which re-checks the password against the
/// server) all use, so it is never overwritten here.
///
/// It is saved per Jellyfin user id, so another profile on the same phone
/// keeps its own name, and it survives signing out and back in. Listeners are
/// told whenever a name changes, so screens that show it can refresh.
class ProfileNameService extends ChangeNotifier {
  ProfileNameService._() {
    _loaded = _load();
  }

  static final ProfileNameService instance = ProfileNameService._();

  /// Longest name the Edit Profile field accepts.
  static const int maxLength = 30;

  static const String _prefix = 'profile_name_';
  static String _key(String id) => '$_prefix$id';

  late final Future<void> _loaded;
  final Map<String, String> _names = {};

  /// Completes once the saved names have been read from disk.
  Future<void> get ready => _loaded;

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        if (!key.startsWith(_prefix)) continue;
        final value = prefs.getString(key)?.trim();
        if (value != null && value.isNotEmpty) {
          _names[key.substring(_prefix.length)] = value;
        }
      }
      notifyListeners();
    } catch (e) {
      debugPrint('[ProfileName] load failed: $e');
    }
  }

  /// The name chosen for [id], or null when none was ever set. Reads what has
  /// loaded so far (listeners rebuild when the rest arrives).
  String? customNameFor(String id) => _names[id];

  /// The name chosen for the profile that is signed in right now, if any.
  String? get currentCustomName {
    final id = JellyfinClient.userId;
    return id.isEmpty ? null : _names[id];
  }

  /// [currentCustomName], or [fallback] (the Jellyfin username).
  String displayNameOr(String? fallback) => currentCustomName ?? fallback ?? '';

  /// Saves [name] as the display name of profile [id] and makes every place
  /// that shows it use it straight away. Throws if the name could not be
  /// stored, so the caller can tell the person.
  Future<void> rename(String id, String name) async {
    final clean = name.trim();
    if (clean.isEmpty) {
      throw ArgumentError('A profile name cannot be empty.');
    }

    await _loaded;
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(_key(id), clean);
    if (!saved) throw StateError('Could not save the profile name.');

    _names[id] = clean;
    notifyListeners();
  }

  /// On account deletion: forget this profile's chosen name as well.
  Future<void> forget(String id) async {
    try {
      await _loaded;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key(id));
      if (_names.remove(id) != null) notifyListeners();
    } catch (_) {}
  }
}
