import 'dart:io';

final isAndroid_ = Platform.isAndroid;
final isIOS_ = Platform.isIOS;
final isWindows_ = Platform.isWindows;
final isMacOS_ = Platform.isMacOS;
final isLinux_ = Platform.isLinux;
final isWeb_ = false;
final isWebDesktop_ = false;

final isDesktop_ = Platform.isWindows || Platform.isMacOS || Platform.isLinux;

final isWebOnWindows_ = false;
final isWebOnLinux_ = false;
final isWebOnMacOS_ = false;

// A plist may still be present after Installer has closed a launch agent.
Future<bool> macServiceRunning(String name, {bool wakeAgent = false}) async {
  Future<bool> running(String target) async {
    final result = await Process.run('/bin/launchctl', ['print', target]);
    return result.exitCode == 0 &&
        RegExp(r'^\s*state = (.+)$', multiLine: true)
            .firstMatch(result.stdout as String)
            ?.group(1)
            ?.trim() == 'running';
  }

  if (!Platform.isMacOS) return false;
  final uid = await Process.run('/usr/bin/id', ['-u']);
  if (uid.exitCode != 0) return false;
  final label = 'com.carriez.$name';
  final agent = 'gui/${uid.stdout.toString().trim()}/${label}_server';
  if (!await running('system/${label}_service')) return false;
  if (await running(agent)) return true;
  if (!wakeAgent) return false;
  final start = await Process.run('/bin/launchctl', ['kickstart', agent]);
  return start.exitCode == 0 && await running(agent);
}
