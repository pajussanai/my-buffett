/// DB에 저장되는 코드값과 화면 이름을 한곳에서 관리한다.
/// 코드값을 바꾸면 DB CHECK 제약(db/migrations)도 같이 바꿔야 한다.
library;

/// 자산군 8종(지시서 §4)
enum AssetClass {
  krStock('kr_stock', '국내 주식'),
  globalStock('global_stock', '해외 주식'),
  krEtf('kr_etf', '국내 ETF'),
  globalEtf('global_etf', '해외 ETF'),
  bond('bond', '채권·채권 ETF'),
  cashEquivalent('cash_equivalent', '예금·현금성'),
  crypto('crypto', '암호화폐'),
  other('other', '기타 금융상품');

  const AssetClass(this.code, this.label);
  final String code;
  final String label;

  static AssetClass fromCode(String code) =>
      values.firstWhere((e) => e.code == code,
          orElse: () => throw ArgumentError('알 수 없는 자산군: $code'));
}

/// 계좌 유형
enum AccountType {
  brokerage('brokerage', '일반 증권'),
  isa('isa', 'ISA'),
  pensionSavings('pension_savings', '연금저축'),
  irp('irp', 'IRP'),
  bank('bank', '은행 예금'),
  cryptoExchange('crypto_exchange', '코인 거래소'),
  other('other', '기타');

  const AccountType(this.code, this.label);
  final String code;
  final String label;

  static AccountType fromCode(String code) =>
      values.firstWhere((e) => e.code == code,
          orElse: () => throw ArgumentError('알 수 없는 계좌 유형: $code'));
}

/// 거래 유형(설계 05 §2: 외부 현금흐름과 내부 거래를 구분)
enum TxnType {
  deposit('deposit', '입금', external: true),
  withdraw('withdraw', '출금', external: true),
  openingBalance('opening_balance', '기초 잔고', external: true),
  buy('buy', '매수'),
  sell('sell', '매도'),
  dividend('dividend', '배당'),
  interest('interest', '이자'),
  fee('fee', '수수료'),
  tax('tax', '세금'),
  fxExchange('fx_exchange', '환전'),
  transferIn('transfer_in', '계좌 이체 입고'),
  transferOut('transfer_out', '계좌 이체 출고'),
  split('split', '분할·병합'),
  productOpen('product_open', '상품 가입'),
  productMature('product_mature', '상품 만기');

  const TxnType(this.code, this.label, {this.external = false});
  final String code;
  final String label;

  /// 포트폴리오 밖↔안으로 오가는 돈(수익률 계산에서 "넣고 뺀 돈")인지
  final bool external;

  static TxnType fromCode(String code) =>
      values.firstWhere((e) => e.code == code,
          orElse: () => throw ArgumentError('알 수 없는 거래 유형: $code'));
}

/// 거래 원화 환산 환율의 종류
enum FxRateKind {
  /// 증권사 실제 환전 환율
  actual('actual'),

  /// 그날 기준 환율로 넣은 추정값(화면에 "추정" 표시)
  referenceEstimate('reference_estimate'),

  /// 원화 거래라 환율 없음
  none('none');

  const FxRateKind(this.code);
  final String code;

  static FxRateKind fromCode(String code) =>
      values.firstWhere((e) => e.code == code,
          orElse: () => throw ArgumentError('알 수 없는 환율 종류: $code'));
}
