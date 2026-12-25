package com.example.nemesis

import android.annotation.TargetApi
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.hardware.SensorManager
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import android.view.OrientationEventListener
import android.view.View
import android.window.SplashScreenView
import androidx.core.view.WindowCompat
import cl.puntito.simple_pip_mode.PipCallbackHelper
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// MainActivity already has to extend AudioServiceActivity (for the
// lock-screen/notification "now playing" widget), so we can't also
// extend simple_pip_mode's PipCallbackHelperActivityWrapper — Kotlin
// only allows one superclass. Wiring the callback helper in manually
// (simple_pip_mode's documented fallback for exactly this situation)
// gets the same PiP callbacks/PipWidget support without the conflict.
class MainActivity : AudioServiceActivity() {
    private val pipCallbackHelper = PipCallbackHelper()

    // "Open With"/"Play With" support (see the matching ACTION_VIEW
    // intent-filter in AndroidManifest.xml, and
    // lib/services/external_media_handler.dart on the Dart side). Two
    // paths feed this same channel: a cold start reads the launch intent
    // once Flutter asks for it (consumeInitialMedia, below) — Flutter
    // asking rather than this side pushing avoids a race against the
    // engine/channel not being ready yet immediately after process
    // start. A warm relaunch — app already running, person picks
    // Nemesis from Open With again — arrives via onNewIntent instead and
    // is pushed to Flutter proactively, since nothing on the Dart side
    // is going to ask for it a second time.
    private val externalMediaChannelName = "com.nemesis.app/external_media"
    private var externalMediaChannel: MethodChannel? = null

    // DLNA/UPnP casting: SSDP discovery (lib/casting/transports/
    // dlna_transport.dart) sends M-SEARCH over UDP multicast. Many Android
    // Wi-Fi stacks drop multicast frames unless an app holds a
    // WifiManager.MulticastLock, so Dart asks us to hold one for exactly
    // as long as the device picker is scanning.
    private val multicastLockChannelName = "com.nemesis.app/multicast_lock"
    private var multicastLock: WifiManager.MulticastLock? = null

    // ---------------------------------------------------------------
    // PLAYER ORIENTATION (com.nemesis.app/orientation)
    // ---------------------------------------------------------------
    // Used by the video player when it closes (see PlayerOrientation in
    // Dart): "exitPlan" says whether Android would keep the screen in
    // landscape once the player's orientation lock is released - that
    // needs auto-rotate on AND the phone physically held on its side. When
    // it would not, Dart turns the screen to portrait BEFORE the player is
    // closed, so the screen underneath is never drawn in landscape first.
    private val orientationChannelName = "com.nemesis.app/orientation"
    private var physicalListener: OrientationEventListener? = null

    /** Physical tilt of the phone in degrees (0..359), -1 = unknown / flat. */
    @Volatile
    private var physicalDegrees = OrientationEventListener.ORIENTATION_UNKNOWN

    /** The system "Auto-rotate" switch (true when it can't be read). */
    private fun autoRotateOn(): Boolean = try {
        Settings.System.getInt(
            applicationContext.contentResolver,
            Settings.System.ACCELEROMETER_ROTATION,
            1,
        ) == 1
    } catch (e: Throwable) {
        true
    }

    /**
     * Starts / stops reading the phone's physical tilt. Reads the
     * accelerometer, not the screen rotation, so it works whatever the app's
     * own orientation lock is. Only on while a video player screen is open.
     */
    private fun setPhysicalTracking(on: Boolean) {
        try {
            if (on) {
                if (physicalListener == null) {
                    physicalListener = object : OrientationEventListener(
                        applicationContext,
                        SensorManager.SENSOR_DELAY_NORMAL,
                    ) {
                        override fun onOrientationChanged(orientation: Int) {
                            physicalDegrees = orientation
                        }
                    }
                }
                physicalListener?.let { if (it.canDetectOrientation()) it.enable() }
            } else {
                physicalListener?.disable()
                physicalListener = null
                physicalDegrees = OrientationEventListener.ORIENTATION_UNKNOWN
            }
        } catch (e: Throwable) {
        }
    }

