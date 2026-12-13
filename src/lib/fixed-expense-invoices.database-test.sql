-- Synthetic fixtures only. Run against a disposable local PostgreSQL database.
CREATE ROLE authenticated;
CREATE ROLE service_role;
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;
CREATE TABLE public.cards (id uuid PRIMARY KEY, user_id uuid NOT NULL, closing_day integer NOT NULL, due_day integer NOT NULL);
CREATE TABLE public.transactions (id uuid PRIMARY KEY, user_id uuid NOT NULL, card_id uuid);
CREATE TABLE public.card_invoice_payments (
  id uuid PRIMARY KEY, user_id uuid NOT NULL, card_id uuid NOT NULL, invoice_key text NOT NULL,
  UNIQUE(card_id, invoice_key)
);
CREATE TABLE public.fixed_expenses (id uuid PRIMARY KEY, user_id uuid NOT NULL);
CREATE TABLE public.fixed_expense_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL,
  fixed_expense_id uuid NOT NULL REFERENCES public.fixed_expenses(id) ON DELETE CASCADE,
  period_key text NOT NULL, due_date date NOT NULL, amount numeric NOT NULL DEFAULT 0,
  transaction_id uuid REFERENCES public.transactions(id) ON DELETE SET NULL,
  created_transaction boolean NOT NULL DEFAULT false, paid_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(), UNIQUE(fixed_expense_id, period_key)
);
ALTER TABLE public.fixed_expense_payments ENABLE ROW LEVEL SECURITY;
CREATE POLICY "own fixed expense payments" ON public.fixed_expense_payments FOR ALL TO authenticated
  USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
\ir ../../drizzle/migrations/0004_fixed_expense_invoice_sync.sql

INSERT INTO public.cards VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 3, 10),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 3, 10);
INSERT INTO public.fixed_expenses VALUES
  ('aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111'),
  ('bbbbbbb1-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222'),
  ('ccccccc1-cccc-cccc-cccc-cccccccccccc', '11111111-1111-1111-1111-111111111111'),
  ('ddddddd1-dddd-dddd-dddd-dddddddddddd', '11111111-1111-1111-1111-111111111111');
INSERT INTO public.transactions VALUES
  ('eeeeeee1-eeee-eeee-eeee-eeeeeeeeeeee', '11111111-1111-1111-1111-111111111111', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');

DO $$
DECLARE linked uuid; manual uuid; other_month uuid; other_user uuid;
BEGIN
  -- Existing charge linked to an open invoice: launched, not paid.
  INSERT INTO public.fixed_expense_payments
    (id,user_id,fixed_expense_id,period_key,due_date,amount,transaction_id,card_id,invoice_key)
  VALUES
    ('aaaaaaa2-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-11','2026-11-05',100,'eeeeeee1-eeee-eeee-eeee-eeeeeeeeeeee','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-11')
  RETURNING id INTO linked;
  IF EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE id=linked AND invoice_payment_id IS NOT NULL) THEN RAISE EXCEPTION 'Open invoice marked as paid'; END IF;

  -- Manual and other-period/user rows must remain independent.
  INSERT INTO public.fixed_expense_payments (id,user_id,fixed_expense_id,period_key,due_date,amount)
  VALUES ('ddddddd2-dddd-dddd-dddd-dddddddddddd','11111111-1111-1111-1111-111111111111','ddddddd1-dddd-dddd-dddd-dddddddddddd','2026-11','2026-11-05',50)
  RETURNING id INTO manual;
  INSERT INTO public.fixed_expense_payments (id,user_id,fixed_expense_id,period_key,due_date,amount,card_id,invoice_key)
  VALUES
    ('aaaaaaa3-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-12','2026-12-05',100,'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-12');
  INSERT INTO public.fixed_expense_payments (id,user_id,fixed_expense_id,period_key,due_date,amount,card_id,invoice_key)
  VALUES
    ('bbbbbbb2-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222','bbbbbbb1-bbbb-bbbb-bbbb-bbbbbbbbbbbb','2026-11','2026-11-05',100,'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','2026-11')
  RETURNING id INTO other_user;
  SELECT id INTO other_month FROM public.fixed_expense_payments WHERE period_key='2026-12';

  INSERT INTO public.card_invoice_payments VALUES
    ('fffffff1-ffff-ffff-ffff-ffffffffffff','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-11');
  IF NOT EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE id=linked AND invoice_payment_id='fffffff1-ffff-ffff-ffff-ffffffffffff') THEN RAISE EXCEPTION 'Paid invoice did not settle fixed expense'; END IF;
  IF EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE id IN (other_month,other_user) AND invoice_payment_id IS NOT NULL) THEN RAISE EXCEPTION 'Cross-period or cross-user settlement'; END IF;
  IF (SELECT invoice_payment_id FROM public.fixed_expense_payments WHERE id=manual) IS NOT NULL THEN RAISE EXCEPTION 'Manual payment changed'; END IF;

  -- Repeating invoice payment is idempotent.
  INSERT INTO public.card_invoice_payments VALUES
    ('fffffff2-ffff-ffff-ffff-ffffffffffff','11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-11')
  ON CONFLICT (card_id,invoice_key) DO UPDATE SET invoice_key=EXCLUDED.invoice_key;
  IF (SELECT count(*) FROM public.card_invoice_payments) <> 1 THEN RAISE EXCEPTION 'Duplicate invoice payment'; END IF;
  IF (SELECT count(*) FROM public.fixed_expense_payments WHERE invoice_payment_id='fffffff1-ffff-ffff-ffff-ffffffffffff') <> 1 THEN RAISE EXCEPTION 'Duplicate fixed settlement'; END IF;

  -- Linking after invoice payment settles immediately, without another transaction.
  INSERT INTO public.fixed_expense_payments (id,user_id,fixed_expense_id,period_key,due_date,amount,card_id,invoice_key)
  VALUES ('ccccccc2-cccc-cccc-cccc-cccccccccccc','11111111-1111-1111-1111-111111111111','ccccccc1-cccc-cccc-cccc-cccccccccccc','2026-11','2026-11-05',25,'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-11');
  IF NOT EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE fixed_expense_id='ccccccc1-cccc-cccc-cccc-cccccccccccc' AND invoice_payment_id='fffffff1-ffff-ffff-ffff-ffffffffffff') THEN RAISE EXCEPTION 'Late link did not reconcile paid invoice'; END IF;
  IF (SELECT count(*) FROM public.transactions) <> 1 THEN RAISE EXCEPTION 'Synchronization created a duplicate transaction'; END IF;

  -- Undo clears only invoice-derived settlement; links and manual payments survive.
  DELETE FROM public.card_invoice_payments WHERE id='fffffff1-ffff-ffff-ffff-ffffffffffff';
  IF EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE card_id IS NOT NULL AND invoice_payment_id IS NOT NULL) THEN RAISE EXCEPTION 'Undo left invoice-derived paid state'; END IF;
  IF (SELECT count(*) FROM public.fixed_expense_payments WHERE id IN (linked,manual,other_month,other_user)) <> 4 THEN RAISE EXCEPTION 'Undo erased occurrence links'; END IF;
  IF (SELECT count(*) FROM public.transactions) <> 1 THEN RAISE EXCEPTION 'Undo changed a transaction'; END IF;
END $$;
