import 'package:flutter/material.dart';

import '../../player/models/equalizer_preset.dart';
import '../../services/equalizer_service.dart';
import '../../utils/responsive.dart';
import 'equalizer_file_actions.dart';
import 'equalizer_presets_screen.dart';
import '../../widgets/common/dustbin_icon.dart';

const _bg = Color(0xff161616);
const _cardBg = Color(0xff1F1F1F);
const _gold = kEqGold;

enum _Menu { importFile, export, exportAll }

/// Settings > Equalizer. Layout follows VLC's equalizer sheet: enable
/// switch, a scrolling row of preset chips, then the editor card
/// (name, preamp, 10 band sliders, snap-bands). Everything edits
/// [EqualizerService] live — there's no Save button; custom presets are
/// persisted as they change and the undo button restores how a preset
/// was when you started editing it.
class EqualizerScreen extends StatelessWidget {
  const EqualizerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = EqualizerService.instance;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        title: const Text('Equalizer', style: TextStyle(color: Colors.white)),
        actions: [
          IconButton(
            tooltip: 'New equalizer',
            icon: const Icon(Icons.add),
            onPressed: svc.createNew,
          ),
          IconButton(
            tooltip: 'Manage equalizers',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const EqualizerPresetsScreen()),
            ),
          ),
          PopupMenuButton<_Menu>(
            color: _cardBg,
            iconColor: Colors.white,
            onSelected: (m) {
              switch (m) {
                case _Menu.importFile:
                  importEqualizerFile(context);
                case _Menu.export:
                  exportEqualizerPreset(context, svc.selected);
                case _Menu.exportAll:
                  exportAllEqualizers(context);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: _Menu.importFile,
                child: Text('Import equalizer',
                    style: TextStyle(color: Colors.white)),
              ),
              PopupMenuItem(
                value: _Menu.export,
                child: Text('Export current equalizer',
                    style: TextStyle(color: Colors.white)),
              ),
              PopupMenuItem(
                value: _Menu.exportAll,
                child: Text('Export all custom equalizers',
                    style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: Responsive.constrainedContentWidth(context, maxWidth: 700),
          child: ListenableBuilder(
            listenable: svc,
            builder: (context, _) => ListView(
              // ROOT CAUSE (chip row not reaching the screen edge): the
              // 16px side gutter used to live on THIS ListView, so the
              // preset chip row — a horizontal ListView nested inside it —
              // was laid out 16px narrower than the screen and its chips
              // were clipped at that inset instead of sliding off the
              // edge like the other app chip rows (LibraryChips etc. put
              // the gutter on the scroller's own padding). Only
              // vertical padding stays here; every other child gets the
              // 16px gutter individually, and _PresetChips applies it as
              // the horizontal list's own padding so it bleeds full width.
              padding: EdgeInsets.fromLTRB(
                0,
                8,
                0,
                32 + MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                if (svc.engineRefused) ...[
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      "This device's audio engine doesn't support the "
                      'equalizer filter, so it has been switched off to keep '
                      'playback normal.',
                      style:
                          TextStyle(color: Colors.orangeAccent, fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _EnableRow(svc: svc),
                ),
                const SizedBox(height: 14),
                _PresetChips(svc: svc),
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: EqualizerEditorCard(svc: svc),
                ),
                const SizedBox(height: 14),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Applies to all audios and videos playing on the app media player.'
                    ,
                    style: TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EnableRow extends StatelessWidget {
  final EqualizerService svc;
  const _EnableRow({required this.svc});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Text('Enable',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600)),
          ),
          Switch(
            value: svc.enabled,
            onChanged: svc.setEnabled,
            activeColor: _gold,
          ),
        ],
      ),
    );
  }
}

class _PresetChips extends StatefulWidget {
  final EqualizerService svc;
  const _PresetChips({required this.svc});

  @override
  State<_PresetChips> createState() => _PresetChipsState();
}

class _PresetChipsState extends State<_PresetChips> {
  final _keys = <String, GlobalKey>{};
  String? _lastSelected;

  @override
  Widget build(BuildContext context) {
    final svc = widget.svc;
    final presets = svc.visiblePresets;

    // Bring the newly selected chip into view (e.g. after "+" or an
    // import, which both add a preset at the front).
    if (_lastSelected != svc.selectedId) {
      _lastSelected = svc.selectedId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _keys[svc.selectedId]?.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
            alignment: 0.5,
          );
        }
      });
    }

    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        // Gutter is the scroller's own padding (see root-cause note on the
        // parent ListView) so chips scroll under the screen edge.
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: presets.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final p = presets[i];
          final selected = p.id == svc.selectedId;
          return Center(
            key: _keys.putIfAbsent(p.id, () => GlobalKey()),
            child: ChoiceChip(
              label: Text(p.name),
              selected: selected,
              showCheckmark: true,
              checkmarkColor: Colors.black,
              selectedColor: _gold,
              backgroundColor: const Color(0xff2A2A2A),
              side: BorderSide.none,
              labelStyle: TextStyle(
                color: selected ? Colors.black : Colors.white70,
                fontWeight: FontWeight.w600,
              ),
              onSelected: (_) => svc.select(p.id),
            ),
          );
        },
      ),
    );
  }
}

