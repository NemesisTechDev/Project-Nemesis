import 'package:flutter/material.dart';

import '../../services/jellyfin_services/media_service.dart';
import '../collection_details/collection_details_screen.dart';
import '../movie_details/movie_details_screen.dart';
import '../movies/widgets/movie_grid.dart';
import '../../widgets/common/resistive_refresh.dart';
import '../../utils/bottom_clearance.dart';

const _bg = Color(0xff161616);
const _gold = Color(0xffD4AF37);

class PersonFilmographyScreen extends StatefulWidget {
  final String personId;
  final String personName;

  const PersonFilmographyScreen({
    super.key,
    required this.personId,
    required this.personName,
  });

  @override
  State<PersonFilmographyScreen> createState() =>
      _PersonFilmographyScreenState();
}

class _PersonFilmographyScreenState extends State<PersonFilmographyScreen> {
  bool loading = true;
  List<dynamic> items = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await MediaService.getItemsByPerson(widget.personId);
      if (!mounted) return;
      setState(() => items = results);
    } catch (_) {
      // Leave items empty — MovieGrid already shows a clean "nothing
      // found" state on its own.
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void _openItem(dynamic item) {
    if (item["Type"] == "BoxSet") {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => CollectionDetailsScreen(
            collectionId: item["Id"],
            initialItem: Map<String, dynamic>.from(item),
          ),
        ),
      );
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MovieDetailsScreen(
          itemId: item["Id"],
          initialItem: Map<String, dynamic>.from(item),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        title: Text(
          widget.personName,
          style: const TextStyle(color: Colors.white),
        ),
      ),
      body: ResistiveRefresh(
        onRefresh: _load,
        color: _gold,
        backgroundColor: const Color(0xff232323),
        child: CustomScrollView(
          // A short filmography (few credits) doesn't overflow the
          // viewport, which otherwise leaves the pull gesture with
          // nothing to grab onto.
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
            MovieGrid(
              loading: loading,
              items: items,
              onItemTap: _openItem,
            ),
            // This screen previously had no trailing spacer at all —
            // the last row of credits scrolled to a stop sitting
            // directly behind the main nav's floating bottom bar (mini
            // player + tab bar in portrait, mini player only in
            // landscape). MainNavScreen paints that bar in a plain
            // Stack, not a real Scaffold.extendBody (see its own doc
            // comment for why), so nothing here happens automatically
            // — BottomClearance.of supplies the bar's actual current
            // height, reactively, on top of the safe-area inset below.
            SliverToBoxAdapter(
              child: BottomClearanceBuilder(
                builder: (context, bottomClearance) => SizedBox(
                  height: 20 +
                      MediaQuery.paddingOf(context).bottom +
                      bottomClearance,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
