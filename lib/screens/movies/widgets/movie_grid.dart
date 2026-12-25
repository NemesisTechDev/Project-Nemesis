import 'package:flutter/material.dart';

import '../../../utils/responsive.dart';
import '../../../widgets/common/empty_state.dart';
import '../../movie_details/movie_details_screen.dart';
import 'loading_card.dart';
import 'movie_card.dart';

class MovieGrid extends StatelessWidget {
  final bool loading;
  final List<dynamic> items;
  final ValueChanged<dynamic>? onItemTap;

  // Lets callers tailor the empty state to what's actually being shown
  // (Movies vs TV Shows vs a specific library) instead of the one
  // generic "No movies found" message every mode used to share.
  final IconData emptyIcon;
  final String emptyTitle;
  final String? emptySubtitle;

  const MovieGrid({
    super.key,
    required this.loading,
    required this.items,
    this.onItemTap,
    this.emptyIcon = Icons.movie_outlined,
    this.emptyTitle = "No movies found",
    this.emptySubtitle,
  });

  @override
  Widget build(BuildContext context) {
    // Centralized, rail-aware column rule (Phase 2) — was previously a
    // hand-rolled breakpoint ladder here that read raw MediaQuery width
    // and never accounted for the landscape NavigationRail. Standardized
    // on Responsive.gridColumns' own breakpoints (560/700/900/1100/1400
    // -> 4/5/6/7/8), which DownloadsScreen already used, rather than the
    // slightly different set this file used to hand-roll.
    final crossAxisCount =
        Responsive.gridColumnsForType(context, GridContentType.poster);

    final gridDelegate =
    SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: crossAxisCount,
      crossAxisSpacing: 10,
      mainAxisSpacing: 14,
      childAspectRatio: 2 / 3,
    );

    /// Loading
    if (loading) {
      return SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        sliver: SliverGrid(
          gridDelegate: gridDelegate,
          delegate: SliverChildBuilderDelegate(
                (_, index) => const LoadingCard(),
            childCount: 12,
          ),
        ),
      );
    }

    /// Empty
    if (items.isEmpty) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: EmptyState(
            icon: emptyIcon,
            title: emptyTitle,
            subtitle: emptySubtitle,
          ),
        ),
      );
    }

    /// Movies
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      sliver: SliverGrid(
        gridDelegate: gridDelegate,
        delegate: SliverChildBuilderDelegate(
              (context, index) {
            final item = items[index];

            return MovieCard(
              item: item,
              onTap: () {
                if (onItemTap != null) {
                  onItemTap!(item);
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
              },
            );
          },
          childCount: items.length,
        ),
      ),
    );
  }
}