/// The editor card. Public so it can be dropped into a bottom sheet
/// later (e.g. from the audio player) without duplicating the UI.
class EqualizerEditorCard extends StatelessWidget {
  final EqualizerService svc;
  const EqualizerEditorCard({super.key, required this.svc});

  @override
  Widget build(BuildContext context) {
    final p = svc.selected;
    final editable = !p.builtIn;

    return Opacity(
      opacity: svc.enabled ? 1 : 0.55,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          color: _cardBg,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: editable
                      ? _NameField(
                          name: p.name,
                          onChanged: (v) => svc.updateSelected(name: v),
                        )
                      : Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w700),
                        ),
                ),
                if (editable)
                  IconButton(
                    tooltip: 'Undo changes',
                    onPressed: svc.canRevert ? svc.revertSelected : null,
                    icon: const Icon(Icons.undo),
                    color: Colors.white70,
                    disabledColor: Colors.white24,
                  )
                else
                  IconButton(
                    tooltip: 'Edit a copy',
                    onPressed: () => svc.cloneForEdit(p.id),
                    icon: const Icon(Icons.edit_outlined),
                    color: Colors.white70,
                  ),
                IconButton(
                  tooltip: 'Delete',
                  onPressed: editable
                      ? () async {
                          if (await confirmDeleteEqualizer(context, p)) {
                            svc.deleteCustom(p.id);
                          }
                        }
                      : null,
                  icon: const DustbinIcon(),
                  color: Colors.white70,
                  disabledColor: Colors.white24,
                ),
              ],
            ),
            if (!editable)
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text(
                  'Built-in preset, tap the pencil to edit a copy.',
                  style: TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ),
            const SizedBox(height: 6),
            _PreampRow(svc: svc, preset: p, editable: editable),
            const SizedBox(height: 14),
            _BandSliders(svc: svc, preset: p, editable: editable),
            Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Snap bands',
                      style: TextStyle(
                          color: editable ? Colors.white70 : Colors.white30,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(width: 8),
                  Switch(
                    value: svc.snapBands,
                    onChanged: editable ? svc.setSnapBands : null,
                    activeColor: _gold,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NameField extends StatefulWidget {
  final String name;
  final ValueChanged<String> onChanged;
  const _NameField({required this.name, required this.onChanged});

  @override
  State<_NameField> createState() => _NameFieldState();
}

class _NameFieldState extends State<_NameField> {
  late final TextEditingController _c =
      TextEditingController(text: widget.name);
  final _focus = FocusNode();

  @override
  void didUpdateWidget(covariant _NameField old) {
    super.didUpdateWidget(old);
    // Reflect outside changes (switching preset, undo) but never fight
    // the person while they're typing.
    if (!_focus.hasFocus && widget.name != _c.text) {
      _c.text = widget.name;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      focusNode: _focus,
      maxLines: 1,
      onChanged: widget.onChanged,
      onTapOutside: (_) => _focus.unfocus(),
      style: const TextStyle(
          color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
      cursorColor: _gold,
      decoration: const InputDecoration(
        isDense: true,
        contentPadding: EdgeInsets.symmetric(vertical: 6),
        enabledBorder:
            UnderlineInputBorder(borderSide: BorderSide(color: Colors.white54)),
        focusedBorder:
            UnderlineInputBorder(borderSide: BorderSide(color: _gold)),
      ),
    );
  }
}

SliderThemeData _sliderTheme(BuildContext context, {required bool active}) {
  return SliderTheme.of(context).copyWith(
    trackHeight: 3,
    activeTrackColor: active ? _gold : Colors.white30,
    inactiveTrackColor: active ? _gold.withValues(alpha: 0.25) : Colors.white12,
    thumbColor: active ? _gold : Colors.white54,
    overlayColor: _gold.withValues(alpha: 0.12),
    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
    overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
    // Band sliders start from the centre (0 dB), not the bottom.
    trackShape: const _CenterOriginTrackShape(),
  );
}

class _PreampRow extends StatelessWidget {
  final EqualizerService svc;
  final EqualizerPreset preset;
  final bool editable;
  const _PreampRow(
      {required this.svc, required this.preset, required this.editable});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Text('Preamp',
            style: TextStyle(
                color: Colors.white70,
                fontSize: 14,
                fontWeight: FontWeight.w600)),
        Expanded(
          child: SliderTheme(
            data: _sliderTheme(context, active: editable),
            child: Slider(
              value: preset.preamp,
              min: -kEqPreampMaxDb,
              max: kEqPreampMaxDb,
              onChanged:
                  editable ? (v) => svc.updateSelected(preamp: v) : null,
            ),
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            _db(preset.preamp),
            textAlign: TextAlign.right,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ),
      ],
    );
  }
}

String _db(double v) {
  final r = (v * 10).round() / 10;
  return '${r == r.roundToDouble() ? r.toInt() : r}dB';
}

class _BandSliders extends StatelessWidget {
  final EqualizerService svc;
  final EqualizerPreset preset;
  final bool editable;
  const _BandSliders(
      {required this.svc, required this.preset, required this.editable});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < kEqBandFrequencies.length; i++)
          Expanded(
            child: Column(
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(_db(preset.bands[i]),
                      style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 10,
                          fontWeight: FontWeight.w600)),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 190,
                  child: RotatedBox(
                    quarterTurns: 3,
                    child: SliderTheme(
                      data: _sliderTheme(context, active: editable),
                      child: Slider(
                        value: preset.bands[i],
                        min: -kEqBandMaxDb,
                        max: kEqBandMaxDb,
                        onChanged:
                            editable ? (v) => svc.setBand(i, v) : null,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(eqFrequencyLabel(kEqBandFrequencies[i]),
                      style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 10,
                          fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Slider track whose active portion runs from the middle (0 dB) to the
/// thumb, instead of from the start — so a boost lights up one side and a
/// cut the other, like a real EQ.
class _CenterOriginTrackShape extends RoundedRectSliderTrackShape {
  const _CenterOriginTrackShape();

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
    required TextDirection textDirection,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final radius = Radius.circular(rect.height / 2);
    final inactive = Paint()..color = sliderTheme.inactiveTrackColor!;
    final active = Paint()..color = sliderTheme.activeTrackColor!;

    context.canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), inactive);

    final cx = rect.center.dx;
    final left = thumbCenter.dx < cx ? thumbCenter.dx : cx;
    final right = thumbCenter.dx < cx ? cx : thumbCenter.dx;
    context.canvas.drawRRect(
      RRect.fromLTRBR(left, rect.top, right, rect.bottom, radius),
      active,
    );
  }
}
