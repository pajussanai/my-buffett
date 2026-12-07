import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import '../data/portfolio_store.dart';
import '../widgets/store_view.dart';

/// 숫자 입력(쉼표 허용) → Decimal. 비었으면 null, 형식이 틀리면 예외 대신 null + 검증 메시지.
Decimal? parseDecimal(String s) {
  final t = s.replaceAll(',', '').trim();
  if (t.isEmpty || !RegExp(r'^\d+(\.\d+)?$').hasMatch(t)) return null;
  return Decimal.tryParse(t);
}

String? positiveValidator(String? v, {bool required = true, bool allowZero = false}) {
  final t = v?.trim() ?? '';
  if (t.isEmpty) return required ? '입력해 주세요' : null;
  final d = parseDecimal(t);
  if (d == null) return '숫자만 입력해 주세요';
  if (!allowZero && d <= Decimal.zero) return '0보다 커야 해요';
  return null;
}

const currencies = ['KRW', 'USD', 'JPY', 'EUR', 'CNY', 'HKD', 'GBP'];

InputDecoration deco(String label, {String? hint, String? helper}) =>
    InputDecoration(labelText: label, hintText: hint, helperText: helper, border: const OutlineInputBorder(), isDense: true);

/// 대화상자 공통 틀(모바일은 전체 화면처럼 넓게)
class FormDialog extends StatelessWidget {
  const FormDialog({super.key, required this.title, required this.form, required this.children, required this.onSave, this.onDelete, this.saving = false});
  final String title;
  final GlobalKey<FormState> form;
  final List<Widget> children;
  final VoidCallback onSave;
  final VoidCallback? onDelete;
  final bool saving;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final c in children) Padding(padding: const EdgeInsets.only(bottom: 12), child: c),
          ])),
        ),
        actions: [
          if (onDelete != null)
            TextButton(
              key: const Key('formDelete'),
              onPressed: saving ? null : onDelete,
              style: TextButton.styleFrom(foregroundColor: const Color(0xFFB3261E)),
              child: const Text('삭제'),
            ),
          TextButton(onPressed: saving ? null : () => Navigator.pop(context), child: const Text('취소')),
          FilledButton(
            key: const Key('formSave'),
            style: FilledButton.styleFrom(backgroundColor: Palette.green800),
            onPressed: saving ? null : onSave,
            child: const Text('저장'),
          ),
        ],
      );
}

// ───────────── 계좌 ─────────────
Future<void> showAccountForm(BuildContext context, PortfolioStore store, {Account? account}) =>
    showDialog(context: context, builder: (_) => _AccountForm(store: store, account: account));

class _AccountForm extends StatefulWidget {
  const _AccountForm({required this.store, this.account});
  final PortfolioStore store;
  final Account? account;

