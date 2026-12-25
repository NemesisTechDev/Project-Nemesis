import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../player/models/equalizer_preset.dart';
import '../../services/equalizer_service.dart';

const _cardBg = Color(0xff1F1F1F);
const _gold = Color(0xffD4AF37);

void _toast(ScaffoldMessengerState m, String text) {
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// Import: pick a .json equalizer file (this app's own export format, or
/// any file with a 10-band `bands` list) and add every preset in it.
Future<void> importEqualizerFile(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    // FileType.any rather than a .json filter: Android's picker often
    // doesn't know the JSON mime type for files saved by other apps and
    // would grey them out.
    final file = await FilePicker.pickFile(type: FileType.any);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      _toast(messenger, 'Could not read that file');
      return;
    }
    final r = EqualizerService.instance.importJson(utf8.decode(bytes));
    _toast(
      messenger,
      r.imported == 1
          ? 'Imported "${EqualizerService.instance.selected.name}"'
          : 'Imported ${r.imported} equalizers'
              '${r.skipped > 0 ? ' (${r.skipped} skipped)' : ''}',
    );
  } on FormatException catch (e) {
    _toast(messenger, e.message);
  } catch (_) {
    _toast(messenger, 'Import failed');
  }
}

/// Export one preset to a file the person chooses the location of.
Future<void> exportEqualizerPreset(
  BuildContext context,
  EqualizerPreset preset,
) =>
    _save(
      context,
      fileName: EqualizerService.exportFileName(preset.name),
      json: EqualizerService.instance.exportJson(preset),
      done: 'Exported "${preset.name}"',
    );

/// Export every custom preset into one file.
Future<void> exportAllEqualizers(BuildContext context) async {
  final svc = EqualizerService.instance;
  if (svc.customPresets.isEmpty) {
    _toast(ScaffoldMessenger.of(context), 'No custom equalizers to export');
    return;
  }
  await _save(
    context,
    fileName: 'nemesis_equalizers.json',
    json: svc.exportAllJson(),
    done: 'Exported ${svc.customPresets.length} equalizers',
  );
}

Future<void> _save(
  BuildContext context, {
  required String fileName,
  required String json,
  required String done,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Export equalizer',
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: const ['json'],
      mimeType: 'application/json',
      bytes: Uint8List.fromList(utf8.encode(json)),
    );
    // null = person cancelled the save dialog.
    if (uri == null) return;
    _toast(messenger, done);
  } catch (_) {
    _toast(messenger, 'Export failed');
  }
}

/// Shared delete confirmation for custom presets.
Future<bool> confirmDeleteEqualizer(
  BuildContext context,
  EqualizerPreset preset,
) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: _cardBg,
      title: const Text('Delete equalizer',
          style: TextStyle(color: Colors.white)),
      content: Text(
        'Delete "${preset.name}"? This can\'t be undone — export it first '
        'if you want a backup.',
        style: const TextStyle(color: Colors.white70),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Delete',
              style: TextStyle(
                  color: Colors.redAccent, fontWeight: FontWeight.bold)),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Gold accent used by the equalizer screens.
const Color kEqGold = _gold;
