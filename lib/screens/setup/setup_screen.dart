import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import '../../services/jellyfin_services/auth_service.dart';
import '../../services/jellyfin_services/server_discovery_service.dart';
import '../../services/jellyfin_services/storage_service.dart';
import '../../utils/server_url_utils.dart';
import '../../utils/app_fonts.dart';
import '../../utils/responsive.dart';
import '../../widgets/auth/discovered_servers_list.dart';
import '../../widgets/auth/floating_label_field.dart';
import '../../widgets/auth/auth_background.dart';
import '../../widgets/auth/breathing_logo.dart';
import '../../widgets/auth/premium_gold_button.dart';
import '../../widgets/auth/staggered_entrance.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final controller = TextEditingController();
  final _focusNode = FocusNode();

  bool loading = false;
  String? error;

  // LAN auto-discovery state (Jellyfin's UDP broadcast protocol via
  // ServerDiscoveryService). A single broadcast pass only hears servers
  // that are reachable at that instant, so the screen keeps re-scanning
  // quietly every [_rescanInterval] while it is visible — that is what
  // lets a server show up in real time when the phone joins the
  // network (or the server starts) *after* this screen is already open,
  // instead of only on the next app launch.
  final List<DiscoveredServer> _discovered = [];
  bool _searching = false;
  StreamSubscription<DiscoveredServer>? _discoverySub;

  static const Duration _rescanInterval = Duration(seconds: 4);
  static const Duration _rescanTimeout = Duration(seconds: 2);
  // A listed server is only dropped after it has failed to answer this
  // many consecutive scans, so one lost UDP packet doesn't make a row
  // flicker away and back.
  static const int _maxMisses = 2;

  // While the OS reports no connection at all, only every Nth timer
  // tick scans (a scan is cheap, but pointless most of the time). It
  // deliberately doesn't stop outright: a phone hosting a hotspot for
  // the server's computer can report "no connection" even though its
  // hotspot interface is up, and ServerDiscoveryService is built to
  // find servers on exactly that interface.
  static const int _offlineTickDivisor = 3;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _connectivityDebounce;
  Timer? _followUpScan;
  bool _hasNetwork = true;
  bool _firstConnectivityEvent = true;
  int _tick = 0;

  Timer? _rescanTimer;
  bool _scanInFlight = false;
  DateTime? _scanStartedAt;
  bool _appResumed = true;
  final Map<String, int> _missCount = {};

  static const Color gold = Color(0xFFD4AF37);

  late final AnimationController _entrance;

  @override
  void initState() {
    super.initState();
    _entrance = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..forward();
    WidgetsBinding.instance.addObserver(this);
    _startDiscovery();
  }

  void _startDiscovery() {
    setState(() {
      _searching = true;
      _discovered.clear();
    });
    _missCount.clear();

    // First pass keeps the original 3s timeout and the "searching"
    // spinner; every later pass is silent (see _maybeRescan).
    _runScan(timeout: const Duration(seconds: 3), showSearching: true);

    _rescanTimer?.cancel();
    _rescanTimer = Timer.periodic(_rescanInterval, (_) {
      // Fewer idle scans while there's no network (see
      // _offlineTickDivisor).
      _tick++;
      if (!_hasNetwork && _tick % _offlineTickDivisor != 0) return;
      _maybeRescan();
    });

    _listenForConnectivity();
  }

  /// Faster trigger: the moment the OS reports a network change (Wi-Fi
  /// joined, hotspot up, ethernet plugged in...) scan right away rather
  /// than waiting for the next timer tick. The periodic timer stays as
  /// the fallback, so discovery never depends on this plugin firing.
  void _listenForConnectivity() {
    try {
      final connectivity = Connectivity();

      _connectivitySub = connectivity.onConnectivityChanged.listen(
        _onConnectivityChanged,
        onError: (_) {},
      );

      connectivity.checkConnectivity().then((results) {
        if (!mounted) return;
        _hasNetwork = results.any((r) => r != ConnectivityResult.none);
      }).catchError((_) {});
    } catch (_) {
      // Plugin unavailable on this platform — the timer alone still
      // does the job.
    }
  }

  void _onConnectivityChanged(List<ConnectivityResult> results) {
    final online = results.any((r) => r != ConnectivityResult.none);
    final wasOnline = _hasNetwork;
    _hasNetwork = online;

    // Some platforms replay the current state as the first event.
    if (_firstConnectivityEvent) {
      _firstConnectivityEvent = false;
      if (online == wasOnline) return;
    }

    if (!online) return;

    // Debounced: a network switch often fires several events in a row.
    _connectivityDebounce?.cancel();
    _connectivityDebounce = Timer(const Duration(milliseconds: 500), () {
      // A pass already running may have started before this network
      // was usable, so it would only ever hear silence — restart it.
      _maybeRescan(force: true);
    });

    // The interface's address can still be settling when the event
    // fires; one follow-up pass shortly after covers that.
    _followUpScan?.cancel();
    _followUpScan = Timer(const Duration(milliseconds: 2500), _maybeRescan);
  }

  /// Timer/resume tick: starts a silent background scan, unless one is
  /// already running, the app is backgrounded, another screen (login)
  /// is covering this one, or a connect attempt is in progress.
  ///
  /// [force] abandons a pass that's still running and starts a fresh
  /// one (used on a network change).
  void _maybeRescan({bool force = false}) {
    if (!mounted) return;
    if (!_appResumed || loading) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;

    if (force && _scanInFlight) {
      _discoverySub?.cancel();
      _discoverySub = null;
      _scanInFlight = false;
    }

    if (_scanInFlight) {
      // Watchdog: a pass normally ends within its ~2-3s timeout. If one
      // is somehow still "in flight" long after that, drop it so
      // scanning can't stay wedged for the rest of the visit.
      final started = _scanStartedAt;
      if (started != null &&
          DateTime.now().difference(started) > const Duration(seconds: 10)) {
        _discoverySub?.cancel();
        _discoverySub = null;
        _scanInFlight = false;
      } else {
        return;
      }
    }

    _runScan(timeout: _rescanTimeout, showSearching: false);
  }

  /// One discovery pass. New servers are added the moment they answer;
  /// when the pass ends, servers that didn't answer are aged out.
  void _runScan({required Duration timeout, required bool showSearching}) {
    if (_scanInFlight) return;
    _scanInFlight = true;
    _scanStartedAt = DateTime.now();

    final seenThisScan = <String>{};

    void finish() {
      if (!_scanInFlight) return;
      _scanInFlight = false;
      _discoverySub = null;
      if (!mounted) return;

      setState(() {
        if (showSearching) _searching = false;

        for (final server in List<DiscoveredServer>.from(_discovered)) {
          if (seenThisScan.contains(server.id)) {
            _missCount[server.id] = 0;
            continue;
          }
          final misses = (_missCount[server.id] ?? 0) + 1;
          if (misses >= _maxMisses) {
            _discovered.remove(server);
            _missCount.remove(server.id);
          } else {
            _missCount[server.id] = misses;
          }
        }
      });
    }

    _discoverySub = ServerDiscoveryService.discover(timeout: timeout).listen(
      (server) {
        if (!mounted) return;
        seenThisScan.add(server.id);
        _missCount[server.id] = 0;

        final index = _discovered.indexWhere((d) => d.id == server.id);
        setState(() {
          if (index == -1) {
            _discovered.add(server);
          } else if (_discovered[index].address != server.address ||
              _discovered[index].name != server.name) {
            // Same server, new address/name (e.g. DHCP lease changed).
            _discovered[index] = server;
          }
        });
      },
      onDone: finish,
      onError: (_) => finish(),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    _appResumed = resumed;
    // Coming back to the app (typically after turning Wi-Fi on or
    // connecting to the server's network) — look right away instead of
    // waiting for the next timer tick.
    if (resumed) _maybeRescan();
  }

  /// A discovered server is already known-reachable (it just answered
  /// the broadcast), so tapping it skips straight past manual entry
  /// into the same checkServer -> saveServerUrl -> "/login" flow
  /// save() already runs, with the field filled in for visibility/
  /// consistency with a manually-typed address.
  Future<void> _connectToDiscovered(DiscoveredServer server) async {
    controller.text = server.address;
    await save();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    _connectivityDebounce?.cancel();
    _followUpScan?.cancel();
    _rescanTimer?.cancel();
    _discoverySub?.cancel();
    _entrance.dispose();
    _focusNode.dispose();
    controller.dispose();
    super.dispose();
  }

  // Server reachability is checked here, not on the login screen — this
  // is the "server connection" step, so this is where a bad address,
  // an unreachable host, or a non-Jellyfin server should surface. The
  // login screen that follows only handles username/password auth
  // against a server already confirmed to exist.
  Future<void> save() async {
    if (controller.text.isEmpty) return;

    setState(() {
      loading = true;
      error = null;
    });

    final url = ServerUrlUtils.normalize(controller.text);

    final result = await AuthService.checkServer(url);

    if (!mounted) return;

    if (!result.success) {
      setState(() {
        loading = false;
        error = result.message;
      });
      return;
    }

    await StorageService.saveServerUrl(url);

    if (!mounted) return;

    // pushNamed (not pushReplacementNamed) so this screen stays on the
    // stack under login — otherwise there's nothing left to pop back to
    // and the back gesture/button on login exits the app instead of
    // returning here.
    Navigator.pushNamed(
      context,
      "/login",
    );

    if (!mounted) return;
    setState(() {
      loading = false;
    });
  }

  // --- UI below is a visual redesign only, rebuilt to match the new
  // login screen: no card wrapper, headline/field/button sitting
  // directly on the same accent-to-black background. ---

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: AuthBackground(
        // Was SafeArea here. SafeArea's own build() calls the
        // *unscoped* MediaQuery.of(context) internally, which
        // subscribes it to every MediaQueryData field — including
        // viewInsets.bottom, which the framework updates on every
        // single frame while the keyboard (server-URL field) is sliding
        // open or closed. Each of those frames forced this entire form
        // — including the StaggeredEntrance-animated logo/heading — to
        // rebuild in lockstep with the keyboard's own animation instead
        // of just letting the already-scrollable SingleChildScrollView
        // shift underneath it. A plain Padding using the aspect-scoped
        // `MediaQuery.paddingOf` below gets the identical safe-area
        // values but only rebuilds when device padding itself actually
        // changes — same fix as Music/Movies/Live TV/Downloads/Search/
        // Home/Login.
        child: Padding(
          padding: MediaQuery.paddingOf(context),
          // Was wrapped in Center (with the Column's own
          // mainAxisAlignment.center never actually doing anything,
          // since a SingleChildScrollView's child just shrink-wraps).
          // Sitting directly under SafeArea instead moves everything
          // up to match the login screen's new layout.
          child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              // Constrains the form to a sane max width on tablet/TV so the
              // server-URL field and Continue button don't stretch
              // edge-to-edge at 1920-3840px; unchanged on phone, where
              // constrainedContentWidth's clamp never engages. Centered
              // via the outer Center, same pattern as Profile's settings
              // screens.
              child: Center(
                child: ConstrainedBox(
                  key: const ValueKey('setup_form_constraint'),
                  constraints: BoxConstraints(
                    maxWidth:
                        Responsive.constrainedContentWidth(context, maxWidth: 440),
                  ),
                  child: Column(
                children: [
                  StaggeredEntrance(
                    controller: _entrance,
                    start: 0.0,
                    end: 0.5,
                    child: const BreathingLogo(size: 76),
                  ),

                  const SizedBox(height: 18),

                  StaggeredEntrance(
                    controller: _entrance,
                    start: 0.08,
                    end: 0.6,
                    child: RichText(
                      text: TextSpan(
                        style: AppFonts.dosis(
                          fontSize: 29,
                          fontWeight: FontWeight.bold,
                        ).copyWith(letterSpacing: -0.4),
                        children: const [
                          TextSpan(text: "Project ", style: TextStyle(color: gold)),
                          TextSpan(text: "Nemesis", style: TextStyle(color: Colors.white)),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 6),

                  StaggeredEntrance(
                    controller: _entrance,
                    start: 0.14,
                    end: 0.65,
                    child: Text(
                      "ALL IN ONE",
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.5),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 4,
                      ),
                    ),
                  ),

                  const SizedBox(height: 44),

                  StaggeredEntrance(
                    controller: _entrance,
                    start: 0.2,
                    end: 0.75,
                    child: const Text(
                      "Connect to Server",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),

                  const SizedBox(height: 8),

                  StaggeredEntrance(
                    controller: _entrance,
                    start: 0.24,
                    end: 0.8,
                    child: Text(
                      "Enter your server address to get started",
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.55),
                        fontSize: 14,
                      ),
                    ),
                  ),

                  const SizedBox(height: 28),

                  StaggeredEntrance(
                    controller: _entrance,
                    start: 0.3,
                    end: 0.9,
                    child: Column(
                      children: [
                        FloatingLabelField(
                          label: "Server URL",
                          controller: controller,
                          focusNode: _focusNode,
                          keyboardType: TextInputType.url,
                          prefixIcon: Icons.dns_outlined,
                          floating: false,
                        ),

                        // Auto-discovered LAN servers, shown directly
                        // below the manual entry field so either path
                        // (type an address, or tap a discovered one)
                        // reads as two ways into the same field/flow.
                        AnimatedSize(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOut,
                          alignment: Alignment.topCenter,
                          child: (!_searching && _discovered.isEmpty)
                              ? const SizedBox(width: double.infinity)
                              : Padding(
                                  padding: const EdgeInsets.only(top: 18),
                                  child: DiscoveredServersList(
                                    servers: _discovered,
                                    searching: _searching,
                                    onSelected: _connectToDiscovered,
                                  ),
                                ),
                        ),

                        AnimatedSize(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOut,
                          child: error == null
                              ? const SizedBox(width: double.infinity)
                              : Padding(
                                  padding: const EdgeInsets.only(top: 16),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Icon(Icons.error_outline,
                                          color: Colors.redAccent, size: 18),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          error!,
                                          style: const TextStyle(color: Colors.redAccent),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                        ),

                        const SizedBox(height: 24),

                        _buildContinueButton(),
                      ],
                    ),
                  ),
                ],
              ),
                ),
              ),
          ),
        ),
      ),
    );
  }

  Widget _buildContinueButton() {
    return PremiumGoldButton(
      onTap: save,
      loading: loading,
      child: loading
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                color: Colors.black,
                strokeWidth: 2.4,
              ),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: const [
                Text(
                  "Continue",
                  style: TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
                SizedBox(width: 8),
                Icon(Icons.arrow_forward_rounded, color: Colors.black, size: 20),
              ],
            ),
    );
  }
}
