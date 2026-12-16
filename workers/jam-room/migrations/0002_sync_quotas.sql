-- Additive migration adding UTC daily quota counters per user for Cloud Sync
-- Do NOT alter 0001_sync_auth.sql or drop any existing tables.

CREATE TABLE IF NOT EXISTS sync_daily_usage (
  user_id TEXT NOT NULL,
  utc_date TEXT NOT NULL,
  manual_count INTEGER NOT NULL DEFAULT 0,
  auto_count INTEGER NOT NULL DEFAULT 0,
  updated_at_ms INTEGER NOT NULL,
  PRIMARY KEY (user_id, utc_date)
);
