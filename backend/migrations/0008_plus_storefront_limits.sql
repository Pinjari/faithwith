-- 0008_plus_storefront_limits.sql
-- Store verified subscriber storefront ('IN' | 'US') so Plus tier limits can
-- be tuned per storefront via Worker config without an app release.

ALTER TABLE users ADD COLUMN billing_storefront TEXT
  CHECK (billing_storefront IN ('IN', 'US'));
