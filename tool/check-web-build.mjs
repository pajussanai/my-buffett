// Flutter Web 빌드 결과 검사(GitHub Pages 하위 경로 배포용). 외부 네트워크를 쓰지 않는다.
//
//   node tool/check-web-build.mjs <빌드 폴더> --base-href /<저장소>/ --project <Firebase 프로젝트> [--forbid-project <다른 프로젝트>]...
//
// 검사:
//   1) index.html 의 <base href> 가 기대값과 같다
//   2) index.html·manifest.json 이 참조하는 파일이 모두 상대 경로이고 빌드 폴더에 있다(하위 경로에서도 깨지지 않음)
//   3) 부트스트랩·main.dart.js·assets/FontManifest.json·AssetManifest 가 있고, 폰트 매니페스트의 파일이 모두 있다
//   4) main.dart.js 에 기대한 Firebase 프로젝트가 있고, 금지한 프로젝트(다른 환경)는 없다
//   5) 빌드 폴더의 텍스트 파일 전체에 비밀값 형식(DB 주소·개인키·서비스 계정)이 없다
//   6) 로컬 HTTP 서버로 <base href> 아래에서 위 파일들을 실제로 받아 본다(200)
// 실패하면 종료 코드 1. 값(키 등)은 출력하지 않는다.
import { createServer } from 'node:http';
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { extname, join, normalize, relative, sep } from 'node:path';

const args = process.argv.slice(2);
const dir = args[0];
const opt = (n) => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : undefined; };
const all = (n) => args.flatMap((a, i) => (a === n ? [args[i + 1]] : []));
const baseHref = opt('--base-href');
const project = opt('--project');
const forbid = all('--forbid-project');
if (!dir || !baseHref || !project || !/^\/([A-Za-z0-9._-]+\/)*$/.test(baseHref)) {
  console.error('사용법: node tool/check-web-build.mjs <빌드 폴더> --base-href /<경로>/ --project <id> [--forbid-project <id>]');
  process.exit(64);
}

const problems = [];
const ok = (cond, msg) => { if (!cond) problems.push(msg); return cond; };
const read = (p) => readFileSync(join(dir, p), 'utf8');
const has = (p) => existsSync(join(dir, p)) && statSync(join(dir, p)).isFile();

// 1) base href
const index = read('index.html');
const base = /<base href="([^"]*)"/.exec(index)?.[1];
ok(base === baseHref, `base href 가 다름(기대 ${baseHref}, 실제 ${base})`);

// 2) index.html·manifest 참조
const refs = new Set();
for (const m of index.matchAll(/\s(?:href|src)="([^"]+)"/g)) if (m[1] !== base) refs.add(m[1]);
const manifest = JSON.parse(read('manifest.json'));
for (const i of manifest.icons ?? []) refs.add(i.src);
ok(!manifest.start_url || !manifest.start_url.startsWith('/'), `manifest start_url 이 절대 경로(${manifest.start_url})`);
for (const r of refs) {
  if (/^(https?:|data:|#)/.test(r)) continue; // 외부(CDN) 주소는 아래 목록으로 따로 보고
  ok(!r.startsWith('/'), `절대 경로 참조(하위 경로에서 깨짐): ${r}`);
  ok(has(r.split(/[?#]/)[0]), `참조 파일 없음: ${r}`);
}
const external = [...refs].filter((r) => /^https?:/.test(r));

// 3) 필수 파일·폰트
const required = ['flutter_bootstrap.js', 'main.dart.js', 'assets/FontManifest.json', 'favicon.png', 'manifest.json'];
for (const f of required) ok(has(f), `필수 파일 없음: ${f}`);
ok(has('assets/AssetManifest.bin') || has('assets/AssetManifest.json') || has('assets/AssetManifest.bin.json'), 'AssetManifest 없음');
const fonts = JSON.parse(read('assets/FontManifest.json')).flatMap((f) => f.fonts.map((x) => `assets/${x.asset}`));
for (const f of fonts) ok(has(f), `폰트 파일 없음: ${f}`);

// 4) Firebase 프로젝트
const js = read('main.dart.js');
ok(js.includes(project), `main.dart.js 에 Firebase 프로젝트 ${project} 없음`);
for (const f of forbid) ok(!js.includes(f), `main.dart.js 에 금지한 프로젝트 ${f} 가 들어 있음(환경 혼합)`);

// 5) 비밀값 형식
const SECRET = [/postgres(ql)?:\/\/[^\s"']+/i, /-----BEGIN [A-Z ]*PRIVATE KEY-----/, /"private_key"\s*:/, /"client_email"\s*:\s*"[^"]+gserviceaccount/, /npg_[A-Za-z0-9]{8,}/];
const walk = (d) => readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(d, e.name)) : [join(d, e.name)]));
const textExt = new Set(['.js', '.json', '.html', '.css', '.txt', '.map', '.mjs', '']);
for (const f of walk(dir)) {
  if (!textExt.has(extname(f))) continue;
  const t = readFileSync(f, 'utf8');
  for (const re of SECRET) ok(!re.test(t), `비밀값 형식 발견(${re.source}): ${relative(dir, f)}`);
}

// 6) 로컬 서버로 하위 경로에서 받아 보기
const server = createServer((req, res) => {
  const url = decodeURIComponent((req.url ?? '/').split('?')[0]);
  if (!url.startsWith(baseHref)) { res.writeHead(404).end(); return; }
  let p = normalize(url.slice(baseHref.length) || 'index.html');
  if (p.startsWith('..') || p.includes(`..${sep}`)) { res.writeHead(400).end(); return; }
  if (p.endsWith(sep) || p === '.') p = join(p, 'index.html');
  const fp = join(dir, p);
  if (!existsSync(fp) || !statSync(fp).isFile()) { res.writeHead(404).end(); return; }
  res.writeHead(200).end(readFileSync(fp));
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const port = server.address().port;
const fetched = { ok: 0, fail: [] };
for (const p of ['', ...refs, ...required, ...fonts].filter((r) => !/^(https?:|data:|#)/.test(r))) {
  const res = await fetch(`http://127.0.0.1:${port}${baseHref}${p}`);
  if (res.status === 200) fetched.ok++; else fetched.fail.push(`${p || '(index)'}:${res.status}`);
}
server.close();
ok(fetched.fail.length === 0, `하위 경로 HTTP 실패: ${fetched.fail.join(', ')}`);

console.log(`base href ${base} · 참조 ${refs.size}개 · 필수 ${required.length}개 · 폰트 ${fonts.length}개 · HTTP 200 ${fetched.ok}개 · 프로젝트 ${project} 포함 · 금지 프로젝트 ${forbid.length ? forbid.join(',') + ' 없음' : '(지정 안 함)'}`);
if (external.length) console.log('외부 주소 참조(배포 환경에서 받아야 함):', external.join(', '));
if (problems.length) { console.error('검사 실패:\n- ' + problems.join('\n- ')); process.exit(1); }
console.log('검사 통과');
