DO $$ BEGIN
  IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END $$;
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;
CREATE TABLE public.cards(id uuid PRIMARY KEY,user_id uuid NOT NULL,name text,closing_day integer,due_day integer);
CREATE TABLE public.fixed_expenses(id uuid PRIMARY KEY,user_id uuid NOT NULL,name text,amount numeric,is_estimate boolean,category_id uuid,frequency text,interval_months integer,due_day integer,start_date date,payment_method text,note text,active boolean);
CREATE TABLE public.transactions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid NOT NULL,card_id uuid,type text,amount numeric,date date,category_id uuid,payment_method text,description text,note text,invoice_payment_id uuid);
CREATE TABLE public.card_invoice_payments(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid NOT NULL,card_id uuid NOT NULL,invoice_key text NOT NULL,UNIQUE(card_id,invoice_key));
CREATE TABLE public.fixed_expense_payments(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid NOT NULL,fixed_expense_id uuid REFERENCES public.fixed_expenses(id),period_key text,due_date date,amount numeric,transaction_id uuid REFERENCES public.transactions(id),created_transaction boolean DEFAULT false,UNIQUE(fixed_expense_id,period_key));
CREATE POLICY "own fixed expense payments" ON public.fixed_expense_payments FOR ALL TO authenticated USING(auth.uid()=user_id) WITH CHECK(auth.uid()=user_id);
\ir ../../drizzle/migrations/0004_fixed_expense_invoice_sync.sql

GRANT SELECT,INSERT,UPDATE,DELETE ON ALL TABLES IN SCHEMA public TO authenticated;
ALTER TABLE public.cards ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fixed_expenses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.card_invoice_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fixed_expense_payments ENABLE ROW LEVEL SECURITY;
CREATE POLICY own ON public.cards TO authenticated USING(auth.uid()=user_id) WITH CHECK(auth.uid()=user_id);
CREATE POLICY own ON public.fixed_expenses TO authenticated USING(auth.uid()=user_id) WITH CHECK(auth.uid()=user_id);
CREATE POLICY own ON public.transactions TO authenticated USING(auth.uid()=user_id) WITH CHECK(auth.uid()=user_id);
CREATE POLICY own ON public.card_invoice_payments TO authenticated USING(auth.uid()=user_id) WITH CHECK(auth.uid()=user_id);
\ir ../../drizzle/migrations/0005_atomic_fixed_expense_launch.sql