    private fun setMulticastLock(acquire: Boolean): Boolean {
        return try {
            if (acquire) {
                if (multicastLock == null) {
                    val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE)
                        as? WifiManager ?: return false
                    multicastLock = wifi.createMulticastLock("nemesis-dlna-discovery").apply {
                        setReferenceCounted(false)
                    }
                }
                multicastLock?.let { if (!it.isHeld) it.acquire() }
            } else {
                multicastLock?.let { if (it.isHeld) it.release() }
            }
            true
        } catch (e: Exception) {
            false
        }
    }

    // ---------------------------------------------------------------
    // SEAMLESS NATIVE -> FLUTTER SPLASH HAND-OFF (Android 12+)
    // ---------------------------------------------------------------
    // The launch is ONE continuous splash made of two halves: the Android
    // 12+ system splash (black, Nemesis mark dead centre, 106 x 122 dp - see
    // res/drawable/splash_icon.xml) and NemesisSplashScreen in Flutter
    // (black, the very same mark, same size, same centre). By default the
    // system removes its splash with a fade as soon as this window has
    // drawn ONCE - which happens before Flutter has produced any frame - so
    // the user saw the logo fade away, a bare window, then a second splash
    // appear. Instead we take over the exit: the system splash is kept on
    // screen until Flutter reports that its first frame (the Flutter splash,
    // mark already visible) is displayed, and is then removed with NO
    // animation. Because both halves are pixel-aligned, nothing visibly
    // changes at that moment. A timeout guarantees the system splash can
    // never get stuck on screen.
    private val splashHandler = Handler(Looper.getMainLooper())
    private var systemSplashView: View? = null
    private var flutterFirstFrameDrawn = false
    private var systemSplashRemoved = false

    // Small delay after Flutter's first frame so the frame is certainly
    // composited before the system splash is taken away (avoids a one-frame
    // blink of the bare window).
    private val systemSplashRemoveDelayMs = 80L

    // How long the system splash may wait for Flutter's first frame before
    // it is removed anyway. COLD process: 3 s (Dart main() still has to run
    // and draw the Flutter splash). WARM relaunch - this process already
    // drew Flutter once (e.g. the person taps the media notification /
    // lock-screen widget or uses Open With after swiping the app away
    // while the audio service kept the process alive): the engine and its
    // widget tree already exist, so a first frame arrives almost at once -
    // or never, in which case holding a splash for 3 s only prolongs the
    // blank screen. Set in onCreate.
    private var systemSplashMaxHoldMs = 3000L

    private val launchLogTag = "NemesisLaunch"

    companion object {
        // True once Flutter has displayed a frame in THIS process. The
        // AudioServiceActivity engine outlives the Activity, so a later
        // Activity instance in the same process is a "warm" relaunch.
        @Volatile
        private var flutterDrawnInThisProcess = false
    }

    private val removeSystemSplashRunnable = Runnable {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            removeSystemSplash()
        }
    }

    private fun scheduleSystemSplashRemoval(delayMs: Long) {
        splashHandler.removeCallbacks(removeSystemSplashRunnable)
        splashHandler.postDelayed(removeSystemSplashRunnable, delayMs)
    }

    @TargetApi(Build.VERSION_CODES.S)
    private fun holdSystemSplashUntilFlutterDraws() {
        splashScreen.setOnExitAnimationListener { splashView ->
            systemSplashView = splashView
            if (flutterFirstFrameDrawn) {
                scheduleSystemSplashRemoval(systemSplashRemoveDelayMs)
            } else {
                // Safety net only; normally onFlutterUiDisplayed (below)
                // shortens this to systemSplashRemoveDelayMs.
                scheduleSystemSplashRemoval(systemSplashMaxHoldMs)
            }
        }
    }

    @TargetApi(Build.VERSION_CODES.S)
    private fun removeSystemSplash() {
        if (systemSplashRemoved) return
        val view = systemSplashView as? SplashScreenView ?: return
        systemSplashRemoved = true
        splashHandler.removeCallbacks(removeSystemSplashRunnable)
        Log.i(launchLogTag, "removing system splash (flutterFirstFrameDrawn=$flutterFirstFrameDrawn)")
        try {
            view.remove()
        } catch (e: Exception) {
            // Already removed by the system - nothing to do.
        }
        systemSplashView = null
    }

    // Called by the Flutter embedding once the FlutterView has displayed its
    // first frame, i.e. NemesisSplashScreen is on screen.
    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        flutterFirstFrameDrawn = true
        flutterDrawnInThisProcess = true
        Log.i(launchLogTag, "Flutter first frame displayed (splashHeld=${systemSplashView != null})")
        if (systemSplashView != null) {
            scheduleSystemSplashRemoval(systemSplashRemoveDelayMs)
        }
    }

    override fun onDestroy() {
        splashHandler.removeCallbacksAndMessages(null)
        setPhysicalTracking(false)
        setMulticastLock(false)
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        Log.i(
            launchLogTag,
            "onResume flutterFirstFrameDrawn=$flutterFirstFrameDrawn splashHeld=${systemSplashView != null}",
        )
        // Failsafe: Flutter has drawn but the splash is somehow still held
        // (the removal timer was lost or never armed) - take it away now
        // instead of leaving it over the app.
        if (flutterFirstFrameDrawn && systemSplashView != null) {
            scheduleSystemSplashRemoval(systemSplashRemoveDelayMs)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val warmRelaunch = flutterDrawnInThisProcess
        if (warmRelaunch) {
            systemSplashMaxHoldMs = 700L
        }
        Log.i(
            launchLogTag,
            "onCreate warmRelaunch=$warmRelaunch action=${intent?.action} " +
                "hasData=${intent?.data != null} savedState=${savedInstanceState != null}",
        )

        // WARM RELAUNCH + Open With: the process (and Flutter engine) was
        // still alive but the Activity had been destroyed, so this arrives
        // as a fresh onCreate - NOT onNewIntent - and Dart's one-time
        // consumeInitialMedia (run at its own startup) never happens again.
        // Without this the file was silently ignored. Push it exactly like
        // onNewIntent does; Dart waits until the app is visible first.
        if (warmRelaunch) {
            mediaPayloadFromIntent(intent)?.let { payload ->
                externalMediaChannel?.invokeMethod("onExternalMedia", payload)
            }
        }

        // Take over the exit of the Android 12+ system splash so it stays
        // until the Flutter splash is on screen (see the block above).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            holdSystemSplashUntilFlutterDraws()
        }

        // Belt-and-suspenders edge-to-edge: styles.xml's transparent
        // bar colors handle most devices, but this tells the window
        // itself not to reserve/fit space for the system bars at all,
        // which is what actually fixes it on OEM skins/Android
        // versions that otherwise ignore the theme-only declarations —
        // without it, the app was rendering the visible system-bar
        // strip and side letterboxing seen in landscape.
        WindowCompat.setDecorFitsSystemWindows(window, false)

        // Belt-and-suspenders #2: styles.xml sets statusBarColor/
        // navigationBarColor to transparent, but that alone doesn't
        // stop the OS from painting its own translucent "contrast
        // scrim" over the bars for icon legibility on API 29+ — most
        // visible on 3-button nav, but some OEM skins apply it to the
        // status bar too. There used to be a matching XML theme
        // attribute for this (statusBarContrastEnforced /
        // navigationBarContrastEnforced), but those were removed from
        // the public SDK at compileSdk 36 (AAPT2 can no longer link
        // them, hence them being absent from styles.xml). The Window
        // methods that do the same thing weren't removed, though —
        // they just moved from "set once in XML" to "set once here".
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }

        // Rotation transition: left at the OS default (ROTATE — the
        // classic pivot animation) rather than overriding it.
        //
        // Two other modes were tried and reverted:
        // - ROTATION_ANIMATION_SEAMLESS is a contract, not just a flag —
        //   WindowManagerService freezes the old frame and expects the
        //   app to redraw at the new size within its transition window,
        //   then swaps in cleanly. Flutter's own render surface doesn't
        //   participate in that handshake, so when Flutter didn't
        //   produce a new frame fast enough, WMS had nothing to swap to
        //   and left the frozen old-orientation frame scaled/letterboxed
        //   on screen.
        // - ROTATION_ANIMATION_JUMPCUT (cuts directly to the new frame,
        //   no animation) was tried next and did avoid that specific
        //   freeze, but at the time both of those were being evaluated
        //   against the *actual* root cause of the stuck/squished
        //   rotation frame: MainNavScreen used to swap between two
        //   structurally different Scaffold trees depending on
        //   orientation, forcing Flutter to tear the content Navigator
        //   out of one tree and reparent it into another mid-rotation —
        //   see the doc comment on MainNavScreen.build() for the fix
        //   (one fixed tree shape, values-only changes on rotation).
        //   With that reparenting eliminated, the OS's own transition
        //   was never actually the problem, so there's no longer a
        //   reason to override it — ROTATE is what most apps ship with,
        //   and reverting to it keeps this Activity's window behavior
        //   unsurprising for anyone else who touches this file later.
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pipCallbackHelper.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            externalMediaChannelName,
        )
        externalMediaChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                // Consumed at most once per cold start — mediaPayloadFromIntent
                // clears the intent's data afterward so a later hot-restart,
                // config change, or plain app resume never replays the same
                // file as a fresh "just opened" request.
                "consumeInitialMedia" -> result.success(mediaPayloadFromIntent(intent))

                // Non-consuming peek: is this launch an Open With/Play With
                // of a file? Asked by Dart's main() BEFORE runApp so a
                // cold start for a file can skip the Flutter splash and go
                // straight to the player. Leaves the intent untouched
                // (consumeInitialMedia still gets it afterwards).
                "hasInitialMedia" -> result.success(
                    intent?.action == Intent.ACTION_VIEW && intent?.data != null,
                )

                // LOCAL CASTING: bridges a content:// Uri (an on-device
                // MediaStore song via LocalMusicService, or an Open
                // With/Play With file handed over above) to something
                // LocalCastServer's plain dart:io HTTP server can actually
                // read bytes from — neither the Flutter SDK nor dart:io's
                // File understands the content:// scheme on its own; only
                // ContentResolver, here, does. Handing the raw fd back lets
                // the Dart side open it via /proc/self/fd/<fd>, which behaves
                // like a normal, seekable file for exactly as long as this
                // fd stays open (see "closeContentFd" below).
                "openContentFd" -> {
                    val uriStr = call.argument<String>("uri")
                    if (uriStr == null) {
                        result.success(null)
                    } else {
                        try {
                            val pfd = contentResolver.openFileDescriptor(Uri.parse(uriStr), "r")
                            if (pfd == null) {
                                result.success(null)
                            } else {
                                // detachFd() hands ownership of the raw fd to
                                // the caller — Dart is responsible for
                                // eventually closing it via "closeContentFd"
                                // below; nothing here closes it automatically.
                                result.success(pfd.detachFd())
                            }
                        } catch (e: Exception) {
                            result.error("OPEN_FD_FAILED", e.message, null)
                        }
                    }
                }

                // Releases a fd previously handed out by "openContentFd",
                // once LocalCastServer is done serving it (session ended, or
                // that route was never actually used) — the counterpart to
                // detachFd() above. adoptFd() re-wraps a bare integer fd into
                // something ParcelFileDescriptor knows how to close.
                "closeContentFd" -> {
                    val fd = call.argument<Int>("fd")
                    if (fd != null) {
                        try {
                            ParcelFileDescriptor.adoptFd(fd).close()
                        } catch (e: Exception) {
                            // Already closed, or never valid — nothing more
                            // to do.
                        }
                    }
                    result.success(null)
                }

                // FULL-FOLDER SIDECAR SUBTITLE SCAN (Open With/Play With,
                // any subtitle file name — not just the one exact
                // same-base-name guess mediaPayloadFromIntent already
                // tries via resolveSidecarSubtitle): a single-document
                // Open With grant never extends to listing that
                // document's folder, no matter how correctly a sibling's
                // document id is guessed (see resolveSidecarFileForDocumentUri
                // above, which is exactly why the existing guess can come
                // back empty even when a same-named file really is
                // sitting right there). A real directory listing is the
                // only way to see everything actually in that folder,
                // and scoped storage only allows that once the app holds
                // the "All files access" (MANAGE_EXTERNAL_STORAGE)
                // special permission — the Dart side always makes sure
                // that's granted (ExternalMediaHandler._scanSidecarSubtitles,
                // reusing DownloadManager.ensureStoragePermission) before
                // ever calling this, so it's checked again here purely as
                // a safety net, never assumed.
                "scanSidecarSubtitles" -> {
                    val uriStr = call.argument<String>("uri")
                    if (uriStr == null) {
                        result.success(emptyList<Map<String, String>>())
                    } else {
                        result.success(scanSidecarSubtitleFiles(Uri.parse(uriStr)))
                    }
                }

                else -> result.notImplemented()
            }
        }

        // CAST SUBTITLE STYLE: forwards the user's subtitle style to the
        // connected Chromecast/Google TV via the Cast SDK's own
        // RemoteMediaClient.setTextTrackStyle. Done natively (and via
        // reflection, so this file doesn't need the Cast SDK on the app's
        // own compile classpath — flutter_chrome_cast pulls it in) because
        // the Dart plugin's equivalent could never be confirmed to exist.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            castSubtitleStyleChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setTextTrackStyle" -> {
                    // Answered from the Cast SDK's own result callback (see
                    // applyCastTextTrackStyle), so Dart learns whether the
                    // receiver really accepted the style instead of this
                    // always reporting success.
                    applyCastTextTrackStyle(call.arguments as? Map<*, *>) { failure ->
                        if (failure == null) {
                            result.success(null)
                        } else {
                            result.error("CAST_STYLE_FAILED", failure, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        // DLNA/UPnP discovery: holds/releases the Wi-Fi multicast lock.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            multicastLockChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "acquire" -> result.success(setMulticastLock(true))
                "release" -> result.success(setMulticastLock(false))
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            orientationChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "track" -> {
                    setPhysicalTracking((call.arguments as? Boolean) ?: false)
                    result.success(true)
                }
                "exitPlan" -> result.success(
                    hashMapOf<String, Any>(
                        "autoRotate" to autoRotateOn(),
                        "degrees" to physicalDegrees,
                    ),
                )
                else -> result.notImplemented()
            }
        }

        // In-app updater's Android side (see AppUpdater.kt).
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            AppUpdater.CHANNEL,
        ).setMethodCallHandler { call, result ->
            AppUpdater.handle(this, call, result)
        }

        // MEDIA NOTIFICATION "HIDE" FIX: Android's media-controls widget
        // (lock screen / notification shade) only offers "Hide" when the
        // underlying notification is NOT ongoing, and shows "The current
        // media session cannot be hidden." while it is. Every normal
        // player flips FLAG_ONGOING_EVENT with playback state; audio_service
        // can't (androidNotificationOngoing is one static flag, and `true`
        // is forbidden alongside androidStopForegroundOnPause: false). So
        // Dart tells us the desired state (NemesisAudioHandler) and we
        // re-post audio_service's own notification with just that one flag
        // changed — nothing else about it is touched.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            mediaNotificationChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setOngoing" -> {
                    val ongoing = call.argument<Boolean>("ongoing") ?: false
                    result.success(applyMediaNotificationOngoing(ongoing))
                }
                else -> result.notImplemented()
            }
        }
    }

    private val castSubtitleStyleChannelName = "com.nemesis.app/cast_subtitle_style"

    private val castStyleLogTag = "NemesisCastStyle"

    // Builds a com.google.android.gms.cast.TextTrackStyle from [args] and
    // sends it to the current Cast session's receiver. [done] is called
    // exactly once, on the main thread: null on success, otherwise a short
    // human-readable reason (surfaced to Dart, which logs it and retries).
    //
    // ROOT CAUSE this replaces: the SDK's setTextTrackStyle returns a
    // PendingResult that was thrown away, so "no media session yet" or a
    // receiver rejection were reported to Dart as success — the style push
    // silently did nothing and nothing was ever retried. The result is now
    // awaited (via reflection, like everything else here) and its status
    // reported. Filter logcat by "NemesisCastStyle" to see each outcome.
    private fun applyCastTextTrackStyle(args: Map<*, *>?, done: (String?) -> Unit) {
        var finished = false
        fun finish(failure: String?) {
            if (finished) return
            finished = true
            if (failure == null) {
                android.util.Log.i(castStyleLogTag, "setTextTrackStyle accepted by receiver")
            } else {
                android.util.Log.w(castStyleLogTag, "setTextTrackStyle failed: $failure")
            }
            done(failure)
        }

        if (args == null) {
            finish("missing style arguments")
            return
        }
        try {
            fun int(key: String, fallback: Int): Int =
                (args[key] as? Number)?.toLong()?.toInt() ?: fallback

            val contextClass = Class.forName("com.google.android.gms.cast.framework.CastContext")
            val sessionManagerClass = Class.forName("com.google.android.gms.cast.framework.SessionManager")
            val castSessionClass = Class.forName("com.google.android.gms.cast.framework.CastSession")
            val clientClass = Class.forName("com.google.android.gms.cast.framework.media.RemoteMediaClient")
            val styleClass = Class.forName("com.google.android.gms.cast.TextTrackStyle")

            val castContext = contextClass
                .getMethod("getSharedInstance", Context::class.java)
                .invoke(null, applicationContext)
            if (castContext == null) {
                finish("Cast context unavailable")
                return
            }
            val sessionManager = contextClass.getMethod("getSessionManager").invoke(castContext)
            if (sessionManager == null) {
                finish("Cast session manager unavailable")
                return
            }
            val castSession = sessionManagerClass.getMethod("getCurrentCastSession").invoke(sessionManager)
            if (castSession == null) {
                finish("no current Cast session")
                return
            }
            val client = castSessionClass.getMethod("getRemoteMediaClient").invoke(castSession)
            if (client == null) {
                finish("no remote media client")
                return
            }

            val style = styleClass.getDeclaredConstructor().newInstance()
            val i = Int::class.javaPrimitiveType
            fun setInt(name: String, value: Int) {
                styleClass.getMethod(name, i).invoke(style, value)
            }
            setInt("setForegroundColor", int("foregroundColor", 0xFFFFFFFF.toInt()))
            // 0 is the SDK's "unspecified" sentinel and is left out of the
            // message (receiver then draws its own black box); Dart already
            // sends a non-zero fully-transparent value, and this fallback
            // matches it.
            setInt("setBackgroundColor", int("backgroundColor", 0x00000001))
            setInt("setEdgeType", int("edgeType", 0))
            setInt("setEdgeColor", int("edgeColor", 0xFF000000.toInt()))
            setInt("setFontStyle", int("fontStyle", 0))
            setInt("setFontGenericFamily", int("fontGenericFamily", 0))
            setInt("setWindowType", int("windowType", 0))
            setInt("setWindowColor", int("windowColor", 0x00000001))
            val scale = (args["fontScale"] as? Number)?.toFloat() ?: 1.0f
            styleClass.getMethod("setFontScale", Float::class.javaPrimitiveType)
                .invoke(style, scale)

            val pending = clientClass.getMethod("setTextTrackStyle", styleClass).invoke(client, style)
            if (pending == null) {
                finish(null)
                return
            }

            // Await the SDK's PendingResult so a rejected/ignored style is
            // reported instead of looking like success.
            val callbackClass = Class.forName("com.google.android.gms.common.api.ResultCallback")
            val resultClass = Class.forName("com.google.android.gms.common.api.Result")
            val statusClass = Class.forName("com.google.android.gms.common.api.Status")
            val pendingClass = Class.forName("com.google.android.gms.common.api.PendingResult")
            val callback = java.lang.reflect.Proxy.newProxyInstance(
                callbackClass.classLoader,
                arrayOf(callbackClass),
            ) { proxy, method, callArgs ->
                when (method.name) {
                    "onResult" -> {
                        try {
                            val status = resultClass.getMethod("getStatus").invoke(callArgs?.get(0))
                            val ok = statusClass.getMethod("isSuccess").invoke(status) as Boolean
                            val code = statusClass.getMethod("getStatusCode").invoke(status) as Int
                            finish(if (ok) null else "receiver did not accept the style (status $code)")
                        } catch (e: Exception) {
                            // Couldn't read the status — the call itself
                            // went through, so don't report a false failure.
                            finish(null)
                        }
                        null
                    }
                    "hashCode" -> System.identityHashCode(proxy)
                    "equals" -> proxy === callArgs?.get(0)
                    "toString" -> "NemesisCastStyleCallback"
                    else -> null
                }
            }
            pendingClass.getMethod("setResultCallback", callbackClass).invoke(pending, callback)

            // Safety net: never leave the Dart call hanging.
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                finish("no reply from the receiver in time")
            }, 5000)
        } catch (e: java.lang.reflect.InvocationTargetException) {
            finish(
                e.targetException?.message ?: e.targetException?.javaClass?.simpleName
                    ?: "Cast SDK call failed"
            )
        } catch (e: Exception) {
            finish(e.message ?: e.javaClass.simpleName)
        }
    }

    // audio_service's fixed NOTIFICATION_ID (AudioService.java).
    private val audioServiceNotificationId = 1124
    private val mediaNotificationChannelName = "com.nemesis.app/media_notification"

    // Returns true if the notification exists and now has the requested
    // state (including "already had it"); false if there's nothing to
    // update yet (service not started / notification not posted).
    private fun applyMediaNotificationOngoing(ongoing: Boolean): Boolean {
        return try {
            val nm = applicationContext
                .getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val active = nm.activeNotifications.firstOrNull {
                it.id == audioServiceNotificationId && it.packageName == packageName
            } ?: return false
            val notification = active.notification
            val isOngoing = (notification.flags and Notification.FLAG_ONGOING_EVENT) != 0
            if (isOngoing == ongoing) return true
            notification.flags = if (ongoing) {
                notification.flags or Notification.FLAG_ONGOING_EVENT
            } else {
                notification.flags and Notification.FLAG_ONGOING_EVENT.inv()
            }
            nm.notify(audioServiceNotificationId, notification)
            true
        } catch (e: Exception) {
            false
        }
    }

    // Fires when the app is already running (singleTop keeps this same
    // Activity instance around) and the person picks Nemesis from Open
    // With/Play With again — a fresh onCreate never happens in that case,
    // so this is the only place a second (or third...) file gets noticed.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        Log.i(launchLogTag, "onNewIntent action=${intent.action} hasData=${intent.data != null}")

        mediaPayloadFromIntent(intent)?.let { payload ->
            externalMediaChannel?.invokeMethod("onExternalMedia", payload)
        }
    }

    // Builds the {uri, mimeType, displayName, artworkBytes, title, artist,
    // album, subtitleContent, subtitleFileName, lyricsContent,
    // lyricsFileName} payload Flutter expects from an ACTION_VIEW intent
    // carrying a local audio/video file, or null if this intent isn't one
    // of those (including: already consumed once — see the
    // `intent.data = null` below). Uri permission for a content:// Uri
    // delivered this way is granted for as long as this Activity's task
    // is alive, which comfortably covers the single playback session this
    // is used for.
    private fun mediaPayloadFromIntent(source: Intent?): Map<String, Any?>? {
        if (source == null || source.action != Intent.ACTION_VIEW) return null
        val uri = source.data ?: return null

        val mimeType = source.type ?: contentResolver.getType(uri)
        val displayName = resolveDisplayName(uri)
        val extras = resolveEmbeddedMediaExtras(uri, mimeType)
        val sidecarSubtitle = resolveSidecarSubtitle(uri, mimeType)
        // Lyrics counterpart to the subtitle sidecar above — see
        // resolveSidecarLyrics's own doc comment.
        val sidecarLyrics = resolveSidecarLyrics(uri, mimeType)

        // Prevents this exact file from being "reopened" again on a later
        // resume/config change/hot-restart — Flutter only ever sees it once.
        source.data = null

        return mapOf(
            "uri" to uri.toString(),
            "mimeType" to mimeType,
            "displayName" to displayName,
            "artworkBytes" to extras.artwork,
            "title" to extras.title,
            "artist" to extras.artist,
            "album" to extras.album,
            // CASTING FIX (Google Cast seek bar/controls dead for an Open
            // With/Play With file): Dart's ExternalMediaHandler used to
            // build every one of these MediaItems with `runtime` left at
            // its zero default — there was never a Jellyfin RunTimeTicks
            // field to read one from. GoogleCastTransport.load() only
            // seeds `session.duration` (what CastSeekBar's slider gates
            // its own `onChanged` on — see that widget's own doc comment)
            // from `item.runtime`; with that permanently zero, the seek
            // bar stayed disabled for the whole session unless/until the
            // receiver happened to report a real duration back on its
            // own, which isn't reliable for a file served off this app's
            // own ad-hoc LocalCastServer rather than a real Jellyfin
            // stream. MediaMetadataRetriever already has a data source
            // open for title/artist/album/artwork above (or opens one
            // below for video) — reading duration off the same retriever
            // pass is effectively free.
            "durationMs" to extras.durationMs,
            // CASTING FIX (no artwork/poster on the TV, or on this app's
            // own casting screens, for an Open With/Play With video):
            // resolveEmbeddedMediaExtras() below now decodes the video's
            // first frame as a substitute poster/backdrop for exactly
            // this case — see that function's own doc comment for why
            // this is a separate field from `artworkBytes` rather than
            // reusing it.
            "videoFrameBytes" to extras.videoFrame,
            "subtitleContent" to sidecarSubtitle?.content,
            "subtitleFileName" to sidecarSubtitle?.fileName,
            "lyricsContent" to sidecarLyrics?.content,
            "lyricsFileName" to sidecarLyrics?.fileName,
        )
    }

    private data class EmbeddedMediaExtras(
        val artwork: ByteArray?,
        val title: String?,
        val artist: String?,
        val album: String?,
        val durationMs: Long?,
        val videoFrame: ByteArray?,
    )

    // Mirrors on_audio_query's queryArtwork on the Dart side — same idea
    // (pull whatever cover art/tags are embedded in the file itself), just
    // via MediaMetadataRetriever instead, since this file was handed to us
    // directly by "Open With" rather than looked up from MediaStore, so
    // there's no MediaStore artwork/tag columns to query against. Artwork,
    // duration, and the title/artist/album tags are pulled from the same
    // retriever pass (rather than several separate setDataSource calls) so
    // a slow/remote content:// provider only pays that cost once.
    //
    // CASTING FIX: video used to skip this function's retriever pass
    // entirely and return every field null — reasonable for cover-art/tag
    // purposes (a decoded video frame isn't a song's "cover", and a video's
    // title/artist tags aren't used anywhere), but that also meant a
    // video's real duration and a usable poster/backdrop image were never
    // read at all. Both are needed now: duration for Google Cast's seek
    // bar (see the "durationMs" doc comment where this is packaged into
    // the payload map), and a decoded frame as a substitute poster/backdrop
    // for casting screens and the Cast receiver's own now-playing card,
    // since an Open With/Play With file has no Jellyfin poster to fall
    // back on the way a normal library title does. So video now runs the
    // same retriever pass as audio, just reading a different subset of
    // fields from it (duration + a frame, never the artwork/title/artist/
    // album fields that don't mean anything for a video file).
    private fun resolveEmbeddedMediaExtras(uri: Uri, mimeType: String?): EmbeddedMediaExtras {
        val isVideo = mimeType?.startsWith("video/") == true

        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(this, uri)

            val durationMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()

            if (isVideo) {
                EmbeddedMediaExtras(
                    artwork = null,
                    title = null,
                    artist = null,
                    album = null,
                    durationMs = durationMs,
                    videoFrame = extractVideoFrame(retriever),
                )
            } else {
                EmbeddedMediaExtras(
                    artwork = retriever.embeddedPicture,
                    title = retriever
                        .extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)
                        ?.trim()?.takeIf { it.isNotEmpty() },
                    artist = retriever
                        .extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)
                        ?.trim()?.takeIf { it.isNotEmpty() },
                    album = retriever
                        .extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM)
                        ?.trim()?.takeIf { it.isNotEmpty() },
                    durationMs = durationMs,
                    videoFrame = null,
                )
            }
        } catch (e: Exception) {
            EmbeddedMediaExtras(null, null, null, null, null, null)
        } finally {
            try {
                retriever.release()
            } catch (e: Exception) {
                // Already released/never opened — nothing to do.
            }
        }
    }

    // CASTING FIX: decodes a JPEG-encoded first frame to stand in for a
    // poster/backdrop image — an Open With/Play With video has no
    // Jellyfin-side artwork of any kind, so without this, casting screens
    // and the Cast receiver's own now-playing card had nothing to show but
    // a blank/placeholder background for one. `getFrameAtTime(1_000_000L,
    // OPTION_CLOSEST_SYNC)` grabs the nearest sync frame to the 1-second
    // mark rather than frame zero — a lot of files open on a black frame
    // or a fade-in, and one second in is usually past that without being
    // far enough in to risk running past a very short clip (still clamped
    // safely by the retriever itself if it is). Falls back to an explicit
    // frame-zero request if the 1-second grab comes back null (a clip
    // shorter than one second, or a source the retriever can't seek
    // within), and gives up gracefully (no frame) rather than throwing if
    // both fail. JPEG at 85 quality, the same tradeoff on-device chart/
    // thumbnail encoding elsewhere in this app already uses — this is a
    // one-off displayed at backdrop/poster size, not something worth PNG's
    // larger, lossless cost.
    private fun extractVideoFrame(retriever: MediaMetadataRetriever): ByteArray? {
        val frame = try {
            retriever.getFrameAtTime(1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
        } catch (e: Exception) {
            null
        } ?: return null

        return try {
            java.io.ByteArrayOutputStream().use { stream ->
                frame.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, stream)
                stream.toByteArray()
            }
        } catch (e: Exception) {
            null
        } finally {
            frame.recycle()
        }
    }

    private data class SidecarFile(val content: String, val fileName: String)

    private val subtitleSidecarExtensions = listOf("srt", "vtt", "ass", "ssa")
    private val lyricsSidecarExtensions = listOf("lrc")

    // A video/song opened via Open With/Play With has no Jellyfin item
    // behind it (see ExternalMediaHandler's own doc comment), so there's
    // nowhere to pull embedded subtitle/lyrics *metadata* from the way a
    // normal library title does. What a lot of these files DO have,
    // though — especially anything downloaded rather than shot/recorded
    // on-device — is a same-named sidecar sitting right next to them
    // (.srt/.vtt/.ass/.ssa for a video's subtitles, .lrc for a song's
    // lyrics). This looks for one of [extensions] and, if found, reads it
    // and hands the raw text back so the Dart side
    // (PlayerManager._reapplyCachedSubtitleIfAny for subtitles,
    // LyricsScreen._loadFromDownloadedLyrics for lyrics) can load it
    // exactly like a remembered OpenSubtitles download / a
    // DownloadManager song's own lyrics sidecar — no muxed track or
    // Jellyfin lookup required either way. Shared by both
    // resolveSidecarSubtitle and resolveSidecarLyrics below, which differ
    // only in which extensions they look for and which media type they
    // skip themselves for.
    private fun resolveSidecarFile(uri: Uri, extensions: List<String>): SidecarFile? {
        return try {
            when (uri.scheme) {
                "file" -> resolveSidecarFileForFileUri(uri, extensions)
                "content" -> resolveSidecarFileForContentUri(uri, extensions)
                else -> null
            }
        } catch (e: Exception) {
            null
        }
    }

    // Skipped for audio: a song's lyrics come from Jellyfin/LRCLIB or its
    // own .lrc sidecar (see resolveSidecarLyrics below), never a subtitle
    // file.
    private fun resolveSidecarSubtitle(uri: Uri, mimeType: String?): SidecarFile? {
        if (mimeType?.startsWith("audio/") == true) return null
        return resolveSidecarFile(uri, subtitleSidecarExtensions)
    }

    // Lyrics counterpart to resolveSidecarSubtitle immediately above — see
    // resolveSidecarFile's doc comment for the shared "same-named sidecar
    // file" lookup both of these share.
    //
    // Skipped for video: a video's subtitle comes from
    // resolveSidecarSubtitle above, never a .lrc file.
    private fun resolveSidecarLyrics(uri: Uri, mimeType: String?): SidecarFile? {
        if (mimeType?.startsWith("video/") == true) return null
        return resolveSidecarFile(uri, lyricsSidecarExtensions)
    }

    // The reliable case: a plain file:// Uri (still what some simpler/
    // older file managers hand back) is just a real path on disk, so its
    // sibling directory can be listed directly.
    private fun resolveSidecarFileForFileUri(uri: Uri, extensions: List<String>): SidecarFile? {
        val path = uri.path ?: return null
        return resolveSidecarSiblingForFile(java.io.File(path), extensions)
    }

    // Shared by the file:// branch above and the MediaStore real-path
    // branch below — a same-named sibling in [file]'s own directory,
    // found via plain java.io.File. This never needs a per-directory SAF
    // grant, which is exactly why it's tried first/preferred over the
    // docId-guessing fallback further down.
    private fun resolveSidecarSiblingForFile(file: java.io.File, extensions: List<String>): SidecarFile? {
        val parent = file.parentFile ?: return null
        val baseName = file.nameWithoutExtension
        if (baseName.isEmpty()) return null

        for (ext in extensions) {
            val candidate = java.io.File(parent, "$baseName.$ext")
            if (candidate.exists() && candidate.canRead()) {
                return try {
                    SidecarFile(candidate.readText(), candidate.name)
                } catch (e: Exception) {
                    null
                }
            }
        }
        return null
    }

    // LYRICS/SUBTITLE SIDECAR FIX (Open With/Play With from most real
    // apps, not just the system Files app): a content:// Uri handed over
    // this way is very often a plain MediaStore Uri — picking a song out
    // of another music app's own local library, or out of most file
    // managers' "recent"/"audio" tabs, all resolve through MediaStore
    // rather than a genuine SAF DocumentsProvider tree — and MediaStore
    // still happily answers MediaStore.MediaColumns.DATA with the real
    // on-disk path for a Uri this app already holds a read grant for,
    // legacy-external-storage or not (see AndroidManifest's
    // requestLegacyExternalStorage). That's the exact same real path
    // LocalMusicService's on-device library songs already get from
    // on_audio_query for their own sidecar lookup (see that service's
    // _resolveSidecarLyrics) — which is why "on this device" lyrics have
    // always worked reliably while Open With/Play With's old
    // docId-guessing-only approach below silently failed for the large
    // majority of real launches: DocumentsContract.getDocumentId() just
    // throws for a non-document Uri like this, so every MediaStore-shaped
    // handoff fell straight through to "no sidecar found" even when the
    // file's sibling .lrc/.srt really was sitting right there on disk.
    private fun resolveRealPathForContentUri(uri: Uri): String? {
        return try {
            contentResolver.query(
                uri,
                arrayOf(MediaStore.MediaColumns.DATA),
                null,
                null,
                null,
            )?.use { cursor ->
                val dataIndex = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                if (dataIndex >= 0 && cursor.moveToFirst()) {
                    cursor.getString(dataIndex)?.takeIf { it.isNotEmpty() }
                } else {
                    null
                }
            }
        } catch (e: Exception) {
            // A genuine SAF DocumentsProvider Uri (system Files app,
            // cloud-storage providers) generally doesn't expose this
            // column at all and throws here — not a real path, fall
            // through to the docId-guessing branch below.
            null
        }
    }

    private fun resolveSidecarFileForContentUri(uri: Uri, extensions: List<String>): SidecarFile? {
        resolveRealPathForContentUri(uri)?.let { path ->
            resolveSidecarSiblingForFile(java.io.File(path), extensions)?.let { return it }
        }
        return resolveSidecarFileForDocumentUri(uri, extensions)
    }

    // FULL-FOLDER SIDECAR SUBTITLE SCAN: every .srt/.vtt/.ass/.ssa file
    // actually sitting in the same folder as [uri]'s video, any name —
    // what "scanSidecarSubtitles" above exists to expose to Dart. Unlike
    // every other sidecar lookup in this file, this needs a genuine
    // directory listing rather than one guessed sibling filename, which
    // is exactly what a single-document Open With/Play With grant can
    // never allow (see resolveSidecarFileForDocumentUri's own doc
    // comment) — the only way around that under scoped storage is the
    // "All files access" special permission, checked here as a safety
    // net even though the Dart caller already made sure of it first.
    //
    // Getting an actual filesystem path to list also needs more than
    // resolveRealPathForContentUri's MediaStore.DATA query alone
    // supports — that only ever works for a MediaStore-backed Uri, not
    // the system Files app's own document tree, which is what "opened
    // from the system Files app" (this feature's actual target) hands
    // over instead. resolveAbsolutePathForExternalStorageDocument below
    // covers that provider specifically. Any other provider this can't
    // decode a real path for (a third-party file manager's own opaque
    // document ids, a genuine cloud-storage provider) just comes back
    // empty here, same as if this function didn't exist — the caller
    // then falls back to the old single-guess result.
    private fun scanSidecarSubtitleFiles(uri: Uri): List<Map<String, String>> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            !Environment.isExternalStorageManager()
        ) {
            return emptyList()
        }

        val realPath = resolveRealPathForContentUri(uri)
            ?: resolveAbsolutePathForExternalStorageDocument(uri)
            ?: (if (uri.scheme == "file") uri.path else null)
            ?: return emptyList()

        val dir = java.io.File(realPath).parentFile ?: return emptyList()
        if (!dir.isDirectory) return emptyList()

        val matches = try {
            dir.listFiles { f ->
                f.isFile && subtitleSidecarExtensions.any { ext ->
                    f.name.endsWith(".$ext", ignoreCase = true)
                }
            }
        } catch (e: Exception) {
            null
        } ?: return emptyList()

        return matches.sortedBy { it.name }.mapNotNull { file ->
            try {
                mapOf("content" to file.readText(), "fileName" to file.name)
            } catch (e: Exception) {
                // Unreadable for some reason (permissions changed
                // mid-scan, a genuinely corrupt file) — just skip it
                // rather than failing the whole scan over one bad file.
                null
            }
        }
    }

    // Decodes the real absolute path out of a
    // com.android.externalstorage.documents Uri — the system Files
    // app's own provider (docId shaped like "primary:Movies/foo.mkv" for
    // main storage, or "1234-5678:Movies/foo.mkv" for an SD card/USB
    // volume) — since resolveRealPathForContentUri's MediaStore query
    // doesn't understand this provider's Uris at all and always returns
    // null for them. Other file managers/providers use their own opaque
    // document id schemes this can't decode; scanSidecarSubtitleFiles
    // simply finds nothing for those, exactly as it did before this
    // function existed.
    private fun resolveAbsolutePathForExternalStorageDocument(uri: Uri): String? {
        if (uri.authority != "com.android.externalstorage.documents") return null

        val docId = try {
            DocumentsContract.getDocumentId(uri)
        } catch (e: Exception) {
            return null
        }

        val colonIndex = docId.indexOf(':')
        if (colonIndex < 0) return null

        val volume = docId.substring(0, colonIndex)
        val relativePath = docId.substring(colonIndex + 1)
        val root = if (volume.equals("primary", ignoreCase = true)) {
            Environment.getExternalStorageDirectory().path
        } else {
            "/storage/$volume"
        }

        return "$root/$relativePath"
    }

    // Best-effort attempt at a sibling *document* in the same directory
    // as [uri] — only reached now when [uri] didn't resolve to a real
    // path above (i.e. an actual DocumentsProvider Uri). Android's
    // per-URI grant model normally scopes an ACTION_VIEW grant to the
    // exact document handed over, not its siblings, so this only
    // actually finds anything when the provider/OEM combination happens
    // to allow it outside that model. No access just means "no sidecar
    // found," same as any other missing-file case, not a thrown error.
    private fun resolveSidecarFileForDocumentUri(uri: Uri, extensions: List<String>): SidecarFile? {
        val authority = uri.authority ?: return null
        val docId = try {
            DocumentsContract.getDocumentId(uri)
        } catch (e: Exception) {
            return null
        }

        val colonIndex = docId.indexOf(':')
        if (colonIndex < 0) return null

        val root = docId.substring(0, colonIndex)
        val path = docId.substring(colonIndex + 1)
        val slashIndex = path.lastIndexOf('/')
        val dir = if (slashIndex >= 0) path.substring(0, slashIndex) else ""
        val fileName = if (slashIndex >= 0) path.substring(slashIndex + 1) else path
        val dot = fileName.lastIndexOf('.')
        val baseName = if (dot > 0) fileName.substring(0, dot) else fileName
        if (baseName.isEmpty()) return null

        for (ext in extensions) {
            val siblingDocId =
                if (dir.isEmpty()) "$root:$baseName.$ext" else "$root:$dir/$baseName.$ext"
            val siblingFileName = "$baseName.$ext"

            try {
                val bareUri = DocumentsContract.buildDocumentUri(authority, siblingDocId)
                contentResolver.openInputStream(bareUri)?.use { stream ->
                    return SidecarFile(stream.bufferedReader().readText(), siblingFileName)
                }
            } catch (e: Exception) {
                // No sibling under this provider, or no read access to it —
                // either way, just means no sidecar, not a real failure.
            }
        }
        return null
    }

    // OpenableColumns.DISPLAY_NAME is the standard, provider-agnostic way
    // to get a human-readable file name back from an arbitrary content://
    // Uri (file managers, cloud-storage providers, the system picker, etc.
    // all support it). Falls back to the Uri's own last path segment for a
    // plain file:// Uri (which doesn't support this query at all), or if
    // the provider doesn't return a usable column.
    private fun resolveDisplayName(uri: Uri): String? {
        if (uri.scheme == "file") return uri.lastPathSegment

        return try {
            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0 && cursor.moveToFirst()) {
                    cursor.getString(nameIndex)
                } else {
                    null
                }
            }
        } catch (e: Exception) {
            null
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipCallbackHelper.onPictureInPictureModeChanged(isInPictureInPictureMode)
    }
}
