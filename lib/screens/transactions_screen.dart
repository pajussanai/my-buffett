import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import '../data/portfolio_store.dart';
import '../widgets/common.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import 'txn_form_screen.dart';

/// 투자 내역: 거래 목록(계좌·유형 필터), 입력·수정·삭제
class TransactionsScreen extends StatefulWidget {
  const TransactionsScreen({super.key, required this.store});
  final PortfolioStore? store;

  @override
  State<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends State<TransactionsScreen> {
  String? _account;
  TxnType? _type;

  @override
  Widget build(BuildContext context) => AppPage(
        title: '투자 내역',
        subtitle: '거래는 수정 이력이 남고, 삭제는 목록에서만 지워져요',
        children: [
          StoreView(
            store: widget.store,
            builder: (context, s) {
              final txns = s.txns.where((t) => (_account == null || t.accountId == _account) && (_type == null || t.type == _type)).toList();
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  SizedBox(
                    width: 220,
                    child: DropdownButtonFormField<String?>(
                      initialValue: _account,
                      isDense: true,
                      decoration: const InputDecoration(labelText: '계좌', border: OutlineInputBorder(), isDense: true),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('전체')),
                        for (final a in s.accounts) DropdownMenuItem<String?>(value: a.id, child: Text(a.name)),
                      ],
                      onChanged: (v) => setState(() => _account = v),
                    ),
                  ),
                  SizedBox(
                    width: 180,
                    child: DropdownButtonFormField<TxnType?>(
                      initialValue: _type,
                      isDense: true,
                      decoration: const InputDecoration(labelText: '유형', border: OutlineInputBorder(), isDense: true),
                      items: [
                        const DropdownMenuItem<TxnType?>(value: null, child: Text('전체')),
                        for (final t in inputTxnTypes) DropdownMenuItem<TxnType?>(value: t, child: Text(t.label)),
                      ],
                      onChanged: (v) => setState(() => _type = v),
                    ),
                  ),
                  FilledButton.icon(
                    key: const Key('addTxn'),
                    style: FilledButton.styleFrom(backgroundColor: Palette.green800),
                    onPressed: () => openTxnForm(context, s, accountId: _account),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('거래 입력'),
                  ),
                ]),
                if (s.data?.truncated == true)
                  const Padding(padding: EdgeInsets.only(top: 8), child: Text('거래가 많아 최근 5,000건만 불러왔어요.', style: TextStyle(color: Palette.muted))),
                const SizedBox(height: 14),
                if (txns.isEmpty)
                  const NoticeCard(icon: Icons.receipt_long_outlined, title: '거래가 없어요', message: '입금·매수·기초 잔고부터 입력해 보세요.')
                else
                  TxnList(store: s, txns: txns),
              ]);
            },
          ),
        ],
      );
}

/// 거래 목록(최근 순). 누르면 수정 화면.
class TxnList extends StatelessWidget {
  const TxnList({super.key, required this.store, required this.txns});
  final PortfolioStore store;
  final List<Txn> txns;

  @override
  Widget build(BuildContext context) => Card(
        child: Column(children: [
          for (final (i, t) in txns.indexed) ...[
            if (i > 0) const Divider(height: 1, color: Palette.line),
            _TxnTile(store: store, t: t),
          ],
        ]),
      );
}

class _TxnTile extends StatelessWidget {
  const _TxnTile({required this.store, required this.t});
  final PortfolioStore store;
  final Txn t;

  @override
  Widget build(BuildContext context) {
    final asset = store.asset(t.assetId);
    final account = store.account(t.accountId);
    final amount = switch (t.type) {
      TxnType.buy || TxnType.sell || TxnType.openingBalance || TxnType.transferIn || TxnType.transferOut =>
        '${qty(t.quantity ?? Decimal.zero)} × ${money(t.price ?? Decimal.zero, t.currency)}',
      TxnType.fxExchange => '${money(t.grossAmount ?? Decimal.zero, t.currency)} → ${money(t.counterAmount ?? Decimal.zero, t.counterCurrency ?? '')}',
      TxnType.split => '비율 ${t.splitRatio}',
      _ => money(t.grossAmount ?? Decimal.zero, t.currency),
    };
    final inflow = {TxnType.deposit, TxnType.sell, TxnType.dividend, TxnType.interest}.contains(t.type);
    final outflow = {TxnType.withdraw, TxnType.buy, TxnType.fee, TxnType.tax}.contains(t.type);
    return ListTile(
      key: Key('txn-${t.id}'),
      onTap: () => openTxnForm(context, store, txn: t),
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: inflow ? const Color(0xFFFBEAEA) : (outflow ? const Color(0xFFE6EEF9) : Palette.goldSoft),
        child: Text(t.type.label.substring(0, 1), style: TextStyle(fontWeight: FontWeight.w800, color: inflow ? Palette.up : (outflow ? Palette.down : Palette.green800))),
      ),
      title: Text('${t.type.label}${asset == null ? '' : ' · ${asset.name}'}'),
      subtitle: Text(
        '${ymdKo(t.tradeDate)} · ${account?.name ?? ''}${t.fee > Decimal.zero ? ' · 수수료 ${money(t.fee, t.currency)}' : ''}'
        '${t.memo == null ? '' : ' · ${t.memo}'}',
        style: Theme.of(context).textTheme.bodySmall,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Text(amount, style: const TextStyle(fontWeight: FontWeight.w600)),
    );
  }
}
