// 기본(모의) 시험 실행에서만 쓰는 설정: 시험 격리 안의 전역 fetch 로 외부에 나가는 요청을 모두 막는다.
// 모의 시험은 주입한 가짜 fetch 나 SELF(서비스 바인딩)만 써야 한다. 여기에 걸리면 그 시험이 실제 네트워크에 의존한다는 뜻이다.
// 실제 외부 연결 시험(MB_REAL_TESTS 로 명시 선택)에서는 이 파일을 쓰지 않는다(vitest.config.ts).
const realFetch = globalThis.fetch;
const LOOPBACK = new Set(['localhost', '127.0.0.1', '[::1]']);

globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
  const url = new URL(input instanceof Request ? input.url : String(input));
  if (LOOPBACK.has(url.hostname)) return realFetch(input, init);
  // 주소 전체(질의 문자열에 키가 있을 수 있음)는 남기지 않고 호스트만 알린다
  throw new TypeError(`외부 네트워크 차단(모의 시험): ${url.hostname}`);
}) as typeof fetch;
