import 'package:flutter/material.dart';

import '../../player/models/equalizer_preset.dart';
import '../../services/equalizer_service.dart';
import '../../utils/responsive.dart';
import 'equalizer_file_actions.dart';
import '../../widgets/common/dustbin_icon.dart';

const _bg = Color(0xff161616);
const _cardBg = Color(0xff1F1F1F);
const _gold = kEqGold;

enum _Menu { exportAll, restoreHidden }

/// Equalizer manager (the gear on the Equalizer screen) — the VLC-style
/// list of every preset: tap to select, eye to hide/show a built-in in
/// the chip row, export/delete on custom ones, import from the app bar.
class EqualizerPresetsScreen extends StatelessWidget {
  const EqualizerPresetsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = EqualizerService.instance;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        title: const Text('Equalizers', style: TextStyle(color: Colors.white)),
        actions: [
          IconButton(
            tooltip: 'Import equalizer',
            icon: const Icon(Icons.file_open_outlined),
            onPressed: () => importEqualizerFile(context),
          ),
          ListenableBuilder(
            listenable: svc,
            builder: (context, _) => PopupMenuButton<_Menu>(
              color: _cardBg,
              iconColor: Colors.white,
              onSelected: (m) {
                switch (m) {
                  case _Menu.exportAll:
                    exportAllEqualizers(context);
                  case _Menu.restoreHidden:
                    svc.restoreHidden();
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: _Menu.exportAll,
                  child: Text('Export all custom equalizers',
                      style: TextStyle(color: Colors.white)),
                ),
                PopupMenuItem(
                  value: _Menu.restoreHidden,
                  enabled: svc.hasHidden,
                  child: Text('Show all hidden presets',
                      style: TextStyle(
                          color: svc.hasHidden
                              ? Colors.white
                              : Colors.white30)),
                ),
              ],
            ),
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: Responsive.constrainedContentWidth(context, maxWidth: 700),
          child: ListenableBuilder(
            listenable: svc,
            builder: (context, _) {
              final presets = svc.allPresets;
              return ListView.builder(
                padding: EdgeInsets.only(
                  top: 4,
                  bottom: 24 + MediaQuery.paddingOf(context).bottom,
                ),
                itemCount: presets.length,
                itemBuilder: (context, i) =>
                    _PresetRow(svc: svc, preset: presets[i]),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PresetRow extends StatelessWidget {
  final EqualizerService svc;
  final EqualizerPreset preset;
  const _PresetRow({required this.svc, required this.preset});

  @override
  Widget build(BuildContext context) {
    final selected = preset.id == svc.selectedId;
    final hidden = svc.isHidden(preset.id);

    return Material(
      color: selected ? const Color(0xff262626) : Colors.transparent,
      child: InkWell(
        onTap: () => svc.select(preset.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              _Thumb(preset: preset, selected: selected),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  preset.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: hidden && !selected ? Colors.white38 : Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (preset.builtIn)
                IconButton(
                  tooltip: hidden ? 'Show in list' : 'Hide from list',
                  icon: Icon(
                    hidden
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    color: hidden ? Colors.white30 : Colors.white,
                  ),
                  // The selected preset always shows in the chip row, so
                  // hiding it would do nothing visible.
                  onPressed: selected
                      ? null
                      : () => svc.setHidden(preset.id, !hidden),
                )
              else ...[
                IconButton(
                  tooltip: 'Export',
                  icon: const Icon(Icons.file_download_outlined,
                      color: Colors.white),
                  onPressed: () => exportEqualizerPreset(context, preset),
                ),
                IconButton(
                  tooltip: 'Delete',
                  icon: const DustbinIcon(color: Colors.white),
                  onPressed: () async {
                    if (await confirmDeleteEqualizer(context, preset)) {
                      svc.deleteCustom(preset.id);
                    }
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  final EqualizerPreset preset;
  final bool selected;
  const _Thumb({required this.preset, required this.selected});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 44,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: CustomPaint(
              painter: _CurvePainter(preset.bands, selected: selected),
            ),
          ),
          if (selected)
            const Center(
              child: Icon(Icons.check_circle, color: Colors.white, size: 24),
            ),
        ],
      ),
    );
  }
}

/// Mini bar-chart of the preset's 10 band gains, like VLC's thumbnails.
class _CurvePainter extends CustomPainter {
  final List<double> bands;
  final bool selected;
  _CurvePainter(this.bands, {required this.selected});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xff3A3A3A),
    );
    final fill = Paint()..color = selected ? _gold : const Color(0xff6B6B6B);
    final w = size.width / bands.length;
    for (var i = 0; i < bands.length; i++) {
      final t = (bands[i] + kEqBandMaxDb) / (2 * kEqBandMaxDb); // 0..1
      final top = size.height * (1 - t);
      canvas.drawRect(
        Rect.fromLTRB(i * w, top, (i + 1) * w, size.height),
        fill,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CurvePainter old) =>
      old.selected != selected || !_same(old.bands, bands);

  static bool _same(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
