// 보유 수량 정합성(서버 측): 거래를 추가·수정·삭제했을 때 어떤 시점에도 보유 수량이 음수가 되지 않는지 검사한다.
// 계산은 계좌 × 자산 단위로 거래일·저장 순서대로 수량만 따라간다(매수·기초 잔고·이체 입고 +, 매도·이체 출고 −, 분할 ×비율).
// 소수 오차가 없도록 10^18 고정소수점 BigInt 로 계산한다(DB numeric(38,18)과 같은 자릿수).
import { type Db, runAsUser } from './db';
import { ApiError } from './errors';
import type { Identity } from './firebase';

export const POSITION_TYPES = ['buy', 'sell', 'opening_balance', 'transfer_in', 'transfer_out', 'split'] as const;
const POSITION_SET = new Set<string>(POSITION_TYPES);
const SCALE = 10n ** 18n;

export interface PosRow {
  id: string;
  txn_type: string;
  trade_date: string;
  created_at: string;
  quantity: string | null;
  split_ratio: string | null;
}

export function toFixed(s: string | null | undefined): bigint {
  if (!s) return 0n;
  const [i, f = ''] = s.split('.');
  return BigInt(i || '0') * SCALE + BigInt((f + '0'.repeat(18)).slice(0, 18));
}

/** 시간순으로 따라가며 처음 음수가 되는 거래 id(없으면 null) */
export function firstNegative(rows: PosRow[]): string | null {
  const ordered = [...rows].sort((a, b) =>
    a.trade_date !== b.trade_date ? (a.trade_date < b.trade_date ? -1 : 1) : a.created_at < b.created_at ? -1 : a.created_at > b.created_at ? 1 : 0,
  );
  let q = 0n;
  for (const r of ordered) {
    const n = toFixed(r.quantity);
    switch (r.txn_type) {
      case 'buy':
      case 'opening_balance':
      case 'transfer_in':
        q += n;
        break;
      case 'sell':
      case 'transfer_out':
        q -= n;
        break;
      case 'split':
        q = (q * toFixed(r.split_ratio)) / SCALE;
        break;
    }
    if (q < 0n) return r.id;
  }
  return null;
}

export const isPositionType = (t: unknown): boolean => typeof t === 'string' && POSITION_SET.has(t);

export const SQL_HOLDINGS = {
  position:
    'select id::text as id, txn_type, trade_date::text as trade_date, created_at::text as created_at, ' +
    'quantity::text as quantity, split_ratio::text as split_ratio from txn ' +
    'where deleted_at is null and account_id = $1::uuid and asset_id = $2::uuid and txn_type = any($3::text[])',
  existing:
    'select account_id::text as account_id, asset_id::text as asset_id, txn_type, created_at::text as created_at ' +
    'from txn where id = $1::uuid and deleted_at is null',
} as const;

export interface PendingTxn {
  accountId: string;
  assetId: string | null;
  type: string;
  tradeDate: string;
  quantity: string | null;
  splitRatio: string | null;
}

/** 수정·삭제 대상 거래(없으면 404) */
export async function existingTxn(db: Db, id: Identity, txnId: string) {
  const [rows] = await runAsUser(db, id, [{ text: SQL_HOLDINGS.existing, params: [txnId] }]);
  const r = rows?.[0];
  if (!r) throw new ApiError('not_found');
  return r as { account_id: string; asset_id: string | null; txn_type: string; created_at: string };
}

/**
 * [replaceId] 거래를 빼고(수정·삭제) [next] 를 더했을 때(추가·수정) 영향받는 계좌×자산마다 음수가 생기면 409.
 * 새 거래는 같은 날 기존 거래 뒤에 저장된 것으로 본다(수정이면 원래 저장 시각 유지).
 */
export async function assertHoldings(
  db: Db,
  id: Identity,
  opts: { replaceId?: string; replaceCreatedAt?: string; pairs: [string, string][]; next?: PendingTxn },
): Promise<void> {
  const unique = [...new Map(opts.pairs.map((p) => [`${p[0]}|${p[1]}`, p])).values()];
  if (unique.length === 0) return;
  const results = await runAsUser(
    db,
    id,
    unique.map(([acc, asset]) => ({ text: SQL_HOLDINGS.position, params: [acc, asset, [...POSITION_TYPES]] })),
  );
  unique.forEach(([acc, asset], i) => {
    const rows = ((results[i] ?? []) as unknown as PosRow[]).filter((r) => r.id !== opts.replaceId);
    const n = opts.next;
    if (n && isPositionType(n.type) && n.accountId === acc && n.assetId === asset) {
      rows.push({
        id: '__pending__',
        txn_type: n.type,
        trade_date: n.tradeDate,
        created_at: opts.replaceCreatedAt ?? '9999-12-31 23:59:59',
        quantity: n.quantity,
        split_ratio: n.splitRatio,
      });
    }
    if (firstNegative(rows) !== null) throw new ApiError('conflict', 'oversell', 'insufficient_holdings');
  });
}
