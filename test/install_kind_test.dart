import 'package:app_self_update/core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Windows', () {
    final env = {
      'ProgramFiles': r'C:\Program Files',
      'ProgramFiles(x86)': r'C:\Program Files (x86)',
      'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
    };

    InstallKind windows(
      String exe, {
      bool writable = false,
      bool innoData = true,
    }) => detectInstallKind(
      executable: exe,
      environment: env,
      os: 'windows',
      isWritable: (_) => writable,
      exists: (path) => innoData && path.endsWith(r'\unins000.dat'),
    );

    test('per-user, per-machine and store installs', () {
      expect(
        windows(r'C:\Users\me\AppData\Local\Programs\MyApp\my_app.exe'),
        InstallKind.perUser,
      );
      // Under Programs but not an Inno Setup install (a portable copy,
      // another installer): not one the app's installer updates in place.
      expect(
        windows(
          r'C:\Users\me\AppData\Local\Programs\MyApp\my_app.exe',
          innoData: false,
        ),
        InstallKind.unknown,
      );
      expect(
        windows(r'C:\Program Files\MyApp\my_app.exe'),
        InstallKind.perMachine,
      );
      expect(
        windows(r'C:\Program Files (x86)\MyApp\my_app.exe'),
        InstallKind.perMachine,
      );
      expect(
        windows(r'C:\Program Files\WindowsApps\Me.MyApp_1.0\my_app.exe'),
        InstallKind.packaged,
      );
    });

    test('a build folder or unknown place', () {
      expect(
        windows(r'D:\dev\my_app\build\Release\my_app.exe', writable: true),
        InstallKind.portable,
      );
      expect(windows(r'E:\locked\my_app.exe'), InstallKind.unknown);
    });
  });

  group('Linux', () {
    InstallKind linux(
      String exe, {
      Map<String, String> env = const {},
      bool writable = false,
      bool flatpakInfo = false,
    }) => detectInstallKind(
      executable: exe,
      environment: env,
      os: 'linux',
      isWritable: (_) => writable,
      exists: (path) => flatpakInfo && path == '/.flatpak-info',
    );

    test('AppImage, Flatpak and Snap', () {
      expect(
        linux(
          '/tmp/.mount_x/app',
          env: {'APPIMAGE': '/home/me/App.AppImage', 'APPDIR': '/tmp/.mount_x'},
        ),
        InstallKind.appImage,
      );
      // Inherited from another AppImage (a terminal): not this app's.
      expect(
        linux(
          '/home/me/.local/share/app/app',
          env: {
            'APPIMAGE': '/home/me/Term.AppImage',
            'APPDIR': '/tmp/.mount_t',
          },
          writable: true,
        ),
        InstallKind.portable,
      );
      expect(
        linux('/app/bin/app', env: {'FLATPAK_ID': 'me.app'}),
        InstallKind.packaged,
      );
      expect(linux('/app/bin/app', flatpakInfo: true), InstallKind.packaged);
      expect(
        linux('/snap/app/1/app', env: {'SNAP': '/snap/app/1'}),
        InstallKind.packaged,
      );
    });

    test('a tarball in a writable folder, or the package manager', () {
      expect(
        linux('/home/me/.local/share/app/app', writable: true),
        InstallKind.portable,
      );
      expect(linux('/usr/lib/app/app'), InstallKind.system);
      expect(linux('/opt/app/app'), InstallKind.system);
      expect(linux('/mnt/ro/app'), InstallKind.unknown);
    });
  });

  group('macOS', () {
    InstallKind macos(String exe, {bool writable = true, bool mas = false}) =>
        detectInstallKind(
          executable: exe,
          environment: const {},
          os: 'macos',
          isWritable: (_) => writable,
          exists: (path) => mas && path.endsWith('_MASReceipt/receipt'),
        );

    test('an app in a writable folder, translocated, or from the store', () {
      expect(
        macos('/Applications/My.app/Contents/MacOS/my'),
        InstallKind.portable,
      );
      expect(
        macos(
          '/private/var/folders/x/AppTranslocation/ABC/d/My.app/Contents/MacOS/my',
        ),
        InstallKind.translocated,
      );
      expect(
        macos('/Applications/My.app/Contents/MacOS/my', mas: true),
        InstallKind.packaged,
      );
      expect(
        macos('/Applications/My.app/Contents/MacOS/my', writable: false),
        InstallKind.unknown,
      );
      expect(macos('/usr/local/bin/tool'), InstallKind.unknown);
    });
  });

  test('another system is unknown', () {
    expect(
      detectInstallKind(executable: '/x', environment: const {}, os: 'ios'),
      InstallKind.unknown,
    );
  });

  group('installerForPlatform', () {
    Future<void> quit() async {}

    test('a per-user Windows install gets the silent installer', () {
      final installer = installerForPlatform(
        quit: quit,
        os: 'windows',
        installKind: InstallKind.perUser,
        windowsSwitches: ['/UPDATE'],
        windowsUnattendedSwitches: ['/NORELAUNCH'],
      );

      expect(installer, isA<WindowsInnoInstaller>());
      expect(
        (installer as WindowsInnoInstaller).switchesFor(InstallMode.onQuit),
        contains('/NORELAUNCH'),
      );
    });

    test('everything else gets the manual installer', () {
      expect(
        installerForPlatform(
          quit: quit,
          os: 'windows',
          installKind: InstallKind.perMachine,
        ),
        isA<ManualInstaller>(),
      );
      expect(
        installerForPlatform(
          quit: quit,
          os: 'linux',
          installKind: InstallKind.packaged,
        ),
        isA<ManualInstaller>(),
      );
      expect(
        installerForPlatform(
          quit: quit,
          os: 'macos',
          installKind: InstallKind.portable,
        ),
        isA<MacAppInstaller>(),
      );
      expect(
        installerForPlatform(
          quit: quit,
          os: 'macos',
          installKind: InstallKind.translocated,
        ),
        isA<MacAppInstaller>(),
      );
      expect(
        installerForPlatform(
          quit: quit,
          os: 'linux',
          installKind: InstallKind.system,
        ),
        isA<ManualInstaller>(),
      );
    });

    test(
      'macOS: the installer says why it refuses a disk-image copy',
      () async {
        // Not the manual installer's "can't tell how it was installed".
        final installer = installerForPlatform(
          quit: quit,
          os: 'macos',
          executable: '/Volumes/My App/My App.app/Contents/MacOS/My App',
          installKind: InstallKind.unknown,
        );

        expect(installer, isA<MacAppInstaller>());
        expect(
          await installer.readiness(),
          isA<InstallUnsupported>().having(
            (r) => r.reason,
            'reason',
            contains('disk image'),
          ),
        );
      },
    );

    test('Linux: a folder install swaps, an AppImage is replaced', () {
      expect(
        installerForPlatform(
          quit: quit,
          os: 'linux',
          installKind: InstallKind.portable,
        ),
        isA<LinuxFolderInstaller>(),
      );
      expect(
        installerForPlatform(
          quit: quit,
          os: 'linux',
          installKind: InstallKind.appImage,
        ),
        isA<AppImageInstaller>(),
      );
    });
  });
}
