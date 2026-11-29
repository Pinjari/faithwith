ALTER TABLE credit_balances ADD COLUMN email_welcome_granted INTEGER NOT NULL DEFAULT 0
  CHECK (email_welcome_granted IN (0, 1));
