import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_buffet/app/app.dart';
import 'package:my_buffet/app/brand.dart';
import 'package:my_buffet/app/config.dart';

import 'support/fake_auth.dart';

const _dev = AppConfig(env: 'dev');

Future<void> _pump(WidgetTester t, Size size, {AppConfig config = _dev}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  // 로그인된 상태로 시작(인증 흐름은 auth_flow_test.dart)
  await t.pumpWidget(MyBuffettApp(config: config, auth: FakeAuth(user: FakeAuth.userA)));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('웹(넓은 화면): 브랜딩과 메뉴 7개, 대시보드는 숫자를 지어내지 않는다', (t) async {
    await _pump(t, const Size(1280, 900));
    expect(find.text(Brand.nameKo), findsOneWidget);
    expect(find.text(Brand.slogan), findsOneWidget);
    for (final m in ['대시보드', '포트폴리오', '투자 분석', '월간 투자 계획', '투자 내역', '성과 분석', '설정']) {
      expect(find.text(m), findsWidgets, reason: m);
    }
    expect(find.text('미설정'), findsWidgets);
    expect(find.text('데이터 없음'), findsWidgets);
    expect(find.textContaining('₩'), findsNothing, reason: '데이터가 없으면 금액을 표시하지 않음');
    expect(find.byKey(const Key('envBadge')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('웹: 설정으로 이동하면 면책 문구와 연결 상태가 보인다', (t) async {
    await _pump(t, const Size(1280, 900));
    await t.tap(find.text('설정으로 가기'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('disclaimer')), findsOneWidget);
    expect(find.textContaining('제휴하거나 관련된 서비스가 아닌'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('backendStatus')), matching: find.text('연결 전'), matchRoot: true), findsOneWidget);
  });

  testWidgets('휴대폰(좁은 화면): 서랍 메뉴로 이동, 넘침 없음', (t) async {
    await _pump(t, const Size(390, 844));
    expect(find.byType(NavigationRail), findsNothing);
    await t.tap(find.byTooltip('Open navigation menu').evaluate().isEmpty
        ? find.byIcon(Icons.menu)
        : find.byTooltip('Open navigation menu'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('menu-plan')));
    await t.pumpAndSettle();
    // Phase 7-2: 월간 투자 계획은 실제 화면. 서버 주소가 없으면 숫자 없이 "서버 연결 전" 안내
    expect(find.text('월간 투자 계획'), findsWidgets);
    expect(find.byKey(const Key('serverNotReady')), findsOneWidget);
    expect(find.textContaining('₩'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('운영 환경에서는 개발 표시를 숨긴다', (t) async {
    await _pump(t, const Size(1280, 900),
        config: const AppConfig(env: 'prod'));
    expect(find.byKey(const Key('envBadge')), findsNothing);
  });
}
