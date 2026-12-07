/// 실행 환경 설정. 값은 빌드할 때 `--dart-define-from-file=env/app.<환경>.json` 으로 넣는다.
///
/// 여기에는 **공개돼도 되는 값만** 둔다(앱 번들은 누구나 열어 볼 수 있다).
/// DB 연결 문자열·비밀번호는 절대 넣지 않는다. 앱은 Firebase 로그인 토큰으로 Cloudflare Workers API 만
/// 호출하고, DB 는 Workers 가 mb_api 역할로 접근한다(docs/phase3-security.md).
///
/// 환경 파일:
///   env/app.dev.json    APP_ENV=dev  APP_DEPLOY=local         로컬 개발(DEV Firebase, 로컬 Worker)
///   env/app.pages.json  APP_ENV=prod APP_DEPLOY=github-pages  GitHub Pages 검증(운영 Firebase)
///   env/app.prod.json   APP_ENV=prod APP_DEPLOY=production    향후 정식 배포(호스팅 미정)
class AppConfig {
  const AppConfig({required this.env, this.apiBaseUrl = '', this.deploy = 'local'});

  factory AppConfig.fromEnvironment() => const AppConfig(
        env: String.fromEnvironment('APP_ENV', defaultValue: 'dev'),
        apiBaseUrl: String.fromEnvironment('API_BASE_URL'),
        deploy: String.fromEnvironment('APP_DEPLOY', defaultValue: 'local'),
      );

  /// dev | prod (데이터·Firebase 프로젝트 구분)
  final String env;

  /// Cloudflare Workers API 주소(공개값, 끝의 / 없이). 비어 있으면 아직 연결 전(배포 전) → API 를 호출하지 않는다.
  final String apiBaseUrl;

  /// 배포 위치: local | github-pages | production (호스팅 구분, 데이터 구분은 [env])
  final String deploy;

  bool get isProd => env == 'prod';
  bool get apiConfigured => apiBaseUrl.isNotEmpty;

  /// GitHub Pages 검증 환경(운영 Firebase 를 쓰지만 정식 배포가 아님)
  bool get isVerification => deploy == 'github-pages';

  String get deployLabel => switch (deploy) {
        'local' => '로컬',
        'github-pages' => 'GitHub Pages 검증',
        'production' => '정식 배포',
        _ => deploy,
      };

  /// 화면 상단 표시(정식 운영이면 없음)
  String? get badgeLabel => !isProd ? '개발 환경' : (isVerification ? '검증 환경' : null);

  /// 설정값 오류(키 이름만, 값은 담지 않는다). 비어 있지 않으면 앱은 설정 오류 화면만 보여 준다.
  List<String> get problems => [
        if (env != 'dev' && env != 'prod') 'APP_ENV',
        if (!RegExp(r'^[a-z][a-z0-9-]{1,30}$').hasMatch(deploy)) 'APP_DEPLOY',
        if (apiBaseUrl.isNotEmpty && !_validApiBaseUrl) 'API_BASE_URL',
      ];

  /// https 주소(경로 허용, 끝 / ·쿼리·# 없음). http 는 개발 환경의 로컬 주소만.
  bool get _validApiBaseUrl {
    if (RegExp(r'^https://[a-z0-9.-]+(:\d{1,5})?(/[A-Za-z0-9._~-]+)*$').hasMatch(apiBaseUrl)) return true;
    return !isProd && RegExp(r'^http://(127\.0\.0\.1|localhost)(:\d{1,5})?$').hasMatch(apiBaseUrl);
  }
}
