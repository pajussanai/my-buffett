import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import '../data/portfolio_store.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import 'forms.dart';

/// 화면에서 입력하는 거래 유형(그 밖의 유형은 계산은 하지만 입력 화면에서는 고르지 않는다)
const inputTxnTypes = [
  TxnType.buy, TxnType.sell, TxnType.deposit, TxnType.withdraw, TxnType.dividend, TxnType.interest,
  TxnType.fee, TxnType.tax, TxnType.fxExchange, TxnType.openingBalance,
];

bool _needsTrade(TxnType t) => t == TxnType.buy || t == TxnType.sell || t == TxnType.openingBalance;
bool _needsGross(TxnType t) => !_needsTrade(t) && t != TxnType.split;
bool _assetOptional(TxnType t) => t == TxnType.dividend || t == TxnType.interest;

Future<void> openTxnForm(BuildContext context, PortfolioStore store, {Txn? txn, String? assetId, String? accountId}) =>
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => TxnFormScreen(store: store, txn: txn, initialAssetId: assetId, initialAccountId: accountId),
    ));

/// 거래 입력·수정. 유형에 따라 필요한 칸만 보여 주고, 서버와 같은 규칙으로 먼저 검사한다.
class TxnFormScreen extends StatefulWidget {
  const TxnFormScreen({super.key, required this.store, this.txn, this.initialAssetId, this.initialAccountId});
  final PortfolioStore store;
  final Txn? txn;
  final String? initialAssetId;
  final String? initialAccountId;

  @override
  State<TxnFormScreen> createState() => _TxnFormScreenState();
}

class _TxnFormScreenState extends State<TxnFormScreen> {
  final _form = GlobalKey<FormState>();
  late TxnType _type;
  String? _accountId;
  String? _assetId;
  late DateTime _date;
  late String _currency;
  String _counterCurrency = 'USD';
  FxRateKind _fxKind = FxRateKind.actual;
  final _qty = TextEditingController();
  final _price = TextEditingController();
  final _gross = TextEditingController();
  final _fee = TextEditingController();
  final _tax = TextEditingController();
  final _fx = TextEditingController();
  final _counter = TextEditingController();
  final _memo = TextEditingController();
  bool _saving = false;
  String? _error;

  PortfolioStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    final t = widget.txn;
    final asset = store.asset(t?.assetId ?? widget.initialAssetId);
    _type = t?.type ?? (asset != null ? TxnType.buy : TxnType.deposit);
    _assetId = asset?.id;
    _accountId = t?.accountId ?? widget.initialAccountId ?? asset?.defaultAccountId ?? store.accounts.where((a) => a.isActive).firstOrNull?.id;
    if (store.account(_accountId) == null) _accountId = store.accounts.firstOrNull?.id;
    _date = t?.tradeDate ?? DateTime.now();
    _currency = t?.currency ?? asset?.currency ?? store.account(_accountId)?.baseCurrency ?? 'KRW';
    String s(Decimal? d) => d == null || (d == Decimal.zero) ? '' : d.toString();
    _qty.text = s(t?.quantity);
    _price.text = t?.price == null ? '' : t!.price.toString();
    _gross.text = s(t?.grossAmount);
    _fee.text = s(t?.fee);
    _tax.text = s(t?.tax);
    _fx.text = s(t?.fxRate);
    _counter.text = s(t?.counterAmount);
    _counterCurrency = t?.counterCurrency ?? (_currency == 'KRW' ? 'USD' : 'KRW');
    if (t != null && t.fxRateKind != FxRateKind.none) _fxKind = t.fxRateKind;
    _memo.text = t?.memo ?? '';
  }

  void _onAsset(String? id) => setState(() {
        _assetId = id;
        final a = store.asset(id);
        if (a != null) {
          _currency = a.currency;
          if (widget.txn == null && a.defaultAccountId != null && store.account(a.defaultAccountId) != null) _accountId = a.defaultAccountId;
        }
      });

  Txn? _build() {
    Decimal? n(TextEditingController c) => parseDecimal(c.text);
    final foreign = _currency != 'KRW';
    return Txn(
      id: widget.txn?.id,
      userId: '',
      accountId: _accountId!,
      assetId: (_needsTrade(_type) || _assetOptional(_type)) ? _assetId : null,
      type: _type,
      tradeDate: DateTime.utc(_date.year, _date.month, _date.day),
      quantity: _needsTrade(_type) ? n(_qty) : null,
      price: _needsTrade(_type) ? (n(_price) ?? Decimal.zero) : null,
      currency: _currency,
      grossAmount: _needsGross(_type) ? n(_gross) : null,
      fee: n(_fee) ?? Decimal.zero,
      tax: n(_tax) ?? Decimal.zero,
      fxRate: foreign ? n(_fx) : null,
      fxRateKind: foreign ? _fxKind : FxRateKind.none,
      counterCurrency: _type == TxnType.fxExchange ? _counterCurrency : null,
      counterAmount: _type == TxnType.fxExchange ? n(_counter) : null,
      memo: _memo.text.trim().isEmpty ? null : _memo.text.trim(),
    );
  }

  Future<void> _save() async {
    setState(() => _error = null);
    if (!(_form.currentState?.validate() ?? false)) return;
    if (_accountId == null) return setState(() => _error = '계좌를 먼저 등록해 주세요.');
    if (_needsTrade(_type) && _assetId == null) return setState(() => _error = '자산을 골라 주세요.');
    if (_type == TxnType.fxExchange && _counterCurrency == _currency) return setState(() => _error = '바꾸는 통화와 받는 통화가 같아요.');
    final t = _build()!;
    final next = [...store.txns.where((x) => x.id != t.id), t];
    if (store.breaksHoldings(next)) {
      return setState(() => _error = '이 거래를 저장하면 보유 수량보다 많이 매도한 기록이 생겨요. 수량이나 날짜를 확인해 주세요.');
    }
    setState(() => _saving = true);
    final err = await store.mutate((api) => api.saveTxn(t));
    if (!mounted) return;
    setState(() => _saving = false);
    if (err != null) return setState(() => _error = err);
    showResult(context, null);
    Navigator.pop(context);
  }

  Future<void> _delete() async {
    final t = widget.txn!;
    if (store.breaksHoldings(store.txns.where((x) => x.id != t.id).toList())) {
      return setState(() => _error = '이 거래를 삭제하면 이후 매도 수량이 보유보다 많아져요. 관련 매도 거래를 먼저 고쳐 주세요.');
    }
    if (!await confirm(context, '거래 삭제', '목록에서 지워요. 원본과 수정 이력은 서버에 보존돼요.')) return;
    final err = await store.mutate((api) => api.deleteTxn(t.id!));
    if (!mounted) return;
    if (err != null) return setState(() => _error = err);
    showResult(context, null, ok: '삭제했어요.');
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final foreign = _currency != 'KRW';
    final assets = store.assets;
    final held = (_type == TxnType.sell && _accountId != null && _assetId != null)
        ? store.positionQuantity(_accountId!, _assetId!, excludeTxnId: widget.txn?.id)
        : null;
    Widget gap() => const SizedBox(height: 12);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.txn == null ? '거래 입력' : '거래 수정'),
        actions: [
          if (widget.txn != null) IconButton(key: const Key('txnDelete'), tooltip: '삭제', onPressed: _saving ? null : _delete, icon: const Icon(Icons.delete_outline)),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Form(
              key: _form,
              child: ListView(padding: const EdgeInsets.all(16), children: [
                if (store.accounts.isEmpty)
                  const NoticeCard(icon: Icons.info_outline, title: '계좌가 없어요', message: '포트폴리오 > 계좌에서 먼저 계좌를 등록해 주세요.'),
                DropdownButtonFormField<TxnType>(
                  key: const Key('txnType'),
                  initialValue: _type,
                  decoration: deco('거래 유형'),
                  items: [for (final t in {...inputTxnTypes, _type}) DropdownMenuItem(value: t, child: Text(t.label))],
                  onChanged: (v) => setState(() => _type = v ?? _type),
                ),
                gap(),
                DropdownButtonFormField<String>(
                  key: const Key('txnAccount'),
                  initialValue: _accountId,
                  decoration: deco('계좌'),
                  items: [for (final a in store.accounts) DropdownMenuItem(value: a.id, child: Text(a.isActive ? a.name : '${a.name}(사용 안 함)'))],
                  onChanged: (v) => setState(() => _accountId = v),
                  validator: (v) => v == null ? '계좌를 골라 주세요' : null,
                ),
                gap(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('거래일'),
                  subtitle: Text(ymdKo(_date)),
                  trailing: const Icon(Icons.calendar_today_outlined),
                  onTap: () async {
                    final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(1990), lastDate: DateTime.now().add(const Duration(days: 7)));
                    if (d != null) setState(() => _date = d);
                  },
                ),
                if (_needsTrade(_type) || _assetOptional(_type)) ...[
                  DropdownButtonFormField<String?>(
                    key: const Key('txnAsset'),
                    initialValue: _assetId,
                    decoration: deco(_assetOptional(_type) ? '자산(선택)' : '자산'),
                    items: [
                      if (_assetOptional(_type)) const DropdownMenuItem<String?>(value: null, child: Text('지정 안 함')),
                      for (final a in assets) DropdownMenuItem<String?>(value: a.id, child: Text('${a.name}${a.symbol == null ? '' : ' (${a.symbol})'}')),
                    ],
                    onChanged: _onAsset,
                  ),
                  gap(),
                ],
                DropdownButtonFormField<String>(
                  key: const Key('txnCurrency'),
                  initialValue: _currency,
                  decoration: deco(_type == TxnType.fxExchange ? '바꾸는(파는) 통화' : '통화'),
                  items: [for (final c in {...currencies, _currency}) DropdownMenuItem(value: c, child: Text(c))],
                  onChanged: (v) => setState(() => _currency = v ?? _currency),
                ),
                gap(),
                if (_needsTrade(_type)) ...[
                  TextFormField(
                    key: const Key('txnQty'),
                    controller: _qty,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: deco('수량', helper: held == null ? null : '현재 보유: ${qty(held)}'),
                    validator: (v) {
                      final e = positiveValidator(v);
                      if (e != null) return e;
                      if (held != null && parseDecimal(v!)! > held) return '보유 수량(${qty(held)})보다 많아요';
                      return null;
                    },
                  ),
                  gap(),
                  TextFormField(
                    key: const Key('txnPrice'),
                    controller: _price,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: deco('단가($_currency)'),
                    validator: (v) => positiveValidator(v, allowZero: true),
                  ),
                  gap(),
                ],
                if (_needsGross(_type)) ...[
                  TextFormField(
                    key: const Key('txnGross'),
                    controller: _gross,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: deco(_type == TxnType.fxExchange ? '바꾸는 금액($_currency)' : '금액($_currency)'),
                    validator: positiveValidator,
                  ),
                  gap(),
                ],
                if (_type == TxnType.fxExchange) ...[
                  Row(children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _counterCurrency,
                        decoration: deco('받는 통화'),
                        items: [for (final c in currencies) DropdownMenuItem(value: c, child: Text(c))],
                        onChanged: (v) => setState(() => _counterCurrency = v ?? _counterCurrency),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextFormField(
                        key: const Key('txnCounter'),
                        controller: _counter,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: deco('받는 금액'),
                        validator: positiveValidator,
                      ),
                    ),
                  ]),
                  gap(),
                ],
                if (_type == TxnType.buy || _type == TxnType.sell || _type == TxnType.dividend || _type == TxnType.interest || _type == TxnType.fxExchange)
                  Row(children: [
                    Expanded(
                      child: TextFormField(controller: _fee, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: deco('수수료'), validator: (v) => positiveValidator(v, required: false, allowZero: true)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextFormField(controller: _tax, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: deco('세금'), validator: (v) => positiveValidator(v, required: false, allowZero: true)),
                    ),
                  ]),
                if (foreign) ...[
                  gap(),
                  TextFormField(
                    key: const Key('txnFx'),
                    controller: _fx,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: deco('환율(1 $_currency = ? 원)', helper: '원화 원가 계산에 써요'),
                    validator: positiveValidator,
                  ),
                  SegmentedButton<FxRateKind>(
                    segments: const [
                      ButtonSegment(value: FxRateKind.actual, label: Text('실제 체결 환율')),
                      ButtonSegment(value: FxRateKind.referenceEstimate, label: Text('기준 환율(추정)')),
                    ],
                    selected: {_fxKind},
                    onSelectionChanged: (s) => setState(() => _fxKind = s.first),
                  ),
                ],
                gap(),
                TextFormField(controller: _memo, decoration: deco('메모(선택)'), maxLength: 500),
                if (_error != null)
                  Container(
                    key: const Key('txnError'),
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFFFBEAEA), borderRadius: BorderRadius.circular(8)),
                    child: Text(_error!, style: const TextStyle(color: Palette.ink)),
                  ),
                FilledButton(
                  key: const Key('txnSave'),
                  style: FilledButton.styleFrom(backgroundColor: Palette.green800, minimumSize: const Size.fromHeight(48)),
                  onPressed: _saving || store.accounts.isEmpty ? null : _save,
                  child: const Text('저장'),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