  @override
  State<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<_AccountForm> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.account?.name);
  late final _inst = TextEditingController(text: widget.account?.institution);
  late final _memo = TextEditingController(text: widget.account?.memo);
  late AccountType _type = widget.account?.type ?? AccountType.brokerage;
  late String _currency = widget.account?.baseCurrency ?? 'KRW';
  late bool _active = widget.account?.isActive ?? true;
  bool _saving = false;

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    final a = Account(
      id: widget.account?.id,
      userId: '',
      name: _name.text.trim(),
      institution: _inst.text.trim(),
      type: _type,
      baseCurrency: _currency,
      isActive: _active,
      memo: _memo.text.trim().isEmpty ? null : _memo.text.trim(),
    );
    final err = await widget.store.mutate((api) => api.saveAccount(a));
    if (!mounted) return;
    setState(() => _saving = false);
    showResult(context, err);
    if (err == null) Navigator.pop(context);
  }

  Future<void> _delete() async {
    if (!await confirm(context, '계좌 삭제', '거래 기록이 한 번도 없는 계좌만 삭제할 수 있어요(삭제한 거래 포함). 거래가 있으면 "사용 안 함"으로 바꿔 주세요.')) return;
    final err = await widget.store.mutate((api) => api.deleteAccount(widget.account!.id!));
    if (!mounted) return;
    showResult(context, err, ok: '삭제했어요.');
    if (err == null) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => FormDialog(
        title: widget.account == null ? '계좌 등록' : '계좌 수정',
        form: _form,
        saving: _saving,
        onSave: _save,
        onDelete: widget.account == null ? null : _delete,
        children: [
          TextFormField(key: const Key('accountName'), controller: _name, decoration: deco('계좌 이름', hint: '예: 키움 일반'),
              validator: (v) => (v ?? '').trim().isEmpty ? '입력해 주세요' : ((v!.trim().length > 60) ? '60자 이하' : null)),
          TextFormField(key: const Key('accountInstitution'), controller: _inst, decoration: deco('금융기관', hint: '예: 키움증권'),
              validator: (v) => (v ?? '').trim().isEmpty ? '입력해 주세요' : null),
          DropdownButtonFormField<AccountType>(
            initialValue: _type,
            decoration: deco('계좌 유형'),
            items: [for (final t in AccountType.values) DropdownMenuItem(value: t, child: Text(t.label))],
            onChanged: (v) => setState(() => _type = v ?? _type),
          ),
          DropdownButtonFormField<String>(
            initialValue: _currency,
            decoration: deco('기준 통화'),
            items: [for (final c in currencies) DropdownMenuItem(value: c, child: Text(c))],
            onChanged: (v) => setState(() => _currency = v ?? _currency),
          ),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('사용 중'), value: _active, onChanged: (v) => setState(() => _active = v)),
          TextFormField(controller: _memo, decoration: deco('메모(선택)'), maxLength: 500),
        ],
      );
}

// ───────────── 자산 ─────────────
Future<void> showAssetForm(BuildContext context, PortfolioStore store, {Asset? asset}) =>
    showDialog(context: context, builder: (_) => _AssetForm(store: store, asset: asset));

class _AssetForm extends StatefulWidget {
  const _AssetForm({required this.store, this.asset});
  final PortfolioStore store;
  final Asset? asset;

  @override
  State<_AssetForm> createState() => _AssetFormState();
}

