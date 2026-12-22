import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';
import 'help_content.dart';

/// 「使用帮助」页：内容来自 [kHelpSections]，全部经过 `tr()` 本地化。
class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  static const _sectionIcons = <IconData>[
    Icons.rocket_launch_outlined,
    Icons.settings_suggest_outlined,
    Icons.build_circle_outlined,
    Icons.qr_code_scanner_rounded,
    Icons.apps_rounded,
    Icons.system_update_alt_rounded,
    Icons.help_outline_rounded,
    Icons.shield_outlined,
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            TpPageHeader(
              title: '使用帮助',
              eyebrow: 'HELP & GUIDE',
              onBack: () => context.pop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 36),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
                          child: TpText(
                            kHelpIntro,
                            style: context.texts.bodyMedium?.copyWith(color: c.inkMuted, height: 1.55),
                          ),
                        ),
                        for (var i = 0; i < kHelpSections.length; i++) ...[
                          _HelpCard(
                            section: kHelpSections[i],
                            icon: i < _sectionIcons.length ? _sectionIcons[i] : Icons.info_outline_rounded,
                          ),
                          const SizedBox(height: 12),
                        ],
                        const SizedBox(height: 8),
                        Center(
                          child: TpText(
                            'TailPhone · 一个 APK，同时做主控与被控。',
                            textAlign: TextAlign.center,
                            style: context.texts.bodySmall?.copyWith(color: c.inkFaint, fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HelpCard extends StatelessWidget {
  const _HelpCard({required this.section, required this.icon});

  final HelpSection section;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return TpCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, size: 17, color: c.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TpText(
                  tr(section.title),
                  style: context.texts.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final paragraph in section.paragraphs)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 7),
                    child: Container(
                      width: 4.5,
                      height: 4.5,
                      decoration: BoxDecoration(color: c.primaryBright, shape: BoxShape.circle),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: TpText(
                      tr(paragraph),
                      style: context.texts.bodySmall?.copyWith(height: 1.6, fontSize: 12.5, color: c.ink),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
