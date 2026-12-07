import 'package:flutter/material.dart';

import '../app/theme.dart';
import '../data/portfolio_store.dart';

/// 포트폴리오 저장소 상태(서버 연결 전·불러오는 중·오류)를 공통으로 처리하고, 데이터가 있으면 [builder] 를 그린다.
class StoreView extends StatelessWidget {
  const StoreView({super.key, required this.store, required this.builder});
  final PortfolioStore? store;
  final Widget Function(BuildContext context, PortfolioStore store) builder;

  @override
  Widget build(BuildContext context) {
    final s = store;
    if (s == null || !s.isConfigured) {
      return const NoticeCard(
        key: Key('serverNotReady'),
        icon: Icons.cloud_off_outlined,
        title: '서버 연결 전',
        message: '서버 주소(API_BASE_URL)가 설정되면 계좌·자산·거래를 저장하고 불러올 수 있어요.',
      );
    }
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        if (s.data == null && s.loading) {
          return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(color: Palette.green700)));
        }
        if (s.data == null && s.error != null) {
          return NoticeCard(
            key: const Key('loadError'),
            icon: Icons.error_outline,
            title: '불러오지 못했어요',
            message: s.error!.message,
            action: TextButton(onPressed: s.load, child: const Text('다시 시도')),
          );
        }
        if (s.data == null) return const SizedBox.shrink();
        return builder(context, s);
      },
    );
  }
}

class NoticeCard extends StatelessWidget {
  const NoticeCard({super.key, required this.icon, required this.title, required this.message, this.action});
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, color: Palette.muted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(message, style: Theme.of(context).textTheme.bodySmall),
                if (action != null) Align(alignment: Alignment.centerLeft, child: action!),
              ]),
            ),
          ]),
        ),
      );
}

/// 저장·삭제 결과 알림
void showResult(BuildContext context, String? error, {String ok = '저장했어요.'}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(error ?? ok),
    backgroundColor: error == null ? Palette.green800 : const Color(0xFFB3261E),
  ));
}

/// 확인 대화상자
Future<bool> confirm(BuildContext context, String title, String message, {String okText = '삭제'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('취소')),
          FilledButton(
            key: const Key('confirmOk'),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB3261E)),
            onPressed: () => Navigator.pop(c, true),
            child: Text(okText),
          ),
        ],
      ),
    ) ??
    false;
