import 'package:disk_space_plus/disk_space_plus.dart';
import 'package:flutter/material.dart';

const _gold = Color(0xffD4AF37);

/// Formats bytes as a human-readable size string (matches the precision
/// premium apps like Netflix/Spotify use in their downloads screens).
String formatBytes(num bytes) {
  if (bytes <= 0) return "0 MB";
  const kb = 1024;
  const mb = kb * 1024;
  const gb = mb * 1024;

  if (bytes >= gb) return "${(bytes / gb).toStringAsFixed(1)} GB";
  if (bytes >= mb) return "${(bytes / mb).toStringAsFixed(0)} MB";
  return "${(bytes / kb).toStringAsFixed(0)} KB";
}

/// Phase 5's device-storage ring needs the device's total capacity,
/// which unlike everything else on this screen doesn't come from
/// [DownloadManager] — it's a platform query (`disk_space_plus`).
/// Cached at the class level (not per-State) because a device's total
/// capacity is fixed for the life of the app process — barring an SD
/// card swap, which isn't worth a re-query here — so every
/// [DownloadStatsHeader] instance across tab switches/rebuilds shares
/// one lookup instead of re-hitting the platform channel each time.
double? _cachedTotalDeviceBytes;

class DownloadStatsHeader extends StatefulWidget {
  final int itemCount;
  final int totalBytes;

  const DownloadStatsHeader({
    super.key,
    required this.itemCount,
    required this.totalBytes,
  });

  @override
  State<DownloadStatsHeader> createState() => _DownloadStatsHeaderState();
}

class _DownloadStatsHeaderState extends State<DownloadStatsHeader> {
  double? _totalDeviceBytes;

  @override
  void initState() {
    super.initState();
    _loadDeviceStorage();
  }

  Future<void> _loadDeviceStorage() async {
    if (_cachedTotalDeviceBytes != null) {
      setState(() => _totalDeviceBytes = _cachedTotalDeviceBytes);
      return;
    }

    // disk_space_plus is Android/iOS-only and can throw on some
    // devices/emulators or return null — this stat is a "nice to
    // have" ring around an icon, not something worth crashing the
    // whole Downloads header over, so any failure just leaves the
    // ring unrendered and the header falls back to Phase 1's plain
    // icon + "used on this device" line.
    try {
      final totalMb = await DiskSpacePlus().getTotalDiskSpace;
      if (totalMb == null || !mounted) return;

      final totalBytes = totalMb * 1024 * 1024;
      _cachedTotalDeviceBytes = totalBytes;
      setState(() => _totalDeviceBytes = totalBytes);
    } catch (_) {
      // Left at null on purpose — see the comment above.
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalDevice = _totalDeviceBytes;
    // .toDouble() matters here: num.clamp() is statically typed to
    // return num, not double, even when called on a double receiver —
    // without it this is a num?, and CircularProgressIndicator.value
    // below requires a double?.
    final fraction = (totalDevice != null && totalDevice > 0)
        ? (widget.totalBytes / totalDevice).clamp(0.0, 1.0).toDouble()
        : null;

    // Phase 1: this card used to disappear entirely at zero items, which
    // meant the layout jumped the moment the first download landed. It
    // now always renders — "0 items · 0 MB used" at rest — so the tab
    // bar and grid below sit in a stable position from the first frame.
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xff1A1A1A),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withOpacity(.06)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            height: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Phase 5: once the device's total capacity is known,
                // the flat gold backdrop becomes a ring showing what
                // share of it these downloads occupy — same icon,
                // same footprint, no extra row needed in an already
                // tight header.
                if (fraction != null)
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(
                      value: fraction,
                      strokeWidth: 3,
                      backgroundColor: Colors.white.withOpacity(.08),
                      valueColor: const AlwaysStoppedAnimation<Color>(_gold),
                    ),
                  )
                else
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: _gold.withOpacity(.14),
                      shape: BoxShape.circle,
                    ),
                  ),
                const Icon(
                  Icons.sd_storage_rounded,
                  color: _gold,
                  size: 20,
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "${widget.itemCount} ${widget.itemCount == 1 ? 'item' : 'items'} downloaded",
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  totalDevice != null
                      ? "${formatBytes(widget.totalBytes)} of ${formatBytes(totalDevice)} device storage"
                      : "${formatBytes(widget.totalBytes)} used on this device",
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
