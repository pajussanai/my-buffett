import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import '../data/portfolio_store.dart';
import '../widgets/common.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import 'forms.dart';
import 'instrument_link.dart';
import 'transactions_screen.dart';
import 'txn_form_screen.dart';

Future<void> openAssetDetail(BuildContext context, PortfolioStore store, String assetId) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => AssetDetailScreen(store: store, assetId: assetId)));

/// 자산 상세: 시세(마지막 확인 가격 또는 미확인), 계좌별 보유, 손익, 이 자산의 거래
class AssetDetailScreen extends StatelessWidget {
  const AssetDetailScreen({super.key, required this.store, required this.assetId});
  final PortfolioStore store;
  final String assetId;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final asset = store.asset(assetId);
          if (asset == null) {
            return Scaffold(appBar: AppBar(), body: const Center(child: Text('자산을 찾을 수 없어요')));
          }
          final h = store.holding(assetId);
          final price = store.latestPrice(assetId);
          final txns = store.txns.where((t) => t.assetId == assetId).toList();
          return Scaffold(
            appBar: AppBar(
              title: Text(asset.name),
              actions: [
                IconButton(key: const Key('editAsset'), tooltip: '자산 수정', onPressed: () => showAssetForm(context, store, asset: asset), icon: const Icon(Icons.edit_outlined)),
              ],
            ),
            floatingActionButton: FloatingActionButton.extended(
              key: const Key('assetAddTxn'),
              backgroundColor: Palette.green800,
              foregroundColor: Colors.white,
              onPressed: () => openTxnForm(context, store, assetId: assetId),
              icon: const Icon(Icons.add),
              label: const Text('거래 입력'),
            ),
            body: AppPage(
              title: asset.name,
              subtitle: [asset.assetClass.label, if (asset.symbol != null) asset.symbol!, if (asset.exchange != null) asset.exchange!, asset.currency, if (asset.country != null) asset.country!].join(' · '),
              children: [
                ResponsiveGrid(children: [
                  MetricCard(
                    label: '가격(1단위)',
                    value: asset.assetClass == AssetClass.cashEquivalent ? '원금 기준' : (price == null ? null : money(price.price, price.currency)),
                    emptyText: '시세 미확인',
                    note: asset.assetClass == AssetClass.cashEquivalent
                        ? '예금·현금성은 원금으로 평가해요'
                        : (price == null
                            ? (asset.instrumentId == null ? '자동 시세 연결 전이에요. 확인한 가격을 입력할 수 있어요' : '연결된 종목의 시세가 아직 없어요. 확인한 가격을 입력할 수 있어요')
                            : '${ymdKo(price.date)} 기준 · ${price.automatic ? '자동 수집(${sourceLabel(price.source)})${price.fetchedAt == null ? '' : ' · 수집 ${ymdKo(price.fetchedAt!.toLocal())}'}' : '직접 입력'}'),
                  ),
                  MetricCard(label: '보유 수량', value: h == null ? null : qty(h.quantity), emptyText: '0'),
                  MetricCard(label: '평균 매입 단가', value: h?.avgPriceLocal == null ? null : money(h!.avgPriceLocal!, asset.currency), emptyText: '—'),
                  MetricCard(label: '총 매입 금액(원화)', value: h == null || h.costKrw == Decimal.zero ? null : krw(h.costKrw), emptyText: '—',
                      note: h != null && asset.currency != 'KRW' ? '현지 통화 ${money(h.costLocal, asset.currency)}' : null),
                  MetricCard(
                    label: '평가 금액',
                    value: h?.valueKrw == null ? null : krw(h!.valueKrw!),
                    emptyText: '미확인',
                    note: h?.valueLocal != null && asset.currency != 'KRW' ? '현지 통화 ${money(h!.valueLocal!, asset.currency)}${h.fxEstimated ? ' · 환율 추정' : ''}' : null,
                  ),
                  MetricCard(label: '평가 손익', value: h?.unrealizedKrw == null ? null : signedKrw(h!.unrealizedKrw!), emptyText: '미확인'),
                  MetricCard(label: '실현 손익', value: h == null ? null : signedKrw(h.realizedKrw), emptyText: '—'),
                  MetricCard(label: '배당·이자', value: h == null ? null : krw(h.incomeKrw), emptyText: '—'),
                ]),
                if (asset.assetClass != AssetClass.cashEquivalent) ...[
                  const SizedBox(height: 12),
                  InstrumentLinkCard(store: store, asset: asset),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const Key('manualPrice'),
                      onPressed: () => showManualPriceForm(context, store, asset),
                      icon: const Icon(Icons.price_change_outlined, size: 18),
                      label: const Text('확인한 가격 입력'),
                    ),
                  ),
                ],
                if (h != null && h.positions.any((p) => p.quantity > Decimal.zero)) ...[
                  const SectionTitle('계좌별 보유'),
                  Card(
                    child: Column(children: [
                      for (final p in h.positions.where((p) => p.quantity > Decimal.zero))
                        ListTile(
                          title: Text(store.account(p.accountId)?.name ?? '알 수 없는 계좌'),
                          subtitle: Text('${qty(p.quantity)} · 평균 ${money(p.avgPriceLocal!, asset.currency)}'),
                          trailing: Text(p.valueKrw == null ? '미확인' : krw(p.valueKrw!)),
                        ),
                    ]),
                  ),
                ],
                if (asset.memo != null) ...[
                  const SectionTitle('메모'),
                  Card(child: Padding(padding: const EdgeInsets.all(16), child: Text(asset.memo!))),
                ],
                const SectionTitle('거래 내역'),
                if (txns.isEmpty)
                  const NoticeCard(icon: Icons.receipt_long_outlined, title: '거래가 없어요', message: '오른쪽 아래 "거래 입력"으로 매수·기초 잔고를 입력해요.')
                else
                  TxnList(store: store, txns: txns),
              ],
            ),
          );
        },
      );
}
