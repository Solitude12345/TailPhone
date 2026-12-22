import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'app_providers.dart';
import 'shared/tp_text.dart';
import 'client/call_log_page.dart';
import 'client/call_page.dart';
import 'client/client_shell.dart';
import 'client/compose_sms_page.dart';
import 'client/conversation_page.dart';
import 'client/device_detail_page.dart';
import 'client/devices_page.dart';
import 'client/dialer_page.dart';
import 'client/inbox_page.dart';
import 'client/incoming_page.dart';
import 'client/pair_scan_page.dart';
import 'client/remote_control_page.dart';
import 'domain/models.dart';
import 'domain/tailphone_controller.dart';
import 'host/host_authorization_page.dart';
import 'host/host_diagnostics_page.dart';
import 'host/host_lines_page.dart';
import 'host/host_overview_page.dart';
import 'host/host_shell.dart';
import 'onboarding/welcome_page.dart';
import 'settings/about_page.dart';
import 'settings/help_page.dart';
import 'settings/role_switch_page.dart';
import 'settings/settings_page.dart';
import 'tailnet/tailnet_page.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final controller = ref.read(appControllerProvider);
  final router = GoRouter(
    initialLocation: '/',
    redirect: (context, state) => _redirect(controller, state.uri),
    errorBuilder: (context, state) => _RouteErrorPage(location: state.uri.toString()),
    routes: [
      GoRoute(path: '/', builder: (context, state) => const WelcomePage()),
      GoRoute(path: '/tailnet', builder: (context, state) => const TailnetPage()),
      GoRoute(path: '/settings', builder: (context, state) => const SettingsPage()),
      GoRoute(
        path: '/settings/about',
        builder: (context, state) => const AboutPage(),
      ),
      GoRoute(
        path: '/settings/help',
        builder: (context, state) => const HelpPage(),
      ),
      GoRoute(
        path: '/role-switch',
        builder: (context, state) {
          final target = DeviceRoleX.fromWire(state.uri.queryParameters['target']);
          if (target == null) return const _RouteErrorPage(location: '无效的角色切换目标');
          return RoleSwitchPage(key: ValueKey('role-switch-${target.wireName}'), target: target);
        },
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) => ClientShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/client/devices',
                builder: (context, state) => const DevicesPage(),
                routes: [
                  GoRoute(path: 'scan', builder: (context, state) => const PairScanPage()),
                  GoRoute(
                    path: ':hostId',
                    builder: (context, state) => DeviceDetailPage(hostId: state.pathParameters['hostId']!),
                    routes: [
                      GoRoute(
                        path: 'remote',
                        builder: (context, state) => RemoteControlPage(
                          hostId: state.pathParameters['hostId']!,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/client/dialer', builder: (context, state) => const DialerPage()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/client/inbox',
                builder: (context, state) => const InboxPage(),
                routes: [
                  GoRoute(
                    path: 'thread',
                    builder: (context, state) {
                      final query = state.uri.queryParameters;
                      final host = query['host'];
                      final profile = query['profile'];
                      final address = query['address'];
                      if (host == null || profile == null || address == null) {
                        return const _RouteErrorPage(location: '短信会话参数不完整');
                      }
                      final key = ConversationKey(hostId: host, profileId: profile, address: address);
                      return ConversationPage(key: ValueKey('thread-${key.value}'), conversation: key);
                    },
                  ),
                  GoRoute(path: 'new', builder: (context, state) => const ComposeSmsPage()),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/client/log', builder: (context, state) => const CallLogPage()),
            ],
          ),
        ],
      ),
      GoRoute(path: '/client/call', builder: (context, state) => const CallPage()),
      GoRoute(path: '/client/incoming', builder: (context, state) => const IncomingPage()),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) => HostShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/host/overview', builder: (context, state) => const HostOverviewPage()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/host/authorization', builder: (context, state) => const HostAuthorizationPage()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/host/lines', builder: (context, state) => const HostLinesPage()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/host/diagnostics', builder: (context, state) => const HostDiagnosticsPage()),
            ],
          ),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

String? _redirect(TailPhoneController controller, Uri uri) {
  final path = uri.path;
  // 角色切换页在自己的流程里展示进度；流程期间角色可能短暂为 null。
  if (path == '/role-switch') return null;
  final role = controller.role;
  if (role == null) {
    return path == '/' ? null : '/';
  }
  final home = role == DeviceRole.client ? '/client/devices' : '/host/overview';
  final prefix = role == DeviceRole.client ? '/client' : '/host';
  if (path == '/') return controller.tailnetReady ? home : '/tailnet';
  if (path == '/settings' || path.startsWith('/settings/')) return null;
  if (path == '/tailnet') return controller.tailnetReady ? home : null;
  if (!path.startsWith('$prefix/')) return home;
  if (!controller.tailnetReady) return '/tailnet';
  return null;
}

class _RouteErrorPage extends StatelessWidget {
  const _RouteErrorPage({required this.location});

  final String location;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.explore_off_outlined, size: 48, color: Color(0xFF7D8E89)),
                const SizedBox(height: 16),
                TpText('这个页面走丢了', style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 8),
                TpText(
                  location,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => context.go('/'),
                  child: const TpText('回到 TailPhone'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
