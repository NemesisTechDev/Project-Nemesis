import 'storage_service.dart';

class ImageService {
  static Future<String> getBackdrop(String itemId) async {
    final server = await StorageService.getServerUrl();
    return "$server/Items/$itemId/Images/Backdrop?maxWidth=1920&quality=90";
  }

  static Future<String> getLogo(String itemId) async {
    final server = await StorageService.getServerUrl();
    return "$server/Items/$itemId/Images/Logo?maxWidth=600";
  }

  static Future<String> getPoster(String itemId) async {
    final server = await StorageService.getServerUrl();
    return "$server/Items/$itemId/Images/Primary?maxWidth=500";
  }
}