export interface D1PreparedStatementLike {
  bind(...values: unknown[]): D1PreparedStatementLike;
  first<T = Record<string, unknown>>(colName?: string): Promise<T | null>;
  all<T = Record<string, unknown>>(): Promise<{ results: T[]; success: boolean }>;
  run(): Promise<{ success: boolean; meta?: { changes?: number } }>;
}

export interface D1DatabaseLike {
  prepare(query: string): D1PreparedStatementLike;
  batch<T = unknown>(statements: D1PreparedStatementLike[]): Promise<T[]>;
}

export interface Env {
  JAM_ROOM: DurableObjectNamespace;
  SYNC_DB: D1DatabaseLike;
  AUTH_PEPPER?: string;
  JWT_SECRET?: string;
  GAS_MAIL_RELAY_URL?: string;
  GAS_MAIL_RELAY_SECRET?: string;
}

export const VALID_BUCKET_KEYS = [
  'favorites',
  'playlists',
  'artists',
  'pinned_styles',
  'settings',
  'taste_profile',
] as const;

export type BucketKey = (typeof VALID_BUCKET_KEYS)[number];

export type SyncTrigger = 'manual' | 'auto_open' | 'auto_close';

export interface SyncQuotaStatus {
  utcDate: string;
  manualUsed: number;
  manualLimit: number;
  manualRemaining: number;
  autoUsed: number;
  autoLimit: number;
  autoRemaining: number;
  resetAtMs: number;
}

export interface BucketItemEnvelope {
  data: unknown;
  updatedAtMs: number;
  deleted?: boolean;
}

export type BucketPayloadMap = Record<string, BucketItemEnvelope>;

export const CORS_HEADERS: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Authorization, X-Device-Name',
  'Access-Control-Expose-Headers': 'Retry-After, X-Sync-Quota',
  'Access-Control-Max-Age': '86400',
};

export function jsonResponse(
  data: unknown,
  status = 200,
  extraHeaders: Record<string, string> = {}
): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      ...CORS_HEADERS,
      ...extraHeaders,
    },
  });
}

export function getClientIp(request: Request): string {
  return (
    request.headers.get('CF-Connecting-IP')?.trim() ||
    request.headers.get('X-Forwarded-For')?.split(',')[0]?.trim() ||
    'unknown'
  );
}
