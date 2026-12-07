import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitType;

import 'package:app_self_update/app_self_update.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:remote_update_gate/github.dart';
import 'package:remote_update_gate/remote_update_gate.dart';
import 'package:steadfast_downloader/steadfast_downloader.dart';

import 'file_gate_store.dart';
import 'self_update_card.dart';
import 'update_config.dart';
import 'update_flow.dart';

/// Lines from both packages' logs, shown on the home page and kept in
/// `example-log.txt` in the app's support folder.
final log = ValueNotifier<List<String>>(const []);
File? _logFile;

void _log(String line) {
  final time = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp = '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  final lines = [...log.value, '$stamp  $line'];
  // The last 200 lines are plenty for a test run.
  log.value = lines.length > 200 ? lines.sublist(lines.length - 200) : lines;
  try {
    _logFile?.writeAsStringSync('$stamp  $line\n', mode: FileMode.append);
  } on FileSystemException {
    // The on-screen log still has it.
  }
}

/// Without clicks, for testing from a script: `--check` logs what the gate
/// and the updater find, then quits; `--update-now` installs what the gate
/// offers (the app closes and reopens on the new version), or quits.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final version = (await PackageInfo.fromPlatform()).version;
  final support = await getApplicationSupportDirectory();
  await support.create(recursive: true);
  _logFile = File(p.join(support.path, 'example-log.txt'));
  _log('started $version ${args.join(' ')}'.trim());

  final updater = AppSelfUpdate.github(
    owner: UpdateConfig.owner,
    repo: UpdateConfig.repo,
    appId: UpdateConfig.appId,
    publicKeys: UpdateConfig.isSet ? UpdateConfig.publicKeys : [_noKey],
    currentVersion: version,
    // The installer waits for the app's mutex, then reopens it.
    quit: () async {
      await ServicesBinding.instance.exitApplication(AppExitType.required);
    },
    windowsSwitches: const ['/UPDATE'],
    windowsUnattendedSwitches: const ['/NORELAUNCH'],
    // The downloader's own lines show a resume ("resume=yes").
    downloader: SteadfastReleaseDownloader(
      downloader: StreamingDownloader(log: (line) => _log('download: $line')),
    ),
    log: (line) => _log('self-update: $line'),
  );
  final start = await updater.confirmStart();
  _log('start check: ${_describe(start)}');

  final gate = UpdateController(
    currentVersion: version,
    platform: 'windows',
    store: FileGateStore(File(p.join(support.path, 'update-gate.json'))),
    source: UpdateConfig.isSet
        ? GitHubUpdateSource(
            owner: UpdateConfig.owner,
            repo: UpdateConfig.repo,
            platform: 'windows',
            assets: const {'windows': UpdateConfig.installerPattern},
            userAgent: UpdateConfig.appId,
            log: (line) => _log('gate: $line'),
          )
        : null,
    allowedDownloadHosts: const {'github.com'},
  );
  await gate.init();

  if (args.contains('--check') || args.contains('--update-now')) {
    await _withoutClicks(gate, updater, install: args.contains('--update-now'));
    await ServicesBinding.instance.exitApplication(AppExitType.required);
    return;
  }

  runApp(
    ExampleApp(gate: gate, updater: updater, version: version, start: start),
  );
}

Future<void> _withoutClicks(
  UpdateController gate,
  AppSelfUpdate updater, {
  required bool install,
}) async {
  final applied = await gate.refresh(force: true);
  final manifest = gate.manifest;
  _log(
    'gate: ${applied ? gate.status.name : 'check failed'}, '
    'latest ${manifest.latestVersion ?? '-'}, '
    'required ${manifest.unskippableVersion.isEmpty ? '-' : manifest.unskippableVersion}, '
    'link ${gate.downloadUri ?? '-'}',
  );
  if (!install) {
    try {
      final choice = await updater.check();
      final unverified = updater.unverifiedVersion;
      _log(
        choice == null
            ? 'updater: no signed update'
            : 'updater: ${choice.release.version} (${choice.file.name})',
      );
      if (unverified != null) _log('updater: $unverified failed its signature');
    } on UpdateFailure catch (failure) {
      _log('updater: could not look ($failure)');
    }
    return;
  }
  if (!gate.status.isPrompting) {
    _log('nothing to install');
    return;
  }
  final outcome = await installOffered(
    updater,
    offered: manifest.latestVersion,
  );
  _log(outcome.message);
}

