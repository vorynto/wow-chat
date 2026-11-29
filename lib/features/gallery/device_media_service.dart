import 'package:permission_handler/permission_handler.dart';
import 'package:photo_manager/photo_manager.dart';

/// Access to the device's real photo/video assets, so we can import originals into the vault
/// and then delete them.
///
/// Silent deletion (no per-file system dialog) requires "All files access"
/// (MANAGE_EXTERNAL_STORAGE) — a one-time grant the user enables in system settings. Android
/// provides no way for the app to grant it itself; without it, Android 11+ forces a
/// confirmation dialog on every delete.
class DeviceMediaService {
  /// Request read access to media (needed to list + import).
  Future<bool> ensureReadPermission() async {
    final ps = await PhotoManager.requestPermissionExtend();
    return ps.isAuth || ps.hasAccess;
  }

  Future<bool> hasAllFilesAccess() => Permission.manageExternalStorage.isGranted;

  /// Opens the system "All files access" screen for a one-time grant. Returns whether granted.
  Future<bool> requestAllFilesAccess() async {
    if (await Permission.manageExternalStorage.isGranted) return true;
    final status = await Permission.manageExternalStorage.request();
    return status.isGranted;
  }

  /// All device photos + videos (paged through, not just the first page), newest first.
  Future<List<AssetEntity>> recentAssets({int max = 2000}) async {
    final paths = await PhotoManager.getAssetPathList(
      type: RequestType.common,
      onlyAll: true,
      filterOption: FilterOptionGroup(
        orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
      ),
    );
    if (paths.isEmpty) return [];
    final all = paths.first;
    final total = await all.assetCountAsync;
    final cap = total < max ? total : max;
    const pageSize = 120;
    final out = <AssetEntity>[];
    for (var page = 0; out.length < cap; page++) {
      final batch = await all.getAssetListPaged(page: page, size: pageSize);
      if (batch.isEmpty) break;
      out.addAll(batch);
    }
    return out.length > cap ? out.sublist(0, cap) : out;
  }

  /// True when the OS granted only partial ("limited") photo access, so the picker won't show
  /// everything until the user grants full access.
  Future<bool> hasLimitedAccess() async {
    final ps = await PhotoManager.requestPermissionExtend();
    return ps.hasAccess && !ps.isAuth;
  }

  /// Open the OS UI to pick more photos / grant full access (Android 14+ / iOS limited mode).
  Future<void> presentLimitedPicker() => PhotoManager.presentLimited();

  /// Delete originals by asset id. With All-files access this is silent; otherwise the OS
  /// shows a confirmation dialog. Returns the ids actually deleted.
  Future<List<String>> deleteOriginals(List<String> ids) async {
    if (ids.isEmpty) return const [];
    return PhotoManager.editor.deleteWithIds(ids);
  }
}
