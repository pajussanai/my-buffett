// Git 이 추적할 파일(추적 중 + 무시되지 않은 새 파일)에 비밀값·비밀 파일이 없는지 검사한다. 값은 출력하지 않는다.
//
//   node tool/check-repo-secrets.mjs                 # 현재 저장소(git ls-files)
//   node tool/check-repo-secrets.mjs --git-dir <경로>  # 저장소가 아직 없을 때: 임시 git-dir 로 .gitignore 규칙만 적용해 목록을 만든다
//
// 실패하면 종료 코드 1.
import { execFileSync } from 'node:child_process';
import { readFileSync, statSync } from 'node:fs';
import { resolve } from 'node:path';

const root = resolve(new URL('..', import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
const i = process.argv.indexOf('--git-dir');
const gitArgs = i >= 0 ? [`--git-dir=${process.argv[i + 1]}`, `--work-tree=${root}`] : ['-C', root];
const files = execFileSync('git', [...gitArgs, 'ls-files', '-z', '--cached', '--others', '--exclude-standard'], { encoding: 'utf8', maxBuffer: 64 << 20 })
  .split('\0').filter(Boolean);

// 올라가면 안 되는 파일(경로)
const BAD_PATH = [
  /(^|\/)env\/db\.[^/]*\.env$/, /(^|\/)\.dev\.vars(\..*)?$/, /(^|\/)\.env(\.[^/]*)?$/, /\.env$/,
  /\.(pem|key|p8|p12|pfx|jks|keystore)$/i, /firebase-adminsdk.*\.json$/i, /service[-_]?account.*\.json$/i,
  /(^|\/)db\/(applied|backups)\//, /(^|\/)\.wrangler\//, /(^|\/)id_(rsa|ecdsa|ed25519)/,
];
// 내용 패턴(비밀값 형식). 문서·예시의 자리표시(USER:PASSWORD@ep-xxxx…, db.example 등)는 걸리지 않게 실제 형식만 본다.
const BAD_TEXT = [
  [/postgres(ql)?:\/\/[^\s:@'"`/]+:(?!PASSWORD@|password@|pw@|secret)[^\s@'"`<>]{8,}@ep-(?!x{3,}|y{3,})[a-z0-9]+-[a-z0-9-]+\.[a-z0-9-]+\.aws\.neon\.tech/i, 'Neon DB 주소(비밀번호 포함)'],
  [/-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----/, '개인키'],
  [/"private_key"\s*:\s*"-----BEGIN/, '서비스 계정 키'],
  [/\bnpg_[A-Za-z0-9]{12,}/, 'Neon 비밀번호 형식'],
  [/\bghp_[A-Za-z0-9]{30,}|\bgithub_pat_[A-Za-z0-9_]{30,}/, 'GitHub 토큰'],
];
// 로컬 전용: 실제 비밀 파일이 있으면(개발 PC) 그 값이 그대로 들어간 파일이 있는지 본다. CI 에는 이 파일들이 없다.
const known = new Set();
for (const f of ['env/db.dev.env', 'env/db.prod.env', 'env/db.test.env', 'workers/.dev.vars']) {
  let text; try { text = readFileSync(resolve(root, f), 'utf8').replace(/^\uFEFF/, ''); } catch { continue; }
  for (const l of text.split(/\r?\n/)) {
    const m = /^\s*([A-Z_0-9]+)\s*=\s*(.*?)\s*$/.exec(l); if (!m) continue;
    const v = m[2].replace(/^["']|["']$/g, ''); if (v.length < 12) continue;
    known.add(v);
    try { const u = new URL(v); if (u.password && decodeURIComponent(u.password).length >= 12) known.add(decodeURIComponent(u.password)); } catch {}
  }
}
// 시험용 가짜 키처럼 의도된 예외(경로)
const ALLOW_TEXT = [/^workers\/test\/fixtures\/keys\.ts$/];

const problems = [];
let scanned = 0;
for (const f of files) {
  if (BAD_PATH.some((re) => re.test(f))) { problems.push(`비밀 파일이 추적 대상: ${f}`); continue; }
  const p = resolve(root, f);
  let st; try { st = statSync(p); } catch { continue; }
  if (!st.isFile() || st.size > 5 << 20) continue;
  const buf = readFileSync(p);
  if (buf.includes(0)) continue; // 바이너리
  scanned++;
  if (ALLOW_TEXT.some((re) => re.test(f))) continue;
  const t = buf.toString('utf8');
  for (const [re, label] of BAD_TEXT) if (re.test(t)) problems.push(`${label} 형식: ${f}`);
  for (const v of known) if (t.includes(v)) { problems.push(`로컬 비밀 파일의 실제 값이 들어 있음: ${f}`); break; }
}
console.log(`추적 대상 파일 ${files.length}개 · 내용 검사 ${scanned}개 · 로컬 실제 값 대조 ${known.size}개`);
if (problems.length) { console.error('비밀값 검사 실패:\n- ' + problems.join('\n- ')); process.exit(1); }
console.log('비밀값 검사 통과');
