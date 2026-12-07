// 수집 관리 PC 스크립트 진입점(Node). 직접 실행하지 말고 scripts/ingest-admin.mjs 로 실행한다.
// 연결정보·키는 환경변수에서만 읽는다(src/admin/cli.ts 의 보호 장치). wrangler·miniflare 를 쓰지 않으므로 로컬 추적 파일이 생기지 않는다.
import { runCli } from '../src/admin/cli';
import { neonDb } from '../src/db';

declare const process: { argv: string[]; env: Record<string, string | undefined>; exitCode?: number };

process.exitCode = await runCli({
  argv: process.argv.slice(2),
  env: process.env,
  makeDb: (url, o) => neonDb(url, { readOnly: o.readOnly }),
  fetch: (url, init) => fetch(url, init),
  now: () => new Date(),
  out: (line) => console.log(line),
});
