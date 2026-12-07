import 'package:decimal/decimal.dart';

import 'enums.dart';

/// 월급·월 투자 예산(적용 시작 월부터 유효, 덮어쓰지 않고 쌓는다).
/// 값이 null이면 "미설정" — 앱은 임의 값을 넣지 않는다.
class BudgetSetting {
  const BudgetSetting({
    this.id,
    required this.userId,
    required this.effectiveMonth,
    this.monthlySalary,
    this.monthlyBudget,
    this.currency = 'KRW',
  });

  final String? id;
  final String userId;

  /// 그 달 1일
  final DateTime effectiveMonth;
  final Decimal? monthlySalary;
  final Decimal? monthlyBudget;
  final String currency;

  BudgetSetting copyWith({Decimal? monthlySalary, Decimal? monthlyBudget}) =>
      BudgetSetting(
        id: id,
        userId: userId,
        effectiveMonth: effectiveMonth,
        monthlySalary: monthlySalary ?? this.monthlySalary,
        monthlyBudget: monthlyBudget ?? this.monthlyBudget,
        currency: currency,
      );
}

class Account {
  const Account({
    this.id,
    required this.userId,
    required this.name,
    required this.institution,
    required this.type,
    this.baseCurrency = 'KRW',
    this.fractionalAllowed = false,
    this.isActive = true,
    this.memo,
  });

  final String? id;
  final String userId;
  final String name;
  final String institution;
  final AccountType type;
  final String baseCurrency;
  final bool fractionalAllowed;
  final bool isActive;
  final String? memo;

  Account copyWith({String? name, bool? isActive, String? memo}) => Account(
        id: id,
        userId: userId,
        name: name ?? this.name,
        institution: institution,
        type: type,
        baseCurrency: baseCurrency,
        fractionalAllowed: fractionalAllowed,
        isActive: isActive ?? this.isActive,
        memo: memo ?? this.memo,
      );
}

class Asset {
  const Asset({
    this.id,
    required this.userId,
    required this.name,
    this.symbol,
    this.exchange,
    required this.currency,
    required this.assetClass,
    this.priceSource,
    this.sourceSymbol,
    this.quantityDecimals = 0,
    this.isManualValuation = false,
    this.country,
    this.memo,
    this.defaultAccountId,
    this.targetWeight,
    this.instrumentId,
  });

  final String? id;
  final String userId;
  final String name;
  final String? symbol;
  final String? exchange;
  final String currency;
  final AssetClass assetClass;

  /// 시세 출처 ID(data_source.id), 수집 단계에서 채운다.
  final String? priceSource;
  final String? sourceSymbol;

  /// 수량 소수 자릿수(국내 주식 0, 코인 8 등)
  final int quantityDecimals;

  /// 시세가 없어 평가액을 직접 입력하는 상품
  final bool isManualValuation;

  /// 거래 국가(예: KR, US). DB asset.meta.country
  final String? country;

  /// 메모. DB asset.meta.memo
  final String? memo;

  /// 주로 보유하는 계좌(거래 입력 기본값). DB asset.meta.default_account_id
  final String? defaultAccountId;

  /// 종목 목표 비중(투자 후 총액 기준 0~1, 직접 입력). null = 자산군 안에서 현재 평가액 비율로 자동. DB asset.meta.target_weight
  final Decimal? targetWeight;

  /// 연결된 공용 종목(자동 시세, 예: KRX:005930). null 이면 직접 입력 가격만 쓴다. DB asset.instrument_id(0007)
  final String? instrumentId;

  Asset copyWith({String? name, String? priceSource, String? sourceSymbol}) =>
      Asset(
        id: id,
        userId: userId,
        name: name ?? this.name,
        symbol: symbol,
        exchange: exchange,
        currency: currency,
        assetClass: assetClass,
        priceSource: priceSource ?? this.priceSource,
        sourceSymbol: sourceSymbol ?? this.sourceSymbol,
        quantityDecimals: quantityDecimals,
        isManualValuation: isManualValuation,
        country: country,
        memo: memo,
        defaultAccountId: defaultAccountId,
        targetWeight: targetWeight,
        instrumentId: instrumentId,
      );
}

/// 거래(모든 계산의 원본). 금액은 현지 통화 기준.
class Txn {
  Txn({
    this.id,
    required this.userId,
    required this.accountId,
    this.assetId,
    required this.type,
    required this.tradeDate,
    this.settleDate,
    this.quantity,
    this.price,
    required this.currency,
    this.grossAmount,
    Decimal? fee,
    Decimal? tax,
    this.fxRate,
    this.fxRateKind = FxRateKind.none,
    this.counterCurrency,
    this.counterAmount,
    this.splitRatio,
    this.memo,
    this.createdAt,
  })  : fee = fee ?? Decimal.zero,
        tax = tax ?? Decimal.zero;


  final String? id;
  final String userId;
  final String accountId;
  final String? assetId;
  final TxnType type;
  final DateTime tradeDate;
  final DateTime? settleDate;
  final Decimal? quantity;
  final Decimal? price;
  final String currency;
  final Decimal? grossAmount;
  final Decimal fee;
  final Decimal tax;
  final Decimal? fxRate;
  final FxRateKind fxRateKind;
  final String? counterCurrency;
  final Decimal? counterAmount;
  final Decimal? splitRatio;
  final String? memo;

  /// 저장 시각(같은 날 거래의 순서를 정할 때 쓴다)
  final DateTime? createdAt;

  Txn copyWith({Decimal? quantity, Decimal? price, Decimal? fee, String? memo}) =>
      Txn(
        id: id,
        userId: userId,
        accountId: accountId,
        assetId: assetId,
        type: type,
        tradeDate: tradeDate,
        settleDate: settleDate,
        quantity: quantity ?? this.quantity,
        price: price ?? this.price,
        currency: currency,
        grossAmount: grossAmount,
        fee: fee ?? this.fee,
        tax: tax,
        fxRate: fxRate,
        fxRateKind: fxRateKind,
        counterCurrency: counterCurrency,
        counterAmount: counterAmount,
        splitRatio: splitRatio,
        memo: memo ?? this.memo,
        createdAt: createdAt,
      );
}
