import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/profile/avatar_presets.dart';
import 'jellyfin_services/jellyfin_client.dart';

/// Which picture the signed-in profile has.
///
/// Every Jellyfin profile can pick one of the built-in avatars
/// ([AvatarPresets]) on the Edit Profile page. Picking none means "default":
/// the profile image set on the server, or the plain person icon when there is
/// none.
///
/// The choice is saved per Jellyfin user id, so another profile on the same
/// phone keeps its own picture. Saved choices load from disk on first use;
/// until then listeners see "no avatar" and rebuild when they arrive.
class ProfileAvatarService extends ChangeNotifier {
  ProfileAvatarService._() {
    _loaded = _load();
  }

  static final ProfileAvatarService instance = ProfileAvatarService._();

  static const String _prefix = 'avatar_preset_';
  static String _kPreset(String uid) => '$_prefix$uid';

  late final Future<void> _loaded;
  final Map<String, String> _presets = {};

  /// Completes once the saved choices have been read from disk.
  Future<void> get ready => _loaded;

  /// Id of the Jellyfin profile that is signed in, or null when nobody is. The
  /// same id keys the saved profile name, see ProfileNameService.
  String? get uid {
    final id = JellyfinClient.userId;
    return id.isEmpty ? null : id;
  }

  /// The avatar the signed-in profile chose, or null for the default picture.
  AvatarPreset? get preset {
    final id = uid;
    return id == null ? null : AvatarPresets.byId(_presets[id]);
  }

  /// Whether the avatar can be changed: someone is signed in.
  bool get canChoose => uid != null;

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        if (!key.startsWith(_prefix)) continue;
        final value = prefs.getString(key);
        if (value != null && value.isNotEmpty) {
          _presets[key.substring(_prefix.length)] = value;
        }
      }
      notifyListeners();
    } catch (e) {
      debugPrint('[ProfileAvatar] load failed: $e');
    }
  }

  /// Picks one of the built-in avatars, or [null] to go back to the default
  /// picture. Ignored when nobody is signed in.
  Future<void> choosePreset(String? id) async {
    final current = uid;
    if (current == null) return;
    if (id != null && AvatarPresets.byId(id) == null) return;
    try {
      await _loaded;
      final prefs = await SharedPreferences.getInstance();
      if (id == null) {
        await prefs.remove(_kPreset(current));
        _presets.remove(current);
      } else {
        await prefs.setString(_kPreset(current), id);
        _presets[current] = id;
      }
      notifyListeners();
    } catch (e) {
      debugPrint('[ProfileAvatar] choose failed: $e');
    }
  }

  /// On account deletion: forget this profile's picture as well.
  Future<void> forget(String userId) async {
    try {
      await _loaded;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPreset(userId));
      if (_presets.remove(userId) != null) notifyListeners();
    } catch (_) {}
  }
}
