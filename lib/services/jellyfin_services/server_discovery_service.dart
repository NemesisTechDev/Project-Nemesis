import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A Jellyfin server found on the local network via auto-discovery.
class DiscoveredServer {
  final String id;
  final String name;
  final String address;

  const DiscoveredServer({
    required this.id,
    required this.name,
    required this.address,
  });

  @override
  bool operator ==(Object other) =>
      other is DiscoveredServer && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// Finds Jellyfin servers on the LAN using Jellyfin's own UDP
/// auto-discovery protocol: a broadcast datagram containing the
/// literal string "Who is JellyfinServer?" is sent to port 7359, and
/// every Jellyfin server on the subnet that hears it replies (unicast,
/// straight back to the sender) with a JSON payload shaped like
/// `{"Address": "http://192.168.1.10:8096", "Id": "...", "Name": "..."}`.
///
/// This is plain UDP broadcast/reply, not mDNS/multicast, so it needs
/// no permissions beyond ACCESS_WIFI_STATE/ACCESS_NETWORK_STATE —
/// both already declared in AndroidManifest.xml for the Nemesis
/// Native casting discovery — and no new pubspec dependency (dart:io's
/// RawDatagramSocket is enough).
class ServerDiscoveryService {
  static const int _discoveryPort = 7359;
  static const String _discoveryMessage = "Who is JellyfinServer?";

  /// Broadcasts the discovery request and yields each distinct server
  /// (deduped by its Jellyfin server Id) found within [timeout]. The
  /// stream closes itself once the timeout elapses; cancelling the
  /// subscription early (e.g. from a screen's dispose()) also tears
  /// every socket down cleanly via the StreamController's onCancel.
  static Stream<DiscoveredServer> discover({
    Duration timeout = const Duration(seconds: 3),
  }) {
    late final StreamController<DiscoveredServer> controller;
    final sockets = <RawDatagramSocket>[];
    Timer? timeoutTimer;
    final seenIds = <String>{};
    var stopped = false;

    Future<void> stop() async {
      if (stopped) return;
      stopped = true;
      timeoutTimer?.cancel();
      for (final s in sockets) {
        s.close();
      }
      sockets.clear();
    }

    controller = StreamController<DiscoveredServer>(onCancel: stop);

    void handleReply(RawDatagramSocket s) {
      final datagram = s.receive();
      if (datagram == null) return;

      try {
        final decoded = json.decode(utf8.decode(datagram.data));
        if (decoded is! Map) return;

        final address = decoded["Address"] as String?;
        final id = decoded["Id"] as String?;
        final name = decoded["Name"] as String?;

        if (address == null || id == null) return;
        if (!seenIds.add(id)) return; // already reported this one

        controller.add(DiscoveredServer(
          id: id,
          name: (name == null || name.isEmpty) ? address : name,
          address: address,
        ));
      } catch (_) {
        // Not a well-formed Jellyfin discovery reply — ignore it
        // rather than let a stray UDP packet crash discovery.
      }
    }

    // Binds one socket to [localAddress] (or the wildcard address when
    // null) and fires the broadcast request from it. Each socket is
    // its own independent attempt, so a failure on one (an interface
    // that disappears mid-scan, e.g.) never affects the others.
    Future<void> bindAndBroadcast(InternetAddress? localAddress) async {
      if (stopped) return;

      RawDatagramSocket s;
      try {
        s = await RawDatagramSocket.bind(
          localAddress ?? InternetAddress.anyIPv4,
          0,
        );
      } catch (_) {
        return;
      }

      if (stopped) {
        s.close();
        return;
      }

      s.broadcastEnabled = true;
      sockets.add(s);

      s.listen((event) {
        if (event == RawSocketEvent.read) handleReply(s);
      });

      // send() can throw (e.g. "Network is unreachable" while no
      // Wi-Fi/hotspot is connected yet). That must NOT escape: an
      // uncaught throw here used to abort the whole discovery pass
      // before its timeout timer was armed, leaving the stream open
      // forever with sockets still bound — which is exactly the state
      // a screen that keeps re-scanning (waiting for the user to
      // connect to a network) hits first. A failed send just means
      // this socket has nothing to offer on this pass.
      try {
        s.send(
          utf8.encode(_discoveryMessage),
          InternetAddress("255.255.255.255"),
          _discoveryPort,
        );
      } catch (_) {
        // ignore — the next scan tries again.
      }
    }

    () async {
      // Wildcard-bound socket: covers the ordinary case of a single
      // active Wi-Fi network, where the OS's default route already
      // points at the right interface.
      try {
        await bindAndBroadcast(null);
      } catch (_) {
        // Same reasoning as the per-socket send() guard above: one
        // failing socket must never abort the rest of the pass.
      }

      // Plus one socket bound to each active IPv4 interface's own
      // address. This is what makes discovery work while phone-
      // hotspotting to a computer and running the client on that same
      // phone: the hotspot/AP interface only ever carries traffic
      // explicitly sourced from its own address, since the phone's
      // default route points at mobile data (or nowhere) instead of
      // its own hotspot — so the wildcard socket's broadcast never
      // reaches a server sitting on the other end of the hotspot no
      // matter how long the timeout runs. Binding a dedicated socket
      // to each interface's address forces that socket's broadcast out
      // on that specific interface regardless of the default route,
      // covering the hotspot case the same way an ordinary Wi-Fi
      // network already works via the wildcard socket above.
      try {
        final interfaces = await NetworkInterface.list(
          includeLoopback: false,
          type: InternetAddressType.IPv4,
        );

        for (final iface in interfaces) {
          for (final addr in iface.addresses) {
            try {
              await bindAndBroadcast(addr);
            } catch (_) {
              // Skip just this interface.
            }
          }
        }
      } catch (_) {
        // NetworkInterface.list() itself failing is rare (platform/
        // permission quirk) — the wildcard socket above still covers
        // the ordinary-network case, so just skip the per-interface
        // pass rather than failing discovery outright.
      }

      if (stopped) return;

      if (sockets.isEmpty) {
        // No usable network interface to bind/broadcast on at all
        // (e.g. airplane mode) — end the stream with nothing found
        // rather than waiting out the full timeout for nothing.
        if (!controller.isClosed) await controller.close();
        return;
      }

      timeoutTimer = Timer(timeout, () async {
        await stop();
        if (!controller.isClosed) await controller.close();
      });
    }();

    return controller.stream;
  }
}
