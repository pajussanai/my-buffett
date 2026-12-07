import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:postgres/postgres.dart';

/// 서버 쪽(명령줄·배치·테스트) 저장소. 앱은 이후 Neon Data API(JWT + RLS)로 같은 표를 쓴다.
/// 모든 질의에 user_id 조건을 붙인다(RLS 를 켜기 전에도 본인 데이터만 다루도록).

String? _dec(Decimal? d) => d?.toString();
Decimal? _toDec(Object? v) => v == null ? null : Decimal.parse(v.toString());
String _date(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
DateTime _asDate(Object? v) {
  final d = v as DateTime;
  return DateTime(d.year, d.month, d.day);
}

/// 월급·월 투자 예산 이력
class SettingsRepo {
  SettingsRepo(this.db);
  final Session db;

  /// 그 달부터 적용할 값을 저장(같은 달이 이미 있으면 그 행을 고친다)
  Future<BudgetSetting> upsert(BudgetSetting s) async {
    final month = DateTime(s.effectiveMonth.year, s.effectiveMonth.month);
    final r = await db.execute(Sql.named('''
      insert into settings_history (user_id, effective_month, monthly_salary, monthly_budget, currency)
      values (@u, @m::date, @sal::numeric, @bud::numeric, @c)
      on conflict (user_id, effective_month) do update
        set monthly_salary = excluded.monthly_salary,
            monthly_budget = excluded.monthly_budget,
            currency = excluded.currency
      returning id::text'''), parameters: {
      'u': s.userId,
      'm': _date(month),
      'sal': _dec(s.monthlySalary),
      'bud': _dec(s.monthlyBudget),
      'c': s.currency,
    });
    return BudgetSetting(
      id: r.first[0] as String,
      userId: s.userId,
      effectiveMonth: month,
      monthlySalary: s.monthlySalary,
      monthlyBudget: s.monthlyBudget,
      currency: s.currency,
    );
  }

  /// 그 달에 적용되는 값(없으면 null = 미설정)
  Future<BudgetSetting?> forMonth(String userId, DateTime month) async {
    final r = await db.execute(Sql.named('''
      select id::text, effective_month, monthly_salary, monthly_budget, currency
      from settings_history
      where user_id = @u and effective_month <= @m::date
      order by effective_month desc limit 1'''),
        parameters: {'u': userId, 'm': _date(DateTime(month.year, month.month))});
    if (r.isEmpty) return null;
    final row = r.first;
    return BudgetSetting(
      id: row[0] as String,
      userId: userId,
      effectiveMonth: _asDate(row[1]),
      monthlySalary: _toDec(row[2]),
      monthlyBudget: _toDec(row[3]),
      currency: (row[4] as String).trim(),
    );
  }

  Future<int> delete(String userId, String id) async {
    final r = await db.execute(
        Sql.named('delete from settings_history where user_id = @u and id = @id::uuid'),
        parameters: {'u': userId, 'id': id});
    return r.affectedRows;
  }
}

class AccountRepo {
  AccountRepo(this.db);
  final Session db;

  static const _cols = 'id::text, user_id, name, institution, account_type, base_currency, '
      'fractional_allowed, is_active, memo';

  Account _row(ResultRow r) => Account(
        id: r[0] as String,
        userId: r[1] as String,
        name: r[2] as String,
        institution: r[3] as String,
        type: AccountType.fromCode(r[4] as String),
        baseCurrency: (r[5] as String).trim(),
        fractionalAllowed: r[6] as bool,
        isActive: r[7] as bool,
        memo: r[8] as String?,
      );

  Future<Account> create(Account a) async {
    final r = await db.execute(Sql.named('''
      insert into account (user_id, name, institution, account_type, base_currency, fractional_allowed, is_active, memo)
      values (@u, @n, @i, @t, @c, @f, @a, @memo) returning $_cols'''), parameters: {
      'u': a.userId,
      'n': a.name,
      'i': a.institution,
      't': a.type.code,
      'c': a.baseCurrency,
      'f': a.fractionalAllowed,
      'a': a.isActive,
      'memo': a.memo,
    });
    return _row(r.first);
  }

  Future<Account?> get(String userId, String id) async {
    final r = await db.execute(
        Sql.named('select $_cols from account where user_id = @u and id = @id::uuid'),
        parameters: {'u': userId, 'id': id});
    return r.isEmpty ? null : _row(r.first);
  }

  Future<List<Account>> list(String userId) async {
    final r = await db.execute(
        Sql.named('select $_cols from account where user_id = @u order by created_at'),
        parameters: {'u': userId});
    return r.map(_row).toList();
  }

  Future<Account> update(Account a) async {
    final r = await db.execute(Sql.named('''
      update account set name = @n, is_active = @a, memo = @memo
      where user_id = @u and id = @id::uuid returning $_cols'''),
        parameters: {'u': a.userId, 'id': a.id, 'n': a.name, 'a': a.isActive, 'memo': a.memo});
    if (r.isEmpty) throw StateError('계좌가 없습니다: ${a.id}');
    return _row(r.first);
  }

  Future<int> delete(String userId, String id) async {
    final r = await db.execute(
        Sql.named('delete from account where user_id = @u and id = @id::uuid'),
        parameters: {'u': userId, 'id': id});
    return r.affectedRows;
  }
}

class AssetRepo {
  AssetRepo(this.db);
  final Session db;

  static const _cols = 'id::text, user_id, name, symbol, exchange, currency, asset_class, '
      'price_source, source_symbol, quantity_decimals, is_manual_valuation';

  Asset _row(ResultRow r) => Asset(
        id: r[0] as String,
        userId: r[1] as String,
        name: r[2] as String,
        symbol: r[3] as String?,
        exchange: r[4] as String?,
        currency: (r[5] as String).trim(),
        assetClass: AssetClass.fromCode(r[6] as String),
        priceSource: r[7] as String?,
        sourceSymbol: r[8] as String?,
        quantityDecimals: r[9] as int,
        isManualValuation: r[10] as bool,
      );

  Future<Asset> create(Asset a) async {
    final r = await db.execute(Sql.named('''
      insert into asset (user_id, name, symbol, exchange, currency, asset_class,
                         price_source, source_symbol, quantity_decimals, is_manual_valuation)
      values (@u, @n, @s, @x, @c, @k, @ps, @ss, @qd, @mv) returning $_cols'''), parameters: {
      'u': a.userId,
      'n': a.name,
      's': a.symbol,
      'x': a.exchange,
      'c': a.currency,
      'k': a.assetClass.code,
      'ps': a.priceSource,
      'ss': a.sourceSymbol,
      'qd': a.quantityDecimals,
      'mv': a.isManualValuation,
    });
    return _row(r.first);
  }

  Future<Asset?> get(String userId, String id) async {
    final r = await db.execute(
        Sql.named('select $_cols from asset where user_id = @u and id = @id::uuid'),
        parameters: {'u': userId, 'id': id});
    return r.isEmpty ? null : _row(r.first);
  }

  Future<List<Asset>> list(String userId) async {
    final r = await db.execute(
        Sql.named('select $_cols from asset where user_id = @u order by asset_class, name'),
        parameters: {'u': userId});
    return r.map(_row).toList();
  }

  Future<Asset> update(Asset a) async {
    final r = await db.execute(Sql.named('''
      update asset set name = @n, price_source = @ps, source_symbol = @ss
      where user_id = @u and id = @id::uuid returning $_cols'''),
        parameters: {'u': a.userId, 'id': a.id, 'n': a.name, 'ps': a.priceSource, 'ss': a.sourceSymbol});
    if (r.isEmpty) throw StateError('자산이 없습니다: ${a.id}');
    return _row(r.first);
  }

  Future<int> delete(String userId, String id) async {
    final r = await db.execute(
        Sql.named('delete from asset where user_id = @u and id = @id::uuid'),
        parameters: {'u': userId, 'id': id});
    return r.affectedRows;
  }
}

class TxnRepo {
  TxnRepo(this.db);
  final Session db;

  static const _cols = 'id::text, user_id, account_id::text, asset_id::text, txn_type, trade_date, '
      'settle_date, quantity, price, currency, gross_amount, fee, tax, fx_rate, fx_rate_kind, '
      'counter_currency, counter_amount, split_ratio, memo';

  Txn _row(ResultRow r) => Txn(
        id: r[0] as String,
        userId: r[1] as String,
        accountId: r[2] as String,
        assetId: r[3] as String?,
        type: TxnType.fromCode(r[4] as String),
        tradeDate: _asDate(r[5]),
        settleDate: r[6] == null ? null : _asDate(r[6]),
        quantity: _toDec(r[7]),
        price: _toDec(r[8]),
        currency: (r[9] as String).trim(),
        grossAmount: _toDec(r[10]),
        fee: _toDec(r[11]),
        tax: _toDec(r[12]),
        fxRate: _toDec(r[13]),
        fxRateKind: FxRateKind.fromCode(r[14] as String),
        counterCurrency: (r[15] as String?)?.trim(),
        counterAmount: _toDec(r[16]),
        splitRatio: _toDec(r[17]),
        memo: r[18] as String?,
      );

  Future<Txn> create(Txn t) async {
    final r = await db.execute(Sql.named('''
      insert into txn (user_id, account_id, asset_id, txn_type, trade_date, settle_date, quantity, price,
                       currency, gross_amount, fee, tax, fx_rate, fx_rate_kind, counter_currency,
                       counter_amount, split_ratio, memo)
      values (@u, @acc::uuid, @ast::uuid, @t, @td::date, @sd::date, @q::numeric, @p::numeric,
              @c, @g::numeric, @fee::numeric, @tax::numeric, @fx::numeric, @fk, @cc,
              @ca::numeric, @sr::numeric, @memo)
      returning $_cols'''), parameters: {
      'u': t.userId,
      'acc': t.accountId,
      'ast': t.assetId,
      't': t.type.code,
      'td': _date(t.tradeDate),
      'sd': t.settleDate == null ? null : _date(t.settleDate!),
      'q': _dec(t.quantity),
      'p': _dec(t.price),
      'c': t.currency,
      'g': _dec(t.grossAmount),
      'fee': _dec(t.fee),
      'tax': _dec(t.tax),
      'fx': _dec(t.fxRate),
      'fk': t.fxRateKind.code,
      'cc': t.counterCurrency,
      'ca': _dec(t.counterAmount),
      'sr': _dec(t.splitRatio),
      'memo': t.memo,
    });
    return _row(r.first);
  }

  Future<Txn?> get(String userId, String id) async {
    final r = await db.execute(
        Sql.named('select $_cols from txn where user_id = @u and id = @id::uuid and deleted_at is null'),
        parameters: {'u': userId, 'id': id});
    return r.isEmpty ? null : _row(r.first);
  }

  Future<List<Txn>> listByAccount(String userId, String accountId) async {
    final r = await db.execute(Sql.named('''
      select $_cols from txn
      where user_id = @u and account_id = @a::uuid and deleted_at is null
      order by trade_date, created_at'''), parameters: {'u': userId, 'a': accountId});
    return r.map(_row).toList();
  }

  /// 수량·단가·수수료·메모 수정(수정 전 값은 DB 트리거가 txn_revision 에 남긴다)
  Future<Txn> update(Txn t) async {
    final r = await db.execute(Sql.named('''
      update txn set quantity = @q::numeric, price = @p::numeric, fee = @fee::numeric, memo = @memo
      where user_id = @u and id = @id::uuid and deleted_at is null returning $_cols'''), parameters: {
      'u': t.userId,
      'id': t.id,
      'q': _dec(t.quantity),
      'p': _dec(t.price),
      'fee': _dec(t.fee),
      'memo': t.memo,
    });
    if (r.isEmpty) throw StateError('거래가 없습니다: ${t.id}');
    return _row(r.first);
  }

  /// 삭제는 표시만 한다(이력 보존)
  Future<int> softDelete(String userId, String id) async {
    final r = await db.execute(Sql.named(
        'update txn set deleted_at = now() where user_id = @u and id = @id::uuid and deleted_at is null'),
        parameters: {'u': userId, 'id': id});
    return r.affectedRows;
  }

  Future<int> revisionCount(String userId, String id) async {
    final r = await db.execute(
        Sql.named('select count(*) from txn_revision where user_id = @u and txn_id = @id::uuid'),
        parameters: {'u': userId, 'id': id});
    return r.first[0] as int;
  }
}
