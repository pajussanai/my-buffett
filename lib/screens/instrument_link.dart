import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../api/api_client.dart';
import '../app/theme.dart';
import '../data/portfolio_api.dart';
import '../data/portfolio_store.dart';
import '../widgets/store_view.dart';

/// 데이터 출처 표시 이름
String sourceLabel(String? id) => switch (id) {
      'manual' => '직접 입력',
      'datagokr' => '공공데이터포털',
      'krx' => 'KRX',
      'tiingo' => 'Tiingo',
      'upbit' => 'Upbit',
      'frankfurter' => 'Frankfurter',
      'koreaexim' => '한국수출입은행',
      null => '',
      _ => id,
    };

String kindLabel(String k) => switch (k) {
      'stock' => '주식',
      'etf' => 'ETF',
      'bond' => '채권',
      'crypto' => '암호화폐',
      _ => '기타',
    };

String _linkError(ApiException e) => switch (e.field) {
      'currency_mismatch' => '종목 통화가 자산 통화와 달라 연결할 수 없어요.',
      'kind_mismatch' => '종목 종류가 자산 유형과 맞지 않아요.',
      'already_linked' => '이 종목은 이미 다른 자산에 연결돼 있어요.',
      'instrument_inactive' => '수집을 멈춘 종목이에요.',
      'instrument_id' => '등록되지 않은 종목이에요.',
      _ => e.message,
    };

/// 자산 상세의 "자동 시세 연결" 카드. 연결은 선택 사항이고, 연결하지 않으면 직접 입력 가격만 쓴다.
class InstrumentLinkCard extends StatefulWidget {
  const InstrumentLinkCard({super.key, required this.store, required this.asset});
  final PortfolioStore store;
  final Asset asset;

  @override
  State<InstrumentLinkCard> createState() => _InstrumentLinkCardState();
}

class _InstrumentLinkCardState extends State<InstrumentLinkCard> {
  InstrumentInfo? _linked;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(InstrumentLinkCard old) {
    super.didUpdateWidget(old);
    if (old.asset.instrumentId != widget.asset.instrumentId) _load();
  }

  Future<void> _load() async {
    if (widget.asset.instrumentId == null) {
      setState(() => _linked = null);
      return;
    }
    setState(() => _loading = true);
    try {
      final i = await widget.store.api.assetInstrument(widget.asset.id!);
      if (mounted) {
        setState(() {
          _linked = i;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _set(String? instrumentId) async {
    String? err;
    try {
      await widget.store.api.linkInstrument(widget.asset.id!, instrumentId);
      await widget.store.load(); // 자산의 연결 열·자동 시세 다시 받기
      err = widget.store.error?.message;
    } on ApiException catch (e) {
      err = _linkError(e);
    }
    if (!mounted) return;
    showResult(context, err, ok: instrumentId == null ? '연결을 해제했어요. 직접 입력 가격만 써요.' : '연결했어요. 다음 수집부터 자동 시세가 반영돼요.');
  }

  @override
  Widget build(BuildContext context) {
    final linked = _linked;
    final a = widget.asset;
    return Card(
      key: const Key('instrumentLink'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('자동 시세 연결(선택)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          if (_loading)
            const LinearProgressIndicator(minHeight: 2, color: Palette.green700)
          else if (_error != null)
            Text('연결 정보를 불러오지 못했어요: $_error', style: const TextStyle(fontSize: 12.5, color: Color(0xFFB3261E)))
          else if (a.instrumentId == null)
            const Text('연결 안 됨 — 직접 입력한 가격으로 평가해요. 공용 종목에 연결하면 수집된 시세를 함께 써요(더 최근 날짜 우선, 같은 날은 직접 입력 우선).',
                key: Key('notLinked'), style: TextStyle(fontSize: 12.5, color: Palette.muted))
          else
            _InstrumentSummary(key: const Key('linkedInstrument'), info: linked, fallbackId: a.instrumentId!),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              key: const Key('linkInstrument'),
              onPressed: () async {
                final picked = await showDialog<InstrumentInfo>(context: context, builder: (_) => _SearchDialog(store: widget.store, asset: a));
                if (picked != null) await _set(picked.id);
              },
              icon: const Icon(Icons.link, size: 18),
              label: Text(a.instrumentId == null ? '공용 종목 연결' : '연결 변경'),
            ),
            if (a.instrumentId != null)
              TextButton(
                key: const Key('unlinkInstrument'),
                onPressed: () async {
                  if (await confirm(context, '연결 해제', '자동 시세를 더 이상 쓰지 않고 직접 입력 가격만 써요. 이미 수집된 공용 시세는 지워지지 않아요.', okText: '해제')) {
                    await _set(null);
                  }
                },
                child: const Text('연결 해제'),
              ),
          ]),
        ]),
      ),
    );
  }
}

class _InstrumentSummary extends StatelessWidget {
  const _InstrumentSummary({super.key, required this.info, required this.fallbackId});
  final InstrumentInfo? info;
  final String fallbackId;
  @override
  Widget build(BuildContext context) {
    final i = info;
    if (i == null) return Text(fallbackId, style: const TextStyle(fontSize: 13));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${i.name} · ${i.id}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      Text('거래소 ${i.exchange} · ${i.currency} · ${kindLabel(i.kind)} · 출처 ${sourceLabel(i.sourceId)}(${i.sourceSymbol})${i.isActive ? '' : ' · 수집 중단'}',
          style: const TextStyle(fontSize: 12, color: Palette.muted)),
    ]);
  }
}