class _AssetFormState extends State<_AssetForm> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.asset?.name);
  late final _symbol = TextEditingController(text: widget.asset?.symbol);
  late final _exchange = TextEditingController(text: widget.asset?.exchange);
  late final _country = TextEditingController(text: widget.asset?.country);
  late final _memo = TextEditingController(text: widget.asset?.memo);
  late AssetClass _class = widget.asset?.assetClass ?? AssetClass.krStock;
  late String _currency = widget.asset?.currency ?? 'KRW';
  late String? _account = widget.asset?.defaultAccountId;
  bool _saving = false;

  void _onClass(AssetClass c) => setState(() {
        _class = c;
        // 자주 쓰는 조합을 기본값으로(사용자가 바꿀 수 있음)
        if (widget.asset == null) {
          _currency = (c == AssetClass.globalStock || c == AssetClass.globalEtf) ? 'USD' : 'KRW';
          if (_country.text.isEmpty) _country.text = (c == AssetClass.globalStock || c == AssetClass.globalEtf) ? 'US' : 'KR';
        }
      });

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    String? t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
    final a = Asset(
      id: widget.asset?.id,
      userId: '',
      name: _name.text.trim(),
      symbol: t(_symbol)?.toUpperCase(),
      exchange: t(_exchange)?.toUpperCase(),
      currency: _currency,
      assetClass: _class,
      quantityDecimals: widget.asset?.quantityDecimals ?? (_class == AssetClass.crypto ? 8 : 0),
      country: t(_country)?.toUpperCase(),
      memo: t(_memo),
      defaultAccountId: _account,
    );
    final err = await widget.store.mutate((api) => api.saveAsset(a));
    if (!mounted) return;
    setState(() => _saving = false);
    showResult(context, err);
    if (err == null) Navigator.pop(context);
  }

  Future<void> _delete() async {
    if (!await confirm(context, '자산 삭제', '거래 내역이 없는 자산만 삭제할 수 있어요.')) return;
    final err = await widget.store.mutate((api) => api.deleteAsset(widget.asset!.id!));
    if (!mounted) return;
    showResult(context, err, ok: '삭제했어요.');
    if (err == null) {
      // 대화상자를 닫고, 자산 상세 화면에서 열었으면 그 화면도 닫는다
      final nav = Navigator.of(context);
      nav.pop();
      nav.maybePop();
    }
  }

  @override
  Widget build(BuildContext context) => FormDialog(
        title: widget.asset == null ? '자산 등록' : '자산 수정',
        form: _form,
        saving: _saving,
        onSave: _save,
        onDelete: widget.asset == null ? null : _delete,
        children: [
          DropdownButtonFormField<AssetClass>(
            key: const Key('assetClass'),
            initialValue: _class,
            decoration: deco('자산 유형'),
            items: [for (final c in AssetClass.values) DropdownMenuItem(value: c, child: Text(c.label))],
            onChanged: (v) => _onClass(v ?? _class),
          ),
          TextFormField(key: const Key('assetName'), controller: _name, decoration: deco('자산명', hint: '예: 삼성전자, Apple, 정기예금'),
              validator: (v) => (v ?? '').trim().isEmpty ? '입력해 주세요' : null),
          TextFormField(key: const Key('assetSymbol'), controller: _symbol, decoration: deco('종목 코드·심볼(선택)', hint: '예: 005930, AAPL, BTC')),
          Row(children: [
            Expanded(child: TextFormField(controller: _exchange, decoration: deco('거래 시장(선택)', hint: 'KRX, NASDAQ'))),
            const SizedBox(width: 10),
            Expanded(child: TextFormField(controller: _country, decoration: deco('국가(선택)', hint: 'KR, US'))),
          ]),
          DropdownButtonFormField<String>(
            initialValue: _currency,
            decoration: deco('거래 통화'),
            items: [for (final c in currencies) DropdownMenuItem(value: c, child: Text(c))],
            onChanged: (v) => setState(() => _currency = v ?? _currency),
          ),
          DropdownButtonFormField<String?>(
            initialValue: widget.store.account(_account) == null ? null : _account,
            decoration: deco('보유 계좌(거래 입력 기본값, 선택)'),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('지정 안 함')),
              for (final a in widget.store.accounts) DropdownMenuItem<String?>(value: a.id, child: Text(a.name)),
            ],
            onChanged: (v) => setState(() => _account = v),
          ),
          TextFormField(controller: _memo, decoration: deco('메모(선택)'), maxLength: 500),
        ],
      );
}

// ───────────── 수동 시세 ─────────────
Future<void> showManualPriceForm(BuildContext context, PortfolioStore store, Asset asset) =>
    showDialog(context: context, builder: (_) => _PriceForm(store: store, asset: asset));

class _PriceForm extends StatefulWidget {
  const _PriceForm({required this.store, required this.asset});
  final PortfolioStore store;
  final Asset asset;

  @override
  State<_PriceForm> createState() => _PriceFormState();
}

class _PriceFormState extends State<_PriceForm> {
  final _form = GlobalKey<FormState>();
  final _price = TextEditingController();
  DateTime _date = DateTime.now();
  bool _saving = false;

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    final err = await widget.store.mutate((api) => api.putManualPrice(
        assetId: widget.asset.id!, date: DateTime.utc(_date.year, _date.month, _date.day), price: parseDecimal(_price.text)!, currency: widget.asset.currency));
    if (!mounted) return;
    setState(() => _saving = false);
    showResult(context, err);
    if (err == null) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => FormDialog(
        title: '확인한 가격 입력',
        form: _form,
        saving: _saving,
        onSave: _save,
        children: [
          Text('${widget.asset.name} · 증권사 앱 등에서 직접 확인한 1주(1단위) 가격을 입력해요. 자동 시세가 아니에요.',
              style: Theme.of(context).textTheme.bodySmall),
          TextFormField(key: const Key('priceValue'), controller: _price, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: deco('가격(${widget.asset.currency})'), validator: positiveValidator),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('기준일'),
            subtitle: Text('${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}'),
            trailing: const Icon(Icons.calendar_today_outlined),
            onTap: () async {
              final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(1990), lastDate: DateTime.now());
              if (d != null) setState(() => _date = d);
            },
          ),
        ],
      );
}
