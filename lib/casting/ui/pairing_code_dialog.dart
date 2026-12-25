import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../widgets/common/keyboard_safe_dialog.dart';
import '../cast_manager.dart';
import '../models/cast_device.dart';
import 'cast_ui.dart';

/// Shown when [CastManager.connect] throws `NemesisPairingRequiredException`
/// for [device] — the TV is on screen showing a short code, and this is
/// where the person types it in. Deliberately imports nothing from
/// `casting/transports/` (not even to reference the exception type by
/// name): the caller already caught it and is only handing this dialog a
/// plain [CastDevice], keeping the "no screen imports a concrete
/// CastTransport" rule intact even for this Native-specific step — see
/// `CastManager.submitNativePairingCode`'s own doc comment for why that
/// method exists at all.
///
/// Returns `true` once pairing (and the resulting connect) succeeded,
/// `false`/`null` if the person cancelled or pairing failed and they gave
/// up rather than retrying.
Future<bool?> showNativePairingCodeDialog(
  BuildContext context,
  CastDevice device,
) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => KeyboardSafeDialog(
      child: _PairingCodeDialog(device: device),
    ),
  );
}

class _PairingCodeDialog extends StatefulWidget {
  final CastDevice device;
  const _PairingCodeDialog({required this.device});

  @override
  State<_PairingCodeDialog> createState() => _PairingCodeDialogState();
}

class _PairingCodeDialogState extends State<_PairingCodeDialog> {
  final _controller = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _controller.text.trim();
    if (code.isEmpty || _submitting) return;

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      await CastManager.instance.submitNativePairingCode(widget.device, code);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        // NemesisNativeTransport's own exception messages are already
        // written to be person-facing (see NemesisPairingRequiredException
        // and the transport's other thrown exceptions) — shown as-is
        // rather than a generic "something went wrong".
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      alignment: keyboardSafeDialogAlignment,
      backgroundColor: castSheetBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text(
        'Pair with ${widget.device.displayName}',
        style: const TextStyle(color: Colors.white, fontSize: 18),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Enter the code shown on the TV.',
            style: TextStyle(color: Colors.white60),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            autofocus: true,
            enabled: !_submitting,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            style: const TextStyle(
              color: Colors.white,
              fontSize: 28,
              letterSpacing: 10,
              fontWeight: FontWeight.bold,
            ),
            decoration: InputDecoration(
              counterText: '',
              enabledBorder: UnderlineInputBorder(
                borderSide: BorderSide(color: Colors.white.withOpacity(.2)),
              ),
              focusedBorder: const UnderlineInputBorder(
                borderSide: BorderSide(color: castGold),
              ),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: const TextStyle(color: Colors.redAccent, fontSize: 13),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _submitting ? null : _submit,
          child: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: castGold,
                  ),
                )
              : const Text('Pair', style: TextStyle(color: castGold)),
        ),
      ],
    );
  }
}
