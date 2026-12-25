import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show AutofillHints, TextInput;
import '../../services/account_store.dart';
import '../../services/jellyfin_services/auth_service.dart';
import '../../services/jellyfin_services/jellyfin_client.dart';
import '../../services/jellyfin_services/storage_service.dart';
import '../../utils/app_fonts.dart';
import '../../utils/responsive.dart';
import '../../widgets/auth/floating_label_field.dart';
import '../../widgets/auth/auth_background.dart';
import '../../widgets/auth/breathing_logo.dart';
import '../../widgets/auth/premium_gold_button.dart';
import '../../widgets/auth/staggered_entrance.dart';
import '../../widgets/auth/quick_connect_dialog.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with SingleTickerProviderStateMixin {
  final usernameController = TextEditingController();
  final passwordController = TextEditingController();

  final _usernameFocus = FocusNode();
  final _passwordFocus = FocusNode();

  bool loading = false;
  String? error;
  bool _obscurePassword = true;

  // Tracks whether this screen already told the platform's Autofill
  // framework (device password manager) whether to save the entered
  // credentials, so dispose()'s safety-net call below doesn't fire a
  // second, contradictory finishAutofillContext(shouldSave: false)
  // right after a successful login already committed
  // shouldSave: true.
  bool _autofillFinished = false;

  // Guards _handleBackPressed against a second gesture/press firing
  // while the first disconnect is still in flight (StorageService +
  // JellyfinClient.refresh below are both awaited, so there's a real
  // window where a second back gesture could otherwise re-enter this
  // and double up the navigation).
  bool _disconnecting = false;

  // Guards against a second back gesture re-opening the confirmation
  // dialog on top of itself while it's already showing (PopScope's
  // onPopInvoked fires again on every subsequent back press/gesture).
  bool _confirmingDisconnect = false;

  static const Color gold = Color(0xFFD4AF37);

  late final AnimationController _entrance;

  @override
  void initState() {
    super.initState();
    // Set when a profile switch found that profile's session expired.
    usernameController.text = AccountStore.takePendingLoginUsername() ?? '';
    _entrance = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..forward();
  }

  @override
  void dispose() {
    // Safety net for anyone leaving this screen without ever reaching
    // a successful login (back gesture, app backgrounded mid-entry,
    // etc.) — tells the autofill service not to prompt/save whatever
    // was typed. A no-op if no autofill session is active, and
    // skipped entirely when login() already resolved this explicitly
    // (see _autofillFinished above).
    if (!_autofillFinished) {
      TextInput.finishAutofillContext(shouldSave: false);
    }
    _entrance.dispose();
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    usernameController.dispose();
    passwordController.dispose();
    super.dispose();
  }

  // --- Functionality below is unchanged from the original screen. ---

  Future<void> login() async {
    final server = await StorageService.getServerUrl();

    if (server == null || server.isEmpty) {
      setState(() {
        error = "Server URL not configured.";
      });
      return;
    }

    setState(() {
      loading = true;
      error = null;
    });

    final result = await AuthService.login(
      serverUrl: server,
      username: usernameController.text.trim(),
      password: passwordController.text,
    );

    if (!mounted) return;

    setState(() {
      loading = false;
    });

    if (result.success) {
      // Commits the just-entered username/password to the OS-level
      // Autofill framework — Google's Password Manager, or whichever
      // app the person has set as their device's default autofill
      // service — which is what actually shows the "Save password?"
      // prompt. Nemesis itself never sees or stores the saved
      // credential; this only hands the OS the signal that the
      // attempt succeeded. Must happen before _autofillFinished is
      // read by dispose(), and before navigating away tears this
      // State down.
      TextInput.finishAutofillContext(shouldSave: true);
      _autofillFinished = true;

      // Was `pushReplacementNamed` — that only swaps out the current
      // top-of-stack route ("/login") for "/home"; it doesn't touch
      // whatever's still sitting *underneath* it. Coming from Setup ->
      // "/login" pushed on top -> here, that leftover "/setup" route
      // (or, on a fresh install with a server already configured, the
      // app's own initial route showing this very LoginScreen) stayed
      // in the stack the whole time, just hidden behind Home. Since
      // MainNavScreen's back handling calls
      // `Navigator.of(context, rootNavigator: true).canPop()` to detect
      // an open modal sheet, that leftover route made canPop() report
      // true for an entirely different reason — there being *something*
      // below Home in the stack — which is what let a plain back-press
      // at the Home tab pop straight down to it, landing back on
      // Setup/Login instead of ever reaching the exit-confirmation
      // dialog. `pushNamedAndRemoveUntil(..., (route) => false)` clears
      // every route below the new one out of the stack entirely, so
      // "/home" ends up truly alone at the bottom once logged in.
      Navigator.of(context)
          .pushNamedAndRemoveUntil("/home", (route) => false);
    } else {
      setState(() {
        error = result.message;
      });
    }
  }

  /// Same confirm/cancel dialog as ProfileSettingsScreen's "Disconnect
  /// Server" action — same title, message, and destructive-red
  /// "Disconnect" styling — just shown ahead of the back-gesture flow
  /// here instead of a menu tap.
  Future<bool> _confirmDisconnect() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xff1A1A1A),
        title: const Text(
          "Disconnect Server",
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          "You'll be signed out and the connected server will be "
          "forgotten. You'll need to enter a server address again to "
          "sign back in.",
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text(
              "Cancel",
              style: TextStyle(color: Colors.white54),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              "Disconnect",
              style: TextStyle(
                color: Colors.redAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );

    return result ?? false;
  }

  /// Backs out of the login screen via the phone's back gesture/button
  /// straight into server setup — same "forget this server" flow as
  /// ProfileSettingsScreen's "Disconnect Server" action (logoutServer +
  /// JellyfinClient.refresh), just triggered by the back gesture here
  /// instead of a menu tap, since there's no server-configured account
  /// to just sign out of at this screen the way _logOutUser has. A
  /// confirm/cancel dialog (matching ProfileSettingsScreen's own) is
  /// shown first — the actual disconnect only proceeds if the user
  /// taps "Disconnect"; a cancel or dismiss just closes the dialog and
  /// leaves this screen exactly as it was. The snackbar is shown first
  /// and awaited-around rather than fired and forgotten, so it's
  /// actually visible for a beat before pushNamedAndRemoveUntil tears
  /// this screen down under it.
  Future<void> _handleBackPressed() async {
    if (_disconnecting || _confirmingDisconnect) return;

    // Coming from Setup, Setup is still sitting on the stack right
    // below this route (setup_screen.dart's save() pushes "/login" with
    // a plain pushNamed, deliberately leaving it there — see its own
    // comment). There's nothing to disconnect yet in that case: no
    // login has happened, the server address is just sitting there
    // ready to be edited, so back should be a plain pop straight to
    // it — no confirmation dialog, no logoutServer/JellyfinClient
    // .refresh disconnect flow.
    //
    // Coming from a logout (ProfileSettingsScreen._logOutUser),
    // "/login" was pushed with pushNamedAndRemoveUntil((route) =>
    // false), which clears every route below it — including Setup —
    // so this is the sole route left and canPop() is false. That's
    // the real "forget this server" case the confirmation dialog and
    // disconnect flow below exist for, and it's unchanged.
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return;
    }

    setState(() => _confirmingDisconnect = true);
    final confirmed = await _confirmDisconnect();
    if (!mounted) return;
    setState(() => _confirmingDisconnect = false);

    if (!confirmed) return;

    setState(() => _disconnecting = true);

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text("Disconnecting from server..."),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Color(0xff1A1A1A),
        ),
      );

    await StorageService.logoutServer();
    await JellyfinClient.refresh();

    if (!mounted) return;

    // rootNavigator + removeUntil(false): same reasoning as login()'s
    // own post-sign-in navigation above — this needs to clear
    // whatever's already in the stack (this "/login" route itself,
    // and a leftover "/setup" beneath it when that's how this screen
    // was reached) rather than just pushing another route on top of
    // it, or the back gesture would land right back here.
    Navigator.of(context, rootNavigator: true)
        .pushNamedAndRemoveUntil("/setup", (route) => false);
  }

  /// Quick Connect: approve this device from one that's already signed in.
  Future<void> _startQuickConnect() async {
    final server = await StorageService.getServerUrl();
    if (!mounted) return;
    if (server == null || server.isEmpty) {
      setState(() => error = "Server URL not configured.");
      return;
    }
    FocusScope.of(context).unfocus();
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => QuickConnectDialog(serverUrl: server),
    );
    if (!mounted || ok != true) return;
    TextInput.finishAutofillContext(shouldSave: false);
    _autofillFinished = true;
    Navigator.of(context).pushNamedAndRemoveUntil("/home", (route) => false);
  }

  // --- UI below is a visual redesign matching the new design concept. ---

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Same "intercept every back event and decide for ourselves"
      // pattern MainNavScreen's own PopScope uses — canPop: false
      // means the framework never pops this route on its own, so
      // _handleBackPressed is free to run the disconnect flow first
      // and drive the navigation itself once that's done, instead of
      // the screen popping immediately (straight back to a stale
      // "/setup" underneath, with the server never actually forgotten)
      // and racing it.
      canPop: false,
      onPopInvoked: (didPop) {
        if (didPop) return;
        _handleBackPressed();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: AuthBackground(
        // Was SafeArea here. SafeArea's own build() calls the
        // *unscoped* MediaQuery.of(context) internally, which
        // subscribes it to every MediaQueryData field — including
        // viewInsets.bottom, which the framework updates on every
        // single frame while the keyboard (username/server-address
        // field) is sliding open or closed. Each of those frames forced
        // this entire form — including the StaggeredEntrance-animated
        // logo/heading — to rebuild in lockstep with the keyboard's own
        // animation instead of just letting the already-scrollable
        // SingleChildScrollView shift underneath it. A plain Padding
        // using the aspect-scoped `MediaQuery.paddingOf` below gets the
        // identical safe-area values but only rebuilds when device
        // padding itself actually changes — same fix as Music/Movies/
        // Live TV/Downloads/Search/Home.
        child: Padding(
          padding: MediaQuery.paddingOf(context),
          // Was wrapped in Center, which vertically centered the whole
          // form as a unit in the available space. Dropping that in
          // favor of sitting directly under SafeArea lets the content
          // stack from the top instead, matching the "move everything
          // upward" ask — still scrollable for shorter screens.
          child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              // Constrains the form to a sane max width on tablet/TV so the
              // username/password fields and Sign In button don't stretch
              // edge-to-edge at 1920-3840px; unchanged on phone, where
              // constrainedContentWidth's clamp never engages. Centered
              // via the outer Center, same pattern as Profile's settings
              // screens and setup_screen.dart.
              child: Center(
                child: ConstrainedBox(
                  key: const ValueKey('login_form_constraint'),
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
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: Text(
                        "Welcome Back",
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),

                  const SizedBox(height: 8),

                  StaggeredEntrance(
                    controller: _entrance,
                    start: 0.24,
                    end: 0.8,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: Text(
                        "Sign in to access your library and progress",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.55),
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),

                  const SizedBox(height: 28),

                  StaggeredEntrance(
                    controller: _entrance,
                    start: 0.3,
                    end: 0.9,
                    // ROOT CAUSE of the saved password (OS Autofill)
                    // showing up late: this block holds the live
                    // username/password fields, and the default
                    // StaggeredEntrance slid them up 18px and blurred
                    // them while fading in. Android anchors its saved-
                    // credential suggestion to the focused field's
                    // on-screen rect, so a field that is still moving
                    // and smeared during the entrance (and the route /
                    // splash crossfade overlapping it) pushes the
                    // suggestion out until the motion settles. The
                    // blur layer also stayed wrapped around the fields
                    // for the life of the screen. fadeOnly keeps the
                    // same timing and fade but holds the fields still.
                    fadeOnly: true,
                    // Groups the two fields into one Autofill "form" so
                    // Android's password manager recognizes them as a
                    // username/password pair rather than two unrelated
                    // fields, and so TextInput.finishAutofillContext
                    // (called from login()/dispose() below) has a
                    // client to resolve.
                    child: AutofillGroup(
                      child: Column(
                      children: [
                        FloatingLabelField(
                          label: "Username",
                          controller: usernameController,
                          focusNode: _usernameFocus,
                          prefixIcon: Icons.person_outline,
                          floating: false,
                          autofillHints: const [AutofillHints.username],
                        ),

                        const SizedBox(height: 16),

                        FloatingLabelField(
                          label: "Password",
                          controller: passwordController,
                          focusNode: _passwordFocus,
                          obscureText: _obscurePassword,
                          prefixIcon: Icons.lock_outline,
                          floating: false,
                          autofillHints: const [AutofillHints.password],
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              color: Colors.white.withValues(alpha: 0.4),
                              size: 20,
                            ),
                            onPressed: () {
                              setState(() => _obscurePassword = !_obscurePassword);
                            },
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

                        _buildSignInButton(),

                        const SizedBox(height: 14),

                        _buildQuickConnectButton(),
                      ],
                    ),
                    ),
                  ),

                ],
              ),
                ),
              ),
          ),
        ),
      ),
      ),
    );
  }

  Widget _buildSignInButton() {
    return PremiumGoldButton(
      onTap: login,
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
          : const Text(
              "Sign In",
              style: TextStyle(
                color: Colors.black,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
    );
  }

  Widget _buildQuickConnectButton() {
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: Material(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: loading ? null : _startQuickConnect,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: const [
                Icon(Icons.qr_code_2_rounded, color: gold, size: 20),
                SizedBox(width: 10),
                Text(
                  "Quick Connect",
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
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
