ALTER TABLE public.fixed_expense_payments ADD COLUMN card_id uuid REFERENCES public.cards(id) ON DELETE CASCADE;
ALTER TABLE public.fixed_expense_payments ADD COLUMN invoice_key text;
ALTER TABLE public.fixed_expense_payments ADD COLUMN invoice_payment_id uuid REFERENCES public.card_invoice_payments(id) ON DELETE SET NULL;
COMMENT ON COLUMN public.fixed_expense_payments.card_id IS 'Card whose invoice contains this fixed-expense occurrence; null for manual settlement.';
COMMENT ON COLUMN public.fixed_expense_payments.invoice_key IS 'Invoice due-month key (YYYY-MM), paired with card_id and fixed_expense_id/period_key.';
COMMENT ON COLUMN public.fixed_expense_payments.invoice_payment_id IS 'Set while the linked invoice is paid; cleared on undo. Never creates another expense transaction.';
ALTER TABLE public.fixed_expense_payments ADD CONSTRAINT fixed_expense_invoice_pair CHECK ((card_id IS NULL) = (invoice_key IS NULL));
ALTER TABLE public.fixed_expense_payments ADD CONSTRAINT fixed_expense_invoice_key_format CHECK (invoice_key IS NULL OR invoice_key ~ '^[0-9]{4}-[0-9]{2}$');
CREATE INDEX fixed_expense_payments_invoice_idx ON public.fixed_expense_payments (user_id, card_id, invoice_key) WHERE card_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.sync_fixed_expense_invoice_link() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
BEGIN
  IF NEW.card_id IS NULL THEN
    NEW.invoice_key := NULL;
    NEW.invoice_payment_id := NULL;
    RETURN NEW;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.cards c WHERE c.id = NEW.card_id AND c.user_id = NEW.user_id) THEN
    RAISE EXCEPTION 'O cartão não pertence ao usuário do gasto fixo';
  END IF;
  IF NEW.transaction_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.transactions t
    WHERE t.id = NEW.transaction_id AND t.user_id = NEW.user_id AND t.card_id = NEW.card_id
  ) THEN
    RAISE EXCEPTION 'O lançamento não pertence ao mesmo usuário e cartão';
  END IF;
  SELECT ip.id INTO NEW.invoice_payment_id
  FROM public.card_invoice_payments ip
  WHERE ip.user_id = NEW.user_id AND ip.card_id = NEW.card_id AND ip.invoice_key = NEW.invoice_key;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.sync_fixed_expense_invoice_link() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sync_fixed_expense_invoice_link() TO authenticated, service_role;
CREATE TRIGGER fixed_expense_invoice_link_before_write
BEFORE INSERT OR UPDATE ON public.fixed_expense_payments
FOR EACH ROW EXECUTE FUNCTION public.sync_fixed_expense_invoice_link();

CREATE OR REPLACE FUNCTION public.sync_invoice_fixed_expenses() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    UPDATE public.fixed_expense_payments SET invoice_payment_id = NULL
    WHERE invoice_payment_id = OLD.id;
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    UPDATE public.fixed_expense_payments SET invoice_payment_id = NEW.id
    WHERE user_id = NEW.user_id AND card_id = NEW.card_id AND invoice_key = NEW.invoice_key;
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.sync_invoice_fixed_expenses() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sync_invoice_fixed_expenses() TO authenticated, service_role;
CREATE TRIGGER invoice_fixed_expenses_after_write
AFTER INSERT OR UPDATE OR DELETE ON public.card_invoice_payments
FOR EACH ROW EXECUTE FUNCTION public.sync_invoice_fixed_expenses();

DROP POLICY "own fixed expense payments" ON public.fixed_expense_payments;
CREATE POLICY "own fixed expense payments" ON public.fixed_expense_payments FOR ALL TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (
    auth.uid() = user_id
    AND EXISTS (SELECT 1 FROM public.fixed_expenses f WHERE f.id = fixed_expense_id AND f.user_id = auth.uid())
    AND (transaction_id IS NULL OR EXISTS (SELECT 1 FROM public.transactions t WHERE t.id = transaction_id AND t.user_id = auth.uid()))
    AND (card_id IS NULL OR EXISTS (SELECT 1 FROM public.cards c WHERE c.id = card_id AND c.user_id = auth.uid()))
    AND (invoice_payment_id IS NULL OR EXISTS (
      SELECT 1 FROM public.card_invoice_payments ip
      WHERE ip.id = invoice_payment_id AND ip.user_id = auth.uid() AND ip.card_id = card_id AND ip.invoice_key = invoice_key
    ))
  );