-- Fixtures exist only in this disposable database.
INSERT INTO public.cards VALUES
('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','MELI+',25,5),
('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222','Other owner',3,10);
INSERT INTO public.fixed_expenses VALUES
('aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','Internet',100,false,NULL,'monthly',1,5,'2026-01-01','credit',NULL,true),
('aaaaaaa2-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','Energia',50,false,NULL,'monthly',1,5,'2026-01-01','credit',NULL,true),
('aaaaaaa3-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','Manual',30,false,NULL,'monthly',1,5,'2026-01-01','pix',NULL,true),
('bbbbbbb1-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222','Other owner',80,false,NULL,'monthly',1,5,'2026-01-01','credit',NULL,true);
INSERT INTO public.transactions(user_id,card_id,type,amount,date,description)
VALUES('11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','expense',50,'2026-12-05','Energia');
INSERT INTO public.fixed_expense_payments(user_id,fixed_expense_id,period_key,due_date,amount)
VALUES('11111111-1111-1111-1111-111111111111','aaaaaaa3-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-12','2026-12-05',30);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-1111-1111-111111111111',false);
DO $$
DECLARE n integer; result text;
BEGIN
  IF (SELECT count(*) FROM public.cards) <> 1 THEN RAISE EXCEPTION 'RLS exposed another owner'; END IF;
  result := public.launch_fixed_expense('aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-12-05');
  IF result <> 'launched' THEN RAISE EXCEPTION 'Launch failed'; END IF;
  IF (SELECT count(*) FROM public.transactions) <> 2 THEN RAISE EXCEPTION 'Expected exactly one new charge'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE fixed_expense_id='aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa' AND invoice_key='2027-01' AND invoice_payment_id IS NULL AND transaction_id IS NOT NULL) THEN RAISE EXCEPTION 'Wrong invoice, missing charge, or marked paid'; END IF;
  result := public.launch_fixed_expense('aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-12-05');
  IF result <> 'already' OR (SELECT count(*) FROM public.transactions) <> 2 THEN RAISE EXCEPTION 'Duplicate launch'; END IF;
  PERFORM public.launch_fixed_expense('aaaaaaa2-aaaa-aaaa-aaaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-12-05');
  IF (SELECT count(*) FROM public.transactions) <> 2 THEN RAISE EXCEPTION 'Existing charge duplicated'; END IF;
  IF (SELECT created_transaction FROM public.fixed_expense_payments WHERE fixed_expense_id='aaaaaaa2-aaaa-aaaa-aaaa-aaaaaaaaaaaa') THEN RAISE EXCEPTION 'Existing charge not reconciled'; END IF;
  PERFORM public.launch_fixed_expense('aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2027-01-05');
  IF NOT EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE period_key='2027-01' AND invoice_key='2027-02') THEN RAISE EXCEPTION 'Recurrence crossed months'; END IF;
  INSERT INTO public.card_invoice_payments(user_id,card_id,invoice_key) VALUES('11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2027-01');
  IF (SELECT count(*) FROM public.fixed_expense_payments WHERE invoice_payment_id IS NOT NULL) <> 2 THEN RAISE EXCEPTION 'Settlement failed or settled future/manual occurrence'; END IF;
  DELETE FROM public.card_invoice_payments WHERE invoice_key='2027-01';
  IF EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE invoice_payment_id IS NOT NULL) THEN RAISE EXCEPTION 'Undo failed'; END IF;
  IF (SELECT count(*) FROM public.fixed_expense_payments WHERE card_id IS NULL) <> 1 THEN RAISE EXCEPTION 'Manual payment changed'; END IF;
  IF EXISTS(SELECT 1 FROM public.transactions WHERE invoice_payment_id IS NOT NULL) THEN RAISE EXCEPTION 'Charge was mistaken for invoice payment'; END IF;
  BEGIN
    PERFORM public.launch_fixed_expense('aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','2026-12-05');
    RAISE EXCEPTION 'Foreign card accepted';
  EXCEPTION WHEN OTHERS THEN IF SQLERRM <> 'Cartão não encontrado' THEN RAISE; END IF; END;
  BEGIN
    PERFORM public.launch_fixed_expense('bbbbbbb1-bbbb-bbbb-bbbb-bbbbbbbbbbbb','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-12-05');
    RAISE EXCEPTION 'Foreign fixed expense accepted';
  EXCEPTION WHEN OTHERS THEN IF SQLERRM <> 'Gasto fixo não encontrado' THEN RAISE; END IF; END;
  BEGIN
    PERFORM public.launch_fixed_expense('aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2026-12-06');
    RAISE EXCEPTION 'Invalid occurrence accepted';
  EXCEPTION WHEN OTHERS THEN IF SQLERRM <> 'Ocorrência inválida' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
CREATE FUNCTION public.reject_fixed_fixture() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'Synthetic write failure'; END $$;
CREATE TRIGGER reject_fixed_fixture BEFORE INSERT ON public.fixed_expense_payments FOR EACH ROW EXECUTE FUNCTION public.reject_fixed_fixture();
SET ROLE authenticated;
DO $$
DECLARE before_count integer;
BEGIN
  SELECT count(*) INTO before_count FROM public.transactions;
  BEGIN
    PERFORM public.launch_fixed_expense('aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','2027-02-05');
    RAISE EXCEPTION 'Failure not exercised';
  EXCEPTION WHEN OTHERS THEN IF SQLERRM <> 'Synthetic write failure' THEN RAISE; END IF; END;
  IF (SELECT count(*) FROM public.transactions) <> before_count THEN RAISE EXCEPTION 'Failure left orphan charge'; END IF;
END $$;
RESET ROLE;
SELECT 'PASS: launch, MELI+, reconciliation, idempotency, recurrence, settlement/undo, RLS and atomic rollback' AS result;
