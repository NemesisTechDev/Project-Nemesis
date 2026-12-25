import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'storage_service.dart';
import 'jellyfin_client.dart';
import '../account_store.dart';
import '../../utils/server_url_utils.dart';

/// Distinguishes *why* a login attempt failed, so the UI can show an
/// accurate message instead of always assuming a bad password.
enum AuthErrorType {
  none,
  unreachable,      // couldn't connect at all (refused, host not found, no route)
  timeout,          // connected (or tried to) but it took too long
  invalidCredentials, // server responded 401/403 - wrong username/password
  serverError,      // server responded, but with something other than 200/401/403
  unknown,
}

class AuthResult {
  final bool success;
  final AuthErrorType errorType;
  final String message;

  const AuthResult._(this.success, this.errorType, this.message);

  factory AuthResult.success() =>
      const AuthResult._(true, AuthErrorType.none, "");

  factory AuthResult.failure(AuthErrorType type, String message) =>
      AuthResult._(false, type, message);
}

class AuthService {
  static const String _deviceId = "nemesis-flutter-client-001";

  /// Checks that [serverUrl] points to a reachable Jellyfin server,
  /// without authenticating any user. Hits the unauthenticated
  /// `/System/Info/Public` endpoint, which every Jellyfin server exposes
  /// regardless of login state - a 200 there means "this is a real,
  /// reachable Jellyfin server", independent of whether any particular
  /// username/password will work.
  ///
  /// This is what the server-connection screen should call: server
  /// reachability is a property of the URL, not of a login attempt, so
  /// it shouldn't only surface as a side effect of trying to sign in.
  static Future<AuthResult> checkServer(String serverUrl) async {
    final normalizedUrl = ServerUrlUtils.normalize(serverUrl);

    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ));

      final response = await dio.get(
        "$normalizedUrl/System/Info/Public",
        options: Options(validateStatus: (_) => true),
      );

      debugPrint("======================================");
      debugPrint("SERVER CHECK");
      debugPrint("Server: $normalizedUrl");
      debugPrint("Status: ${response.statusCode}");
      debugPrint("Response:");
      debugPrint(response.data?.toString());
      debugPrint("======================================");

      final status = response.statusCode ?? 0;

      if (status != 200) {
        return AuthResult.failure(
          AuthErrorType.serverError,
          "Server returned an unexpected response (HTTP $status). "
              "Double-check the server address is correct.",
        );
      }

      // A 200 from a non-Jellyfin server (e.g. a router login page, or a
      // generic web server) could still slip through, so make sure the
      // body actually looks like Jellyfin's public info payload.
      final data = response.data;
      final looksLikeJellyfin = data is Map && data.containsKey("ProductName");

      if (!looksLikeJellyfin) {
        return AuthResult.failure(
          AuthErrorType.serverError,
          "That address responded, but doesn't look like a Jellyfin server. "
              "Double-check the address and port.",
        );
      }

      return AuthResult.success();
    } on DioException catch (e) {
      debugPrint("======================================");
      debugPrint("SERVER CHECK DIO EXCEPTION");
      debugPrint("Type: ${e.type}");
      debugPrint("Error: ${e.error}");
      debugPrint("Message: ${e.message}");
      debugPrint("======================================");

      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.transformTimeout:
          return AuthResult.failure(
            AuthErrorType.timeout,
            "Connection to the server timed out. "
                "It may be unreachable from this network.",
          );
        case DioExceptionType.connectionError:
        case DioExceptionType.badCertificate:
          return AuthResult.failure(
            AuthErrorType.unreachable,
            _unreachableMessage(normalizedUrl),
          );
        case DioExceptionType.cancel:
          return AuthResult.failure(
            AuthErrorType.unknown,
            "Server check was cancelled.",
          );
        case DioExceptionType.badResponse:
          return AuthResult.failure(
            AuthErrorType.serverError,
            "Server returned an unexpected response. "
                "Double-check the server address is correct.",
          );
        case DioExceptionType.unknown:
          return AuthResult.failure(
            AuthErrorType.unreachable,
            _unreachableMessage(normalizedUrl),
          );
        default:
          return AuthResult.failure(
            AuthErrorType.unknown,
            "Something went wrong connecting to the server.",
          );
      }
    } catch (e, stackTrace) {
      debugPrint("======================================");
      debugPrint("SERVER CHECK UNKNOWN ERROR");
      debugPrint(e.toString());
      debugPrint(stackTrace.toString());
      debugPrint("======================================");
      return AuthResult.failure(
        AuthErrorType.unknown,
        "Something went wrong. Please try again.",
      );
    }
  }

  static Future<AuthResult> login({
    required String serverUrl,
    required String username,
    required String password,
  }) async {
    final normalizedUrl = ServerUrlUtils.normalize(serverUrl);

    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ));

      final response = await dio.post(
        "$normalizedUrl/Users/AuthenticateByName",
        data: {
          "Username": username,
          "Pw": password,
        },
        options: Options(
          validateStatus: (_) => true,
          headers: {
            "Content-Type": "application/json",
            "X-Emby-Authorization":
            'MediaBrowser Client="Project Nemesis", Device="Android", DeviceId="$_deviceId", Version="1.0.0"',
          },
        ),
      );

      debugPrint("======================================");
      debugPrint("LOGIN REQUEST");
      debugPrint("Server: $normalizedUrl");
      debugPrint("Username: $username");
      debugPrint("Status: ${response.statusCode}");
      debugPrint("Response:");
      debugPrint(response.data?.toString());
      debugPrint("======================================");

      final status = response.statusCode ?? 0;

      if (status == 401 || status == 403) {
        return AuthResult.failure(
          AuthErrorType.invalidCredentials,
          "Invalid username or password.",
        );
      }

      if (status != 200) {
        return AuthResult.failure(
          AuthErrorType.serverError,
          "Server returned an unexpected response (HTTP $status). "
              "Double-check the server address is correct.",
        );
      }

      final token = response.data["AccessToken"];
      final user = response.data["User"];

      await StorageService.saveServerUrl(normalizedUrl);
      await StorageService.saveToken(token);
      await StorageService.saveUser(
        user["Id"],
        user["Name"],
      );
      await JellyfinClient.init();
      // Keep this profile in the quick-switch list (token only — the
      // password is never stored).
      await AccountStore.rememberCurrent();

      return AuthResult.success();
    } on DioException catch (e) {
      debugPrint("======================================");
      debugPrint("DIO EXCEPTION");
      debugPrint("Type: ${e.type}");
      debugPrint("Error: ${e.error}");
      debugPrint("Message: ${e.message}");
      debugPrint("Status: ${e.response?.statusCode}");
      debugPrint("Response: ${e.response?.data}");
      debugPrint("Headers: ${e.response?.headers}");
      debugPrint("======================================");

      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.transformTimeout:
          return AuthResult.failure(
            AuthErrorType.timeout,
            "Connection to the server timed out. "
                "It may be unreachable from this network.",
          );
        case DioExceptionType.connectionError:
        case DioExceptionType.badCertificate:
          return AuthResult.failure(
            AuthErrorType.unreachable,
            _unreachableMessage(normalizedUrl),
          );
        case DioExceptionType.cancel:
          return AuthResult.failure(
            AuthErrorType.unknown,
            "Login was cancelled.",
          );
        case DioExceptionType.badResponse:
          return AuthResult.failure(
            AuthErrorType.serverError,
            "Server returned an unexpected response. "
                "Double-check the server address is correct.",
          );
        case DioExceptionType.unknown:
          return AuthResult.failure(
            AuthErrorType.unreachable,
            _unreachableMessage(normalizedUrl),
          );
        // Fallback for any future DioExceptionType values Dio adds —
        // keeps this switch from becoming a hard compile error again
        // the next time Dio's enum grows.
        default:
          return AuthResult.failure(
            AuthErrorType.unknown,
            "Something went wrong connecting to the server.",
          );
      }
    } catch (e, stackTrace) {
      debugPrint("======================================");
      debugPrint("UNKNOWN ERROR");
      debugPrint(e.toString());
      debugPrint(stackTrace.toString());
      debugPrint("======================================");
      return AuthResult.failure(
        AuthErrorType.unknown,
        "Something went wrong. Please try again.",
      );
    }
  }

  // ---------------------------------------------------------------
  // Quick Connect: the signed-in device approves this one by entering a
  // short code (Jellyfin web/app -> Settings -> Quick Connect).
  // ---------------------------------------------------------------

  static Map<String, String> _anonHeaders() => {
        "Content-Type": "application/json",
        "X-Emby-Authorization":
            'MediaBrowser Client="Project Nemesis", Device="Android", DeviceId="$_deviceId", Version="1.0.0"',
      };

  static Dio _shortDio() => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ));

  /// Asks the server for a Quick Connect code. On success the session holds
  /// the code to show and the secret to poll with.
  static Future<QuickConnectStart> startQuickConnect(String serverUrl) async {
    final url = ServerUrlUtils.normalize(serverUrl);
    try {
      final r = await _shortDio().post(
        "$url/QuickConnect/Initiate",
        options: Options(validateStatus: (_) => true, headers: _anonHeaders()),
      );
      final status = r.statusCode ?? 0;
      if (status == 401 || status == 403 || status == 404) {
        return const QuickConnectStart.failure(
            "Quick Connect is turned off on this server. "
            "Ask the server owner to enable it, or sign in with your password.");
      }
      final d = r.data;
      if (status != 200 || d is! Map || d["Secret"] == null || d["Code"] == null) {
        return QuickConnectStart.failure(
            "The server didn't start Quick Connect (HTTP $status).");
      }
      return QuickConnectStart.ok(
          QuickConnectSession('${d["Secret"]}', '${d["Code"]}'));
    } on DioException catch (e) {
      return QuickConnectStart.failure(_dioMessage(e, url));
    } catch (_) {
      return const QuickConnectStart.failure(
          "Something went wrong. Please try again.");
    }
  }

  /// Whether the code has been approved yet.
  static Future<QuickConnectState> pollQuickConnect(
      String serverUrl, String secret) async {
    final url = ServerUrlUtils.normalize(serverUrl);
    try {
      final r = await _shortDio().get(
        "$url/QuickConnect/Connect",
        queryParameters: {"secret": secret},
        options: Options(validateStatus: (_) => true, headers: _anonHeaders()),
      );
      final status = r.statusCode ?? 0;
      if (status == 404 || status == 401 || status == 403) {
        return QuickConnectState.expired;
      }
      final d = r.data;
      if (status == 200 && d is Map && d["Authenticated"] == true) {
        return QuickConnectState.approved;
      }
      return QuickConnectState.pending;
    } catch (_) {
      // A dropped request while waiting isn't fatal; keep polling.
      return QuickConnectState.pending;
    }
  }

  /// Exchanges an approved Quick Connect secret for a session and stores it
  /// exactly like a password sign-in.
  static Future<AuthResult> completeQuickConnect({
    required String serverUrl,
    required String secret,
  }) async {
    final url = ServerUrlUtils.normalize(serverUrl);
    try {
      final r = await _shortDio().post(
        "$url/Users/AuthenticateWithQuickConnect",
        data: {"Secret": secret},
        options: Options(validateStatus: (_) => true, headers: _anonHeaders()),
      );
      final status = r.statusCode ?? 0;
      if (status == 401 || status == 403) {
        return AuthResult.failure(AuthErrorType.invalidCredentials,
            "Quick Connect wasn't approved. Please try again.");
      }
      if (status != 200 || r.data is! Map) {
        return AuthResult.failure(AuthErrorType.serverError,
            "Server returned an unexpected response (HTTP $status).");
      }
      final data = r.data as Map;
      await StorageService.saveServerUrl(url);
      await StorageService.saveToken(data["AccessToken"]);
      await StorageService.saveUser(data["User"]["Id"], data["User"]["Name"]);
      await JellyfinClient.init();
      await AccountStore.rememberCurrent();
      return AuthResult.success();
    } on DioException catch (e) {
      return AuthResult.failure(AuthErrorType.unreachable, _dioMessage(e, url));
    } catch (_) {
      return AuthResult.failure(
          AuthErrorType.unknown, "Something went wrong. Please try again.");
    }
  }

  static String _dioMessage(DioException e, String url) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return "Connection to the server timed out. "
            "It may be unreachable from this network.";
      default:
        return _unreachableMessage(url);
    }
  }

  /// "Couldn't reach the server" message, with a specific hint when the
  /// address is a localhost/loopback address - since that's a common,
  /// confusing mistake (it means "this device", not "my server").
  static String _unreachableMessage(String normalizedUrl) {
    final host = Uri.tryParse(normalizedUrl)?.host.toLowerCase() ?? "";
    final isLoopback = host == "localhost" ||
        host == "127.0.0.1" ||
        host == "::1" ||
        host == "[::1]";

    if (isLoopback) {
      return "Couldn't reach the server at \"$normalizedUrl\". "
          "\"localhost\" only works if the Jellyfin server is running "
          "on this same device — use your server's local IP or domain instead.";
    }

    return "Couldn't reach the server at \"$normalizedUrl\". "
        "Check that the address is correct and that this device can "
        "reach that network.";
  }
}

/// A pending Quick Connect request: show [code], poll with [secret].
class QuickConnectSession {
  final String secret;
  final String code;
  const QuickConnectSession(this.secret, this.code);
}

class QuickConnectStart {
  final QuickConnectSession? session;
  final String message;
  const QuickConnectStart.ok(QuickConnectSession this.session) : message = "";
  const QuickConnectStart.failure(this.message) : session = null;
}

enum QuickConnectState { pending, approved, expired }
