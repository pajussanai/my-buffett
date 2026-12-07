import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import '../data/portfolio_store.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import 'asset_detail_screen.dart';
import 'forms.dart';
import 'txn_form_screen.dart';

/// 포트폴리오: 보유 현황 · 자산 목록 · 계좌 목록
class PortfolioScreen extends StatelessWidget {
  const PortfolioScreen({super.key, required this.store});
  final PortfolioStore? store;

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 3,
        child: SafeArea(
          child: Column(children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 20, 16, 0),
              child: Align(alignment: Alignment.centerLeft, child: Text('포트폴리오', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800))),
            ),
            const TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelColor: Palette.green800,
              indicatorColor: Palette.gold,
              tabs: [Tab(text: '보유 현황'), Tab(text: '자산'), Tab(text: '계좌')],
            ),
            Expanded(
              child: TabBarView(children: [
                _Tab(child: StoreView(store: store, builder: (c, s) => HoldingsList(store: s))),
                _Tab(child: StoreView(store: store, builder: (c, s) => _AssetsList(store: s))),
                _Tab(child: StoreView(store: store, builder: (c, s) => _AccountsList(store: s))),
              ]),
            ),
          ]),
        ),
      );
}

class _Tab extends StatelessWidget {
  const _Tab({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1160), child: child)),
      );
}

/// 자산별 보유 현황(계좌 합산). 대시보드에서도 쓴다.
class HoldingsList extends StatelessWidget {
  const HoldingsList({super.key, required this.store, this.limit});
  final PortfolioStore store;
  final int? limit;

  @override
  Widget build(BuildContext context) {
    final holdings = store.report!.holdings.where((h) => h.quantity > Decimal.zero).toList();
    if (holdings.isEmpty) {
      return NoticeCard(
        key: const Key('noHoldings'),
        icon: Icons.inventory_2_outlined,
        title: '보유 자산이 없어요',
        message: '자산을 등록하고 매수 또는 기초 잔고 거래를 입력하면 여기에 보여요.',
        action: TextButton(onPressed: () => openTxnForm(context, store), child: const Text('거래 입력')),
      );
    }
    final shown = limit == null ? holdings : holdings.take(limit!).toList();
    return Card(
      child: Column(children: [
        for (final (i, h) in shown.indexed) ...[
          if (i > 0) const Divider(height: 1, color: Palette.line),
          _HoldingTile(store: store, h: h),
        ],
      ]),
    );
  }
}

class _HoldingTile extends StatelessWidget {
  const _HoldingTile({required this.store, required this.h});
  final PortfolioStore store;
  final AssetHolding h;

  @override
  Widget build(BuildContext context) {
    final a = h.asset;
    final value = h.valueKrw;
    final pnl = h.unrealizedKrw;
    final valueText = switch (h.basis) {
      ValueBasis.unknown => '시세 미확인',
      _ when value == null => '환율 미확인',
      _ => krw(value),
    };
    return ListTile(
      key: Key('holding-${a.id}'),
      onTap: () => openAssetDetail(context, store, a.id!),
      title: Text(a.name, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(
        '${a.assetClass.label} · ${qty(h.quantity)}${a.symbol == null ? '' : ' · ${a.symbol}'}'
        '${h.avgPriceLocal == null ? '' : ' · 평균 ${money(h.avgPriceLocal!, a.currency)}'}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text(valueText, style: TextStyle(fontWeight: FontWeight.w700, color: value == null ? Palette.muted : Palette.ink)),
        Text(
          pnl == null ? '원가 ${krw(h.costKrw)}' : '${signedKrw(pnl)}${h.costKrw > Decimal.zero ? ' (${pct(_ratio(pnl, h.costKrw))})' : ''}',
          style: TextStyle(fontSize: 12, color: pnl == null ? Palette.muted : pnlColor(pnl)),
        ),
      ]),
    );
  }
}

Decimal _ratio(Decimal a, Decimal b) => (a / b).toDecimal(scaleOnInfinitePrecision: 8);

class _AssetsList extends StatelessWidget {
  const _AssetsList({required this.store});
  final PortfolioStore store;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const Key('addAsset'),
            style: FilledButton.styleFrom(backgroundColor: Palette.green800),
            onPressed: () => showAssetForm(context, store),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('자산 등록'),
          ),
        ),
        const SizedBox(height: 12),
        if (store.assets.isEmpty)
          const NoticeCard(icon: Icons.add_chart, title: '등록한 자산이 없어요', message: '국내·해외 주식, ETF, 채권, 예금, 암호화폐 등을 등록할 수 있어요.')
        else
          Card(
            child: Column(children: [
              for (final (i, a) in store.assets.indexed) ...[
                if (i > 0) const Divider(height: 1, color: Palette.line),
                ListTile(
                  key: Key('asset-${a.id}'),
                  onTap: () => openAssetDetail(context, store, a.id!),
                  title: Text(a.name),
                  subtitle: Text(
                    [a.assetClass.label, if (a.symbol != null) a.symbol!, if (a.exchange != null) a.exchange!, a.currency, if (a.country != null) a.country!].join(' · '),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                ),
              ],
            ]),
          ),
      ]);
}

class _AccountsList extends StatelessWidget {
  const _AccountsList({required this.store});
  final PortfolioStore store;

  @override
  Widget build(BuildContext context) {
    final summaries = {for (final s in store.report!.accounts) s.account.id: s};
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          key: const Key('addAccount'),
          style: FilledButton.styleFrom(backgroundColor: Palette.green800),
          onPressed: () => showAccountForm(context, store),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('계좌 등록'),
        ),
      ),
      const SizedBox(height: 12),
      if (store.accounts.isEmpty)
        const NoticeCard(icon: Icons.account_balance_outlined, title: '등록한 계좌가 없어요', message: '증권·ISA·연금·은행·코인 거래소 계좌를 등록해 주세요.')
      else
        Card(
          child: Column(children: [
            for (final (i, a) in store.accounts.indexed) ...[
              if (i > 0) const Divider(height: 1, color: Palette.line),
              AccountTile(store: store, account: a, summary: summaries[a.id]),
            ],
          ]),
        ),
    ]);
  }
}

/// 계좌 한 줄: 현금·보유 평가액·합계. 대시보드에서도 쓴다.
class AccountTile extends StatelessWidget {
  const AccountTile({super.key, required this.store, required this.account, this.summary, this.editable = true});
  final PortfolioStore store;
  final Account account;
  final AccountSummary? summary;
  final bool editable;

  @override
  Widget build(BuildContext context) {
    final s = summary;
    final cashText = s == null || s.cash.isEmpty
        ? '현금 없음'
        : s.cash.entries.map((e) => money(e.value, e.key)).join(' · ');
    final total = s?.totalKrw;
    return ListTile(
      key: Key('account-${account.id}'),
      onTap: editable ? () => showAccountForm(context, store, account: account) : null,
      leading: Icon(Icons.account_balance_wallet_outlined, color: account.isActive ? Palette.green700 : Palette.muted),
      title: Text(account.isActive ? account.name : '${account.name}(사용 안 함)'),
      subtitle: Text('${account.institution} · ${account.type.label} · 현금 $cashText', style: Theme.of(context).textTheme.bodySmall),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text(total == null ? '일부 미확인' : krw(total), style: const TextStyle(fontWeight: FontWeight.w700)),
        if (s != null && s.unknownValues > 0) Text('평가 미확인 ${s.unknownValues}개', style: const TextStyle(fontSize: 11, color: Palette.muted)),
      ]),
    );
  }
}
