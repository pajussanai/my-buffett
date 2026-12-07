// mb_api 개발용 비밀번호를 env/db.dev.env(git 제외)에 만든다. 값은 화면·로그에 출력하지 않는다.
//
//   node scripts/mb-api-password.mjs create            # MB_API_PASSWORD 가 없을 때만 추가
//   node scripts/mb-api-password.mjs rotate            # 기존 값을 새 값으로 교체(이후 roles 재실행 필요)
//   node scripts/mb-api-password.mjs remove            # 줄 삭제(LOGIN 해제 뒤 정리용)
//   --env-file <경로>                                   # 시험용(기본: ../env/db.dev.env)
//
// 서버에 반영하려면 승인 후 `dart run mb_db:db roles --env dev` 를 실행한다(이 스크립트는 DB 에 접속하지 않는다).
import { randomBytes } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const args = process.argv.slice(2);
const cmd = args[0];
const i = args.indexOf('--env-file');
const file = i >= 0 ? args[i + 1] : resolve(dirname(fileURLToPath(import.meta.url)), '..', '..', 'env', 'db.dev.env');
const KEY = /^\s*MB_API_PASSWORD\s*=/;

const text = readFileSync(file, 'utf8');
const eol = text.includes('\r\n') ? '\r\n' : '\n';
const lines = text.split(/(?<=\n)/);
const has = lines.some((l) => KEY.test(l));
const fresh = () => `MB_API_PASSWORD=${randomBytes(32).toString('base64url')}${eol}`; // 256비트

if (cmd === 'create') {
  if (has) {
    console.error('MB_API_PASSWORD 가 이미 있습니다(바꾸려면 rotate).');
    process.exit(2);
  }
  writeFileSync(file, text + (text.endsWith('\n') || text === '' ? '' : eol) + fresh());
  console.log('MB_API_PASSWORD 생성(값 비표시, 43자, 256비트)');
} else if (cmd === 'rotate') {
  if (!has) {
    console.error('MB_API_PASSWORD 가 없습니다(create 를 쓰세요).');
    process.exit(2);
  }
  writeFileSync(file, lines.map((l) => (KEY.test(l) ? fresh() : l)).join(''));
  console.log('MB_API_PASSWORD 교체(값 비표시). 서버 반영: dart run mb_db:db roles --env dev');
} else if (cmd === 'remove') {
  writeFileSync(file, lines.filter((l) => !KEY.test(l)).join(''));
  console.log(has ? 'MB_API_PASSWORD 줄 삭제' : 'MB_API_PASSWORD 없음(변경 없음)');
} else {
  console.error('사용법: node scripts/mb-api-password.mjs create|rotate|remove [--env-file <경로>]');
  process.exit(64);
}