/// 공용 종목 검색: 자산 통화와 같은 종목만, 이름·id·거래소·통화·종류·출처 기호를 함께 보여 준다
class _SearchDialog extends StatefulWidget {
  const _SearchDialog({required this.store, required this.asset});
  final PortfolioStore store;
  final Asset asset;
  @override
  State<_SearchDialog> createState() => _SearchDialogState();
}

class _SearchDialogState extends State<_SearchDialog> {
  late final _q = TextEditingController(text: widget.asset.symbol ?? '');
  List<InstrumentInfo>? _items;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    setState(() => _busy = true);
    try {
      final items = await widget.store.api.searchInstruments(q: _q.text, currency: widget.asset.currency);
      if (mounted) {
        setState(() {
          _items = items;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = _linkError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return AlertDialog(
      title: const Text('공용 종목 연결'),
      content: SizedBox(
        width: 480,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${widget.asset.name} · ${widget.asset.currency} — 통화가 같은 종목만 보여요. 이름만 같은 다른 종목을 고르지 않도록 거래소·기호를 확인해 주세요.',
              style: const TextStyle(fontSize: 12, color: Palette.muted)),
          const SizedBox(height: 10),
          TextField(
            key: const Key('instrumentQuery'),
            controller: _q,
            decoration: InputDecoration(
              labelText: '이름·기호 검색',
              isDense: true,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(onPressed: _search, icon: const Icon(Icons.search)),
            ),
            onSubmitted: (_) => _search(),
          ),
          const SizedBox(height: 8),
          if (_busy) const LinearProgressIndicator(minHeight: 2, color: Palette.green700),
          if (_error != null) Text(_error!, style: const TextStyle(color: Color(0xFFB3261E), fontSize: 12.5)),
          if (items != null && items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('찾은 종목이 없어요. 공용 종목은 관리자가 등록해야 나타나요.', key: Key('noInstruments'), style: TextStyle(fontSize: 12.5)),
            ),
          if (items != null && items.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: ListView(shrinkWrap: true, children: [
                for (final i in items)
                  ListTile(
                    key: Key('instrument-${i.id}'),
                    dense: true,
                    title: Text('${i.name} · ${i.id}'),
                    subtitle: Text('거래소 ${i.exchange} · ${i.currency} · ${kindLabel(i.kind)} · 출처 ${sourceLabel(i.sourceId)}(${i.sourceSymbol})'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(context, i),
                  ),
              ]),
            ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('닫기'))],
    );
  }
}

/// 링크 오류를 사용자 문구로(가격 카드 등에서 재사용)
String linkErrorMessage(ApiException e) => _linkError(e);
