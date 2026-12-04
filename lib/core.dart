/// The parts of `app_self_update` that need no Flutter: the release
/// model and manifest, sources, the verifier, picking an update, the
/// fetcher (with your own [ReleaseDownloader]), installers and signing.
///
/// Apps import `package:app_self_update/app_self_update.dart`,
/// which adds the default downloader; tools such as the signing CLI import
/// this library.
library;

export 'src/failure.dart';
export 'src/file_check.dart';
export 'src/github_release_source.dart';
export 'src/install/install_kind.dart';
export 'src/install/installer_for_platform.dart';
export 'src/install/linux_installers.dart';
export 'src/install/mac_app_installer.dart';
export 'src/install/manual_installer.dart';
export 'src/install/swap_helper.dart';
export 'src/install/tar_bundle.dart';
export 'src/install/update_installer.dart';
export 'src/install/windows_inno_installer.dart';
export 'src/model.dart';
export 'src/recovery.dart';
export 'src/release_downloader.dart';
export 'src/release_manifest.dart';
export 'src/release_source.dart';
export 'src/signing.dart';
export 'src/targets.dart';
export 'src/update_fetcher.dart';
export 'src/verifier.dart';