/// A placeholder key when the build has none: nothing verifies with it.
final _noKey = base64.encode(List.filled(32, 0));

String _describe(StartCheck start) => switch (start) {
  StartNothing() => 'no update was pending',
  StartInstalled(:final version) => 'updated to $version',
  StartFailed(:final pending) =>
    'the update to ${pending.version} did not start '
        '(attempt ${pending.attempts})',
};

class ExampleApp extends StatelessWidget {
  const ExampleApp({
    super.key,
    required this.gate,
    required this.updater,
    required this.version,
    required this.start,
  });

  final UpdateController gate;
  final AppSelfUpdate updater;
  final String version;
  final StartCheck start;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Self-update example',
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
      ),
      builder: (context, child) => UpdateGate(
        controller: gate,
        cardBuilder: (context, data) =>
            SelfUpdateCard(data: data, updater: updater),
        child: child!,
      ),
      home: HomePage(
        gate: gate,
        updater: updater,
        version: version,
        start: start,
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.gate,
    required this.updater,
    required this.version,
    required this.start,
  });

  final UpdateController gate;
  final AppSelfUpdate updater;
  final String version;
  final StartCheck start;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _checking = false;
  String _readiness = '…';

  @override
  void initState() {
    super.initState();
    _readReadiness();
  }

  Future<void> _readReadiness() async {
    final InstallReadiness readiness;
    try {
      readiness = await widget.updater.readiness();
    } catch (e) {
      _log('readiness could not be read: $e');
      if (mounted) setState(() => _readiness = 'unknown (see the log)');
      return;
    }
    if (!mounted) return;
    setState(
      () => _readiness = switch (readiness) {
        InstallReady() => switch (widget.updater.installer) {
          WindowsInnoInstaller() => 'silent: installs and reopens the app',
          _ => 'by hand: opens the downloaded installer',
        },
        InstallNeedsPermission() => 'needs a permission',
        InstallUnsupported(:final reason) => 'notify only ($reason)',
      },
    );
  }

  Future<void> _check() async {
    setState(() => _checking = true);
    final applied = await widget.gate.refresh(force: true);
    _log(
      applied
          ? 'checked: ${widget.gate.status.name}'
          : 'check failed (see the lines above)',
    );
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Self-update example')),
      body: ListView(
        padding: const EdgeInsetsDirectional.all(24),
        children: [
          Text(
            'Version ${widget.version}',
            style: theme.textTheme.headlineMedium,
          ),
          const SizedBox(height: 8),
          if (widget.start case StartInstalled(:final version))
            Text(
              'Updated to $version.',
              style: TextStyle(color: theme.colorScheme.primary),
            ),
          if (widget.start case StartFailed(:final pending))
            Text(
              'The update to ${pending.version} did not start.',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          const SizedBox(height: 16),
          _Fact(
            'Releases',
            UpdateConfig.isSet
                ? 'github.com/${UpdateConfig.owner}/${UpdateConfig.repo}'
                : 'not set: build with --dart-define-from-file=update_config.json',
          ),
          _Fact('App id', UpdateConfig.appId),
          _Fact('Installer pattern', UpdateConfig.installerPattern),
          _Fact('Targets', widget.updater.targets.join(', ')),
          _Fact('Install', _readiness),
          const SizedBox(height: 16),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: _checking || !UpdateConfig.isSet ? null : _check,
              icon: _checking
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              label: const Text('Check for updates'),
            ),
          ),
          const SizedBox(height: 24),
          Text('Log', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          ValueListenableBuilder(
            valueListenable: log,
            builder: (context, lines, _) => SelectableText(
              lines.isEmpty ? 'Nothing yet.' : lines.join('\n'),
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: Theme.of(context).textTheme.labelLarge),
          ),
          Expanded(child: SelectableText(value)),
        ],
      ),
    );
  }
}
