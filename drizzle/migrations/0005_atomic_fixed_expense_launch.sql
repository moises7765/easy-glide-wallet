CREATE OR REPLACE FUNCTION public.fixed_charge_invoice_key(p_closing integer, p_due integer, p_date date)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT to_char(date_trunc('month', p_date) + make_interval(months =>
    CASE WHEN extract(day FROM p_date) > p_closing THEN 1 ELSE 0 END +
    CASE WHEN p_closing >= p_due THEN 1 ELSE 0 END), 'YYYY-MM');
$$;
REVOKE ALL ON FUNCTION public.fixed_charge_invoice_key(integer,integer,date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fixed_charge_invoice_key(integer,integer,date) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.launch_fixed_expense(p_fixed_expense_id uuid, p_card_id uuid, p_due_date date)
RETURNS text LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE
  v_user uuid := auth.uid();
  f public.fixed_expenses%ROWTYPE;
  c public.cards%ROWTYPE;
  t public.transactions%ROWTYPE;
  v_period text;
  v_invoice text;
  v_created boolean := false;
  v_anchor date;
  v_months integer;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Sessão expirada'; END IF;
  SELECT * INTO f FROM public.fixed_expenses WHERE id=p_fixed_expense_id AND user_id=v_user FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Gasto fixo não encontrado'; END IF;
  IF NOT f.active OR coalesce(f.payment_method,'') !~ 'credit' OR f.amount <= 0 THEN
    RAISE EXCEPTION 'Gasto fixo indisponível para lançamento no cartão';
  END IF;
  SELECT * INTO c FROM public.cards WHERE id=p_card_id AND user_id=v_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cartão não encontrado'; END IF;
  IF p_due_date IS NULL OR p_due_date < f.start_date THEN RAISE EXCEPTION 'Ocorrência inválida'; END IF;
  v_months := (extract(year FROM p_due_date)::integer-extract(year FROM f.start_date)::integer)*12
    + extract(month FROM p_due_date)::integer-extract(month FROM f.start_date)::integer;
  IF f.frequency='weekly' THEN
    IF (p_due_date-f.start_date)%7 <> 0 THEN RAISE EXCEPTION 'Ocorrência semanal inválida'; END IF;
    v_period := 'W'||to_char(p_due_date-(extract(isodow FROM p_due_date)::integer-1),'YYYY-MM-DD');
  ELSE
    v_anchor := date_trunc('month',p_due_date)::date +
      (least(CASE WHEN f.frequency='yearly' THEN extract(day FROM f.start_date)::integer ELSE f.due_day END,
             extract(day FROM (date_trunc('month',p_due_date)+interval '1 month - 1 day'))::integer)-1);
    IF p_due_date <> v_anchor OR (f.frequency='yearly' AND v_months%12 <> 0)
       OR (f.frequency='custom' AND v_months%greatest(1,f.interval_months) <> 0) THEN
      RAISE EXCEPTION 'Ocorrência inválida';
    END IF;
    v_period := to_char(p_due_date,'YYYY-MM');
  END IF;
  IF EXISTS(SELECT 1 FROM public.fixed_expense_payments WHERE user_id=v_user AND fixed_expense_id=f.id AND period_key=v_period) THEN
    RETURN 'already';
  END IF;
  v_invoice := public.fixed_charge_invoice_key(c.closing_day,c.due_day,p_due_date);
  -- Same owner/card/cycle, near this occurrence, amount and meaningful name.
  SELECT tx.* INTO t FROM public.transactions tx
  WHERE tx.user_id=v_user AND tx.card_id=c.id AND tx.type='expense' AND tx.invoice_payment_id IS NULL
    AND public.fixed_charge_invoice_key(c.closing_day,c.due_day,tx.date)=v_invoice
    AND tx.date BETWEEN p_due_date-(CASE WHEN f.frequency='weekly' THEN 3 ELSE 12 END)
                    AND p_due_date+(CASE WHEN f.frequency='weekly' THEN 3 ELSE 7 END)
    AND abs(tx.amount-f.amount)<=CASE WHEN f.is_estimate THEN greatest(5,f.amount*0.4) ELSE greatest(2,f.amount*0.1) END
    AND EXISTS (
      SELECT 1 FROM regexp_split_to_table(lower(translate(f.name,'áàâãäéèêëíìîïóòôõöúùûüç','aaaaaeeeeiiiiooooouuuuc')),'[^a-z0-9]+') word
      WHERE length(word)>=3 AND word !~ '^[0-9]+$'
        AND word NOT IN ('conta','contas','pagamento','pagto','pgto','mensal','mensalidade','fatura','boleto','debito','pix','compra','para','com','dos','das')
        AND word=ANY(regexp_split_to_array(lower(translate(coalesce(tx.description,''),'áàâãäéèêëíìîïóòôõöúùûüç','aaaaaeeeeiiiiooooouuuuc')),'[^a-z0-9]+'))
    )
    AND NOT EXISTS(SELECT 1 FROM public.fixed_expense_payments fp WHERE fp.user_id=v_user AND fp.transaction_id=tx.id)
  ORDER BY abs(tx.date-p_due_date),tx.id LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN
    INSERT INTO public.transactions(user_id,type,amount,date,category_id,card_id,payment_method,description,note,invoice_payment_id)
    VALUES(v_user,'expense',f.amount,p_due_date,f.category_id,c.id,'credito',f.name,f.note,NULL)
    RETURNING * INTO t;
    v_created := true;
  END IF;
  INSERT INTO public.fixed_expense_payments(user_id,fixed_expense_id,period_key,due_date,amount,transaction_id,card_id,invoice_key,created_transaction)
  VALUES(v_user,f.id,v_period,p_due_date,t.amount,t.id,c.id,v_invoice,v_created);
  RETURN 'launched';
END;
$$;
REVOKE ALL ON FUNCTION public.launch_fixed_expense(uuid,uuid,date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.launch_fixed_expense(uuid,uuid,date) TO authenticated;