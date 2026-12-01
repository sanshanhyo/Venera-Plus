import 'package:venera_plus/foundation/appdata.dart';

enum CloudHomeSubtitleMode { folderName, fileType, parentFolderName }

enum CloudHomeLayoutMode { paged, waterfall }

const cloudHomeSubtitleModeSetting = 'cloudHomeSubtitleMode';
const cloudHomeLayoutModeSetting = 'cloudHomeLayoutMode';

CloudHomeSubtitleMode get cloudHomeSubtitleMode =>
    CloudHomeSubtitleMode.values.firstWhere(
      (mode) => mode.name == appdata.settings[cloudHomeSubtitleModeSetting],
      orElse: () => CloudHomeSubtitleMode.folderName,
    );

CloudHomeLayoutMode get cloudHomeLayoutMode =>
    appdata.settings[cloudHomeLayoutModeSetting] ==
        CloudHomeLayoutMode.waterfall.name
    ? CloudHomeLayoutMode.waterfall
    : CloudHomeLayoutMode.paged;

Future<void> setCloudHomeSubtitleMode(CloudHomeSubtitleMode mode) {
  appdata.settings[cloudHomeSubtitleModeSetting] = mode.name;
  return appdata.saveData(false);
}

Future<void> setCloudHomeLayoutMode(CloudHomeLayoutMode mode) {
  appdata.settings[cloudHomeLayoutModeSetting] = mode.name;
  return appdata.saveData(false);
}
