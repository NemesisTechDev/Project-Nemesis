import 'package:flutter/material.dart';
import '../../services/jellyfin_services/server_discovery_service.dart';

/// The "Discovered Servers" list on the server-connection screen: each
/// LAN server found by [ServerDiscoveryService] gets a tappable row
/// with its name and address. Sits inline under the manual entry
/// field rather than in its own bordered panel, per the setup
/// screen's existing "no card wrapper" layout.
class DiscoveredServersList extends StatelessWidget {
  const DiscoveredServersList({
    super.key,
    required this.servers,
    required this.searching,
    required this.onSelected,
  });

  final List<DiscoveredServer> servers;
  final bool searching;
  final ValueChanged<DiscoveredServer> onSelected;

  static const Color gold = Color(0xFFD4AF37);

  /// Strips the "http://"/"https://" scheme for display only — the
  /// scheme is unavoidable in [DiscoveredServer.address] (the manual
  /// entry field's own [ServerUrlUtils.normalize] adds it back
  /// automatically when it's missing, same as typing an address by
  /// hand), so showing it here is just noise the person never needed
  /// to type or read. [onSelected] still receives the untouched
  /// [DiscoveredServer] with its full address.
  static String _displayAddress(String address) {
    if (address.startsWith("https://")) return address.substring(8);
    if (address.startsWith("http://")) return address.substring(7);
    return address;
  }

  @override
  Widget build(BuildContext context) {
    // Nothing to show yet and nothing left to wait for — stay
    // collapsed instead of permanently reserving space for a section
    // that may never have anything in it (e.g. no Jellyfin server on
    // this subnet at all).
    if (!searching && servers.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              "DISCOVERED SERVERS",
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.4),
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
            if (searching) ...[
              const SizedBox(width: 8),
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: Colors.white54,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        ...servers.map(
          (server) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => onSelected(server),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.dns_rounded, color: gold, size: 20),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              server.name,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _displayAddress(server.address),
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.5),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded,
                          color: Colors.white.withValues(alpha: 0.3)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
