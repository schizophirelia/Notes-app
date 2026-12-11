import 'package:url_launcher/url_launcher.dart';

/// Build number and repository, stamped in by the GitHub Actions build
/// (`--dart-define`). A build made on a computer shows build 0.
const appBuild = int.fromEnvironment('APP_BUILD');
const appRepo = String.fromEnvironment('APP_REPO');

String get appVersionLabel => appBuild == 0 ? 'Development build' : 'Version 1.0.$appBuild';

/// Opens Obtainium (the free updater) on this app's releases, so it can be
/// added once and then offers each new version. Without Obtainium, opens the
/// releases page instead.
Future<void> openUpdates() async {
  if (appRepo.isEmpty) return;
  final repo = 'https://github.com/$appRepo';
  final ok = await canLaunchUrl(Uri.parse('obtainium://add/$repo'));
  await launchUrl(ok ? Uri.parse('obtainium://add/$repo') : Uri.parse('$repo/releases/latest'),
      mode: LaunchMode.externalApplication);
}
