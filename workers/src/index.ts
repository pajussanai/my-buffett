import { consoleLogger, createHandler, type Env, loadConfig, parseOrigins } from './app';
import { neonDb } from './db';
import { FIREBASE_CERTS_URL, FirebaseKeyStore } from './keystore';

// 키 캐시는 isolate 전역(요청 사이 재사용). 인증서는 공개값이다.
let keyStore: FirebaseKeyStore | undefined;

export default {
  async fetch(req, env): Promise<Response> {
    keyStore ??= new FirebaseKeyStore({ fetchCerts: () => fetch(FIREBASE_CERTS_URL) });
    const handler = createHandler({
      config: loadConfig(env),
      keyStore,
      dbFor: (url) => neonDb(url),
      nowSec: () => Math.floor(Date.now() / 1000),
      log: consoleLogger,
      allowedOrigins: parseOrigins(env.ALLOWED_ORIGINS),
    });
    return handler(req);
  },
} satisfies ExportedHandler<Env>;
