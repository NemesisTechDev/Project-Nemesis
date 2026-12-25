import 'package:dio/dio.dart';
import 'storage_service.dart';

class ApiService {
  static const String _deviceId = "nemesis-flutter-client-001";

  final Dio _dio = Dio();

  Future<Map<String, dynamic>> _get(String path) async {
    final server = await StorageService.getServerUrl();
    final token = await StorageService.getToken();

    if (server == null || token == null) {
      throw Exception("Server not configured");
    }

    final response = await _dio.get(
      "$server$path",
      options: Options(
        headers: {
          "Authorization":
          'MediaBrowser Client="Project Nemesis", Device="Android", DeviceId="$_deviceId", Version="1.0.0", Token="$token"',
          "Content-Type": "application/json",
        },
      ),
    );

    return response.data;
  }

  Future<List<dynamic>> _getList(String path) async {
    final server = await StorageService.getServerUrl();
    final token = await StorageService.getToken();

    if (server == null || token == null) {
      throw Exception("Server not configured");
    }

    final response = await _dio.get(
      "$server$path",
      options: Options(
        headers: {
          "Authorization":
          'MediaBrowser Client="Project Nemesis", Device="Android", DeviceId="$_deviceId", Version="1.0.0", Token="$token"',
          "Content-Type": "application/json",
        },
      ),
    );

    return List<dynamic>.from(response.data);
  }

  Future<List<dynamic>> getViews() async {
    final userId = await StorageService.getUserId();

    final data = await _get("/Users/$userId/Views");

    return data["Items"] ?? [];
  }

  Future<List<dynamic>> getResumeItems({int limit = 12}) async {
    final userId = await StorageService.getUserId();

    final data = await _get(
      "/Users/$userId/Items/Resume"
          "?Limit=$limit"
          "&Fields=Overview,Genres,CommunityRating,PrimaryImageAspectRatio"
          "&MediaTypes=Video",
    );

    return data["Items"] ?? [];
  }

  Future<List<dynamic>> getLatestMedia(
      String parentId, {
        int limit = 20,
      }) async {
    final userId = await StorageService.getUserId();

    return await _getList(
      "/Users/$userId/Items/Latest"
          "?ParentId=$parentId"
          "&Limit=$limit"
          "&Fields=Overview,Genres,CommunityRating",
    );
  }

  Future<Map<String, dynamic>> getItem(String itemId) async {
    final userId = await StorageService.getUserId();

    return await _get("/Users/$userId/Items/$itemId");
  }

  Future<List<dynamic>> getSeasons(String seriesId) async {
    final userId = await StorageService.getUserId();

    final data =
    await _get("/Shows/$seriesId/Seasons?UserId=$userId");

    return data["Items"] ?? [];
  }

  Future<List<dynamic>> getEpisodes(
      String seriesId,
      String seasonId,
      ) async {
    final userId = await StorageService.getUserId();

    final data = await _get(
      "/Shows/$seriesId/Episodes"
          "?UserId=$userId"
          "&SeasonId=$seasonId",
    );

    return data["Items"] ?? [];
  }

  Future<List<dynamic>> searchItems(
      String query, {
        int limit = 24,
      }) async {
    final userId = await StorageService.getUserId();

    final data = await _get(
      "/Users/$userId/Items"
          "?SearchTerm=$query"
          "&Recursive=true"
          "&Limit=$limit",
    );

    return data["Items"] ?? [];
  }
}