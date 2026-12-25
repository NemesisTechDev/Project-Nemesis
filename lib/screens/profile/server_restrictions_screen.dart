import 'package:flutter/material.dart';

import '../../services/jellyfin_services/media_service.dart';
import '../../utils/responsive.dart';
import '../../utils/bottom_clearance.dart';

const _gold = Color(0xffD4AF37);
const _bg = Color(0xff161616);
const _cardBg = Color(0xff1F1F1F);

/// Read-only view of the parental-control provisions the *server*
/// currently enforces for this account (max content rating, blocked
/// unrated types, blocked tags, access schedule). Nemesis never
/// implements parental-control logic of its own — restrictions always
/// come from, and are edited on, the Jellyfin server by an admin.
class ServerRestrictionsScreen extends StatefulWidget {
  const ServerRestrictionsScreen({super.key});

  @override
  State<ServerRestrictionsScreen> createState() =>
      _ServerRestrictionsScreenState();
}

class _ServerRestrictionsScreenState extends State<ServerRestrictionsScreen> {
  bool _loading = true;
  String? _error;

  Map<String, dynamic> _policy = {};
  List<dynamic> _ratings = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final results = await Future.wait([
        MediaService.getCurrentUserPolicy(),
        MediaService.getParentalRatings(),
      ]);
      if (!mounted) return;
      setState(() {
        _policy = results[0] as Map<String, dynamic>;
        _ratings = results[1] as List<dynamic>;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = "Couldn't load parental controls from the server.";
        _loading = false;
      });
    }
  }

  /// Resolves a numeric `MaxParentalRating` into the label an admin
  /// actually configured on the server (e.g. "PG-13"), falling back to
  /// the raw number if the ratings list doesn't have a match.
  String? _ratingLabel(int? value) {
    if (value == null) return null;
    for (final r in _ratings) {
      if (r is Map && r["Value"] == value) {
        return r["Name"]?.toString();
      }
    }
    return "Rating level $value";
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        title: const Text(
          "Parental Controls",
          style: TextStyle(color: Colors.white),
        ),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: _gold),
            )
          : _error != null
              ? _errorState()
              : _content(),
    );
  }

  Widget _errorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, color: Colors.white38, size: 40),
            const SizedBox(height: 12),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 20),
            TextButton(
              onPressed: _load,
              child: const Text("Try Again", style: TextStyle(color: _gold)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content() {
    final maxRating = _policy["MaxParentalRating"] as int?;
    final ratingLabel = _ratingLabel(maxRating);

    final blockUnrated =
        (_policy["BlockUnratedItems"] as List?)?.cast<dynamic>() ?? [];
    final blockedTags =
        (_policy["BlockedTags"] as List?)?.cast<dynamic>() ?? [];
    final schedules =
        (_policy["AccessSchedules"] as List?)?.cast<dynamic>() ?? [];

    final hasAnyRestriction =
        ratingLabel != null || blockUnrated.isNotEmpty || blockedTags.isNotEmpty || schedules.isNotEmpty;

    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: Responsive.constrainedContentWidth(context, maxWidth: 700),
        // BottomClearanceBuilder so the form's trailing padding
        // reactively clears the main nav's floating bottom bar (mini
        // player + tab bar in portrait) — MainNavScreen paints that
        // bar in a plain Stack, not a real Scaffold.extendBody (see
        // its own doc comment for why), so nothing here happens
        // automatically the way SafeArea would for a system inset.
        child: BottomClearanceBuilder(
          builder: (context, bottomClearance) => ListView(
      padding: EdgeInsets.fromLTRB(
        20, 20, 20,
        40 + MediaQuery.paddingOf(context).bottom + bottomClearance,
      ),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: _cardBg,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.shield_outlined, color: _gold, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  hasAnyRestriction
                      ? "These restrictions are set by your server "
                          "administrator. Contact them to request changes."
                      : "Your server administrator hasn't set any content "
                          "restrictions on this account.",
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        _sectionLabel("Content Rating Limit"),
        const SizedBox(height: 10),
        _infoCard(
          icon: Icons.movie_filter_outlined,
          title: ratingLabel ?? "No limit",
          subtitle: ratingLabel != null
              ? "Content rated above this level is hidden"
              : "All content ratings are visible",
        ),
        const SizedBox(height: 24),
        _sectionLabel("Unrated Content"),
        const SizedBox(height: 10),
        _infoCard(
          icon: Icons.block,
          title: blockUnrated.isEmpty
              ? "Not blocked"
              : blockUnrated.map((e) => e.toString()).join(", "),
          subtitle: blockUnrated.isEmpty
              ? "Items without a rating are visible"
              : "These unrated content types are hidden",
        ),
        const SizedBox(height: 24),
        _sectionLabel("Blocked Tags"),
        const SizedBox(height: 10),
        blockedTags.isEmpty
            ? _infoCard(
                icon: Icons.label_outline,
                title: "None",
                subtitle: "No tags are blocked",
              )
            : Wrap(
                spacing: 8,
                runSpacing: 8,
                children: blockedTags
                    .map((t) => _tagChip(t.toString()))
                    .toList(),
              ),
        const SizedBox(height: 24),
        _sectionLabel("Access Schedule"),
        const SizedBox(height: 10),
        schedules.isEmpty
            ? _infoCard(
                icon: Icons.schedule_outlined,
                title: "No restrictions",
                subtitle: "This account can be used at any time",
              )
            : Column(
                children: schedules
                    .map((s) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _scheduleCard(s),
                        ))
                    .toList(),
              ),
      ],
        ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Text(
      text.isEmpty ? text : text[0].toUpperCase() + text.substring(1).toLowerCase(),
      style: const TextStyle(
        color: Colors.white,
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
    );
  }

  Widget _infoCard({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(icon, color: Colors.white, size: 22),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tagChip(String tag) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white12),
      ),
      child: Text(
        tag,
        style: const TextStyle(color: Colors.white70, fontSize: 13),
      ),
    );
  }

  Widget _scheduleCard(dynamic schedule) {
    final day = schedule is Map ? schedule["DayOfWeek"]?.toString() : null;
    final start = schedule is Map ? schedule["StartHour"] : null;
    final end = schedule is Map ? schedule["EndHour"] : null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Icon(Icons.event_available_outlined,
              color: Colors.white, size: 20),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              day ?? "Unknown day",
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (start != null && end != null)
            Text(
              "${_formatHour(start)} – ${_formatHour(end)}",
              style: const TextStyle(color: Colors.white54, fontSize: 13),
            ),
        ],
      ),
    );
  }

  String _formatHour(dynamic hour) {
    final h = (hour is num) ? hour.toDouble() : double.tryParse('$hour') ?? 0;
    final wholeHour = h.floor();
    final minutes = ((h - wholeHour) * 60).round();
    final period = wholeHour >= 12 ? "PM" : "AM";
    var displayHour = wholeHour % 12;
    if (displayHour == 0) displayHour = 12;
    final minuteStr = minutes.toString().padLeft(2, '0');
    return "$displayHour:$minuteStr $period";
  }
}
