import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/jellyfin_services/auth_service.dart';

/// Jellyfin Quick Connect: shows a short code, waits for it to be approved on
/// an already signed-in device, then signs in. Pops `true` once signed in.
class QuickConnectDialog extends StatefulWidget {
  final String serverUrl;
  const QuickConnectDialog({super.key, required this.serverUrl});

  @override
  State<QuickConnectDialog> createState() => _QuickConnectDialogState();
}

class _QuickConnectDialogState extends State<QuickConnectDialog> {
  static const Color _gold = Color(0xFFD4AF37);

  QuickConnectSession? _session;
  String? _error;
  bool _starting = true;
  bool _polling = false;
  bool _finishing = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _begin();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _begin() async {
    _timer?.cancel();
    setState(() {
      _starting = true;
      _error = null;
      _session = null;
    });
    final r = await AuthService.startQuickConnect(widget.serverUrl);
    if (!mounted) return;
    if (r.session == null) {
      setState(() {
        _starting = false;
        _error = r.message;
      });
      return;
    }
    setState(() {
      _starting = false;
      _session = r.session;
    });
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _poll());
  }

  Future<void> _poll() async {
    final s = _session;
    if (s == null || _polling || _finishing) return;
    _polling = true;
    final state = await AuthService.pollQuickConnect(widget.serverUrl, s.secret);
    _polling = false;
    if (!mounted) return;
    if (state == QuickConnectState.expired) {
      _timer?.cancel();
      setState(() {
        _session = null;
        _error = "That code expired. Get a new one to try again.";
      });
    } else if (state == QuickConnectState.approved) {
      _timer?.cancel();
      _finishing = true;
      setState(() {});
      final r = await AuthService.completeQuickConnect(
          serverUrl: widget.serverUrl, secret: s.secret);
      if (!mounted) return;
      if (r.success) {
        Navigator.of(context).pop(true);
      } else {
        _finishing = false;
        setState(() {
          _session = null;
          _error = r.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final code = _session?.code;
    return AlertDialog(
      backgroundColor: const Color(0xff1A1A1A),
      title: const Text('Quick Connect', style: TextStyle(color: Colors.white)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_starting || _finishing)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(color: _gold),
                    if (_finishing) ...[
                      const SizedBox(height: 14),
                      const Text('Signing in...',
                          style: TextStyle(color: Colors.white70)),
                    ],
                  ],
                ),
              ),
            )
          else if (code != null) ...[
            const Text(
              'On a device already signed in to this server, open Jellyfin, '
              'go to Settings > Quick Connect and enter this code:',
              style: TextStyle(color: Colors.white70, height: 1.35),
            ),
            const SizedBox(height: 18),
            Center(
              child: Text(
                code.split('').join(' '),
                style: const TextStyle(
                  color: _gold,
                  fontSize: 34,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 2,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: const [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                      color: Colors.white38, strokeWidth: 2),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Waiting for approval...',
                      style: TextStyle(color: Colors.white54, fontSize: 13)),
                ),
              ],
            ),
          ] else if (_error != null)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.error_outline,
                    color: Colors.redAccent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_error!,
                      style: const TextStyle(color: Colors.redAccent)),
                ),
              ],
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _finishing ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
        ),
        if (_session == null && !_starting && !_finishing)
          TextButton(
            onPressed: _begin,
            child: const Text('Get new code',
                style: TextStyle(color: _gold, fontWeight: FontWeight.bold)),
          ),
      ],
    );
  }
}
