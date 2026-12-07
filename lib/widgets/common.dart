import 'package:flutter/material.dart';

import '../app/brand.dart';
import '../app/theme.dart';

/// 로고 + 앱 이름 + 슬로건
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.onDark = false});

  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg = onDark ? Colors.white : Palette.ink;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: onDark ? Palette.green700 : Palette.green800,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Palette.gold, width: 1.4),
          ),
          alignment: Alignment.center,
          child: const Text('MB',
              style: TextStyle(color: Palette.gold, fontWeight: FontWeight.w900, letterSpacing: 0.5)),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(Brand.nameKo,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: fg, fontSize: 17, fontWeight: FontWeight.w800)),
              Text(Brand.slogan,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: onDark ? Palette.gold : Palette.muted, fontSize: 11, letterSpacing: 0.2)),
            ],
          ),
        ),
      ],
    );
  }
}

/// 개발 환경 표시(운영에서는 숨김)
class EnvBadge extends StatelessWidget {
  const EnvBadge({super.key, this.label = '개발 환경'});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
        key: const Key('envBadge'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: Palette.goldSoft, borderRadius: BorderRadius.circular(6)),
        child: Text(label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF7A5E28))),
      );
}

/// 화면 공통 틀: 제목·설명 + 내용, 최대 폭 제한
class AppPage extends StatelessWidget {
  const AppPage({super.key, required this.title, this.subtitle, required this.children});

  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1160),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(title, style: Theme.of(context).textTheme.headlineSmall),
                  if (subtitle != null) ...[
                    const SizedBox(height: 4),
                    Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
                  ],
                  const SizedBox(height: 20),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      );
}

/// 숫자 카드. 값이 없으면 숫자를 지어내지 않고 상태 문구를 보여 준다.
class MetricCard extends StatelessWidget {
  const MetricCard({super.key, required this.label, this.value, required this.emptyText, this.note});

  final String label;
  final String? value;
  final String emptyText;
  final String? note;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 13, color: Palette.muted)),
              const SizedBox(height: 8),
              value == null
                  ? Text(emptyText,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Palette.muted))
                  : Text(value!,
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Palette.ink)),
              if (note != null) ...[
                const SizedBox(height: 6),
                Text(note!, style: const TextStyle(fontSize: 11.5, color: Palette.muted)),
              ],
            ],
          ),
        ),
      );
}

/// 반응형 격자: 폭에 따라 1~4열
class ResponsiveGrid extends StatelessWidget {
  const ResponsiveGrid({super.key, required this.children, this.minItemWidth = 240});

  final List<Widget> children;
  final double minItemWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final cols = (c.maxWidth / minItemWidth).floor().clamp(1, 4);
        final w = (c.maxWidth - (cols - 1) * 12) / cols;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [for (final child in children) SizedBox(width: w, child: child)],
        );
      });
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 28, bottom: 12),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );
}

/// 아직 만들지 않은 메뉴: 무엇이 언제 들어오는지 사실대로 보여 준다.
class PlannedScreen extends StatelessWidget {
  const PlannedScreen({super.key, required this.menu, required this.phase, required this.items});

  final String menu;
  final String phase;
  final List<String> items;

  @override
  Widget build(BuildContext context) => AppPage(
        title: menu,
        subtitle: '아직 준비 중인 메뉴예요 · $phase에서 만듭니다',
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('들어갈 기능', style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 10),
                  for (final i in items)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 7, right: 10),
                            child: Icon(Icons.circle, size: 6, color: Palette.gold),
                          ),
                          Expanded(child: Text(i)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
}
