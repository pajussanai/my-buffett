#!/usr/bin/env bash
# 테스트 전용 RSA 키·자체 서명 인증서 생성(실제 Firebase 키 아님). 결과: test/fixtures/keys.ts
# 다시 만들 때: bash test/fixtures/generate.sh
set -euo pipefail
cd "$(dirname "$0")"
tmp=.tmp-gen; rm -rf "$tmp"; mkdir -p "$tmp"
trap 'rm -rf "$tmp"' EXIT
{
  echo '// 자동 생성(generate.sh). 테스트 전용 키 — 실제 Firebase 키와 무관하며 운영에서 쓰지 않는다.'
  echo '/* eslint-disable */'
  for name in k1 k2 evil weak; do
    bits=2048; [ "$name" = weak ] && bits=1024   # weak: 키 길이 하한(2048) 검사용
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:$bits -out "$tmp/$name.key" 2>/dev/null
    MSYS_NO_PATHCONV=1 openssl req -new -x509 -key "$tmp/$name.key" -out "$tmp/$name.crt" -days 3650 \
      -subj "/CN=mb-test-only-$name.invalid" 2>/dev/null
    echo "export const ${name}Key = \`$(cat "$tmp/$name.key")\`;"
    echo "export const ${name}Cert = \`$(cat "$tmp/$name.crt")\`;"
  done
} > keys.ts
echo "생성: $(pwd)/keys.ts"
