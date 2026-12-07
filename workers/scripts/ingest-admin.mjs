// 수집 관리 PC 스크립트 실행기(Node 22+): node scripts/ingest-admin.mjs <명령> --env dev|prod ...
// TypeScript 본체(ingest-admin-main.ts → src/admin/cli.ts)를 esbuild 로 메모리에서 묶어 바로 실행한다(빌드 파일을 쓰지 않음).
// 사용법·보호 장치: docs/phase7-3-ingestion-design.md §18
import { build } from 'esbuild';
import { fileURLToPath } from 'node:url';

const entry = fileURLToPath(new URL('./ingest-admin-main.ts', import.meta.url));
const r = await build({ entryPoints: [entry], bundle: true, platform: 'node', format: 'esm', target: 'node22', write: false, logLevel: 'error' });
await import(`data:text/javascript;base64,${Buffer.from(r.outputFiles[0].text).toString('base64')}`);
