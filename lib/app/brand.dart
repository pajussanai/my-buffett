/// 앱 이름·문구를 한곳에서 관리한다(지시서 §7).
abstract final class Brand {
  static const nameKo = '나만의 버핏';
  static const nameEn = 'My Buffett';
  static const slogan = 'Think Long. Invest Wisely.';
  static const webTitle = '$nameKo | $nameEn';

  /// 공식 제휴로 보이지 않도록 설정·정보 화면에 항상 표시
  static const disclaimer =
      '나만의 버핏은 워런 버핏 또는 버크셔 해서웨이와 제휴하거나 관련된 서비스가 아닌 개인용 투자 관리 앱입니다. '
      '앱의 분석과 계획은 참고용이며, 실제 매매 결정과 실행은 사용자가 직접 합니다.';
}
