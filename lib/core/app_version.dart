import 'package:package_info_plus/package_info_plus.dart';

/// The installed app's version, read from the APK itself, so About and the
/// drawer always match the build: "v1.3.2 (492)" (versionName and versionCode).
class AppVersion {
  static final Future<String> label = PackageInfo.fromPlatform()
      .then((info) => info.buildNumber.isEmpty ? 'v${info.version}' : 'v${info.version} (${info.buildNumber})')
      .catchError((_) => '');
}
