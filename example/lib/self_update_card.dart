import 'package:app_self_update/app_self_update.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remote_update_gate/remote_update_gate.dart';

import 'update_flow.dart';

/// The gate's card, with "Update now" handed to app_self_update: the
/// signed file is downloaded, checked and installed silently, and the app
/// reopens on the new version. When that can't happen (no signed file for
/// this computer, an install the app can't update), it opens the link in
/// the browser, as the gate does by default; never for a release whose
/// signature failed ([AppSelfUpdate.unverifiedVersion]).
class SelfUpdateCard extends StatefulWidget {
  const SelfUpdateCard({super.key, required this.data, required this.updater});

  final UpdateCardData data;
  final AppSelfUpdate updater;

  @override
  State<SelfUpdateCard> createState() => _SelfUpdateCardState();
}

class _SelfUpdateCardState extends State<SelfUpdateCard> {
  bool _working = false;
  double? _progress;
  UpdateAttempt? _outcome;

  Future<void> _update() async {
    setState(() {
      _working = true;
      _progress = null;
      _outcome = null;
    });
    final outcome = await installOffered(
      widget.updater,
      offered: widget.data.manifest.latestVersion,
      onProgress: (got, total) {
        if (!mounted) return;
        setState(() => _progress = total > 0 ? got / total : null);
      },
    );
    if (!mounted) return;
    setState(() {
      _working = false;
      _outcome = outcome;
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final theme = Theme.of(context);
    final version = data.manifest.latestVersion ?? '';
    final message = data.manifest.message.trim();
    return Center(
      child: Card(
        margin: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  data.isForced ? 'Update required' : 'Update available',
                  style: theme.textTheme.titleLarge,
                ),
                if (version.isNotEmpty) Text('Version $version'),
                if (message.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(message),
                ],
                const SizedBox(height: 16),
                if (_working)
                  Semantics(
                    label: 'Downloading the update',
                    child: LinearProgressIndicator(value: _progress),
                  ),
                // News (closing to install) in the usual colour; only a
                // problem in the error colour, with the browser as the way on.
                if (_outcome case (
                  message: final news,
                  problem: false,
                  unverified: _,
                ))
                  Text(news),
                if (_outcome case (
                  message: final problem,
                  problem: true,
                  unverified: final unverified,
                )) ...[
                  Text(
                    problem,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  const SizedBox(height: 8),
                  // The gate's link is the offered release's own file: never
                  // for a release that failed its signature. The repository's
                  // list instead, from the app's own owner and repo.
                  if (unverified)
                    if (widget.updater.releasesPage case final page?)
                      SelectableText('Releases: $page')
                    else
                      const SizedBox.shrink()
                  else
                    TextButton(
                      onPressed: data.hasDownloadTarget ? data.onUpdate : null,
                      child: Text(
                        'Open the download in the browser'
                        '${data.downloadHost == null ? '' : ' (${data.downloadHost})'}',
                      ),
                    ),
                ],
                const SizedBox(height: 16),
                // Wraps onto more lines when narrow or with large text.
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: 8,
                  overflowSpacing: 8,
                  children: [
                    if (data.onSkip case final skip? when !_working)
                      TextButton(onPressed: skip, child: Text(data.skipLabel)),
                    if (data.onContinueOffline case final offline?
                        when !_working)
                      TextButton(
                        onPressed: offline,
                        child: const Text('Continue offline'),
                      ),
                    FilledButton(
                      onPressed: _working ? null : _update,
                      child: Text(_working ? 'Updating…' : 'Update now'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
