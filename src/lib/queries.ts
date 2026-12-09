import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useState } from "react";
import { toast } from "sonner";

import { supabase } from "@/integrations/supabase/client";
import type { Tables, TablesInsert, TablesUpdate } from "@/integrations/supabase/types";
import { planFixedExpenseLaunch } from "@/lib/fixed-expense-launch";

type TableName =
  | "transactions"
  | "categories"
  | "cards"
  | "installment_purchases"
  | "assets"
  | "goals"
  | "budgets"
  | "card_invoice_payments"
  | "net_worth_snapshots"
  | "fixed_expenses"
  | "fixed_expense_payments"
  | "recurrence_dismissals";

const ORDER: Record<TableName, { column: string; ascending: boolean }> = {
  transactions: { column: "date", ascending: false },
  categories: { column: "name", ascending: true },
  cards: { column: "created_at", ascending: true },
  installment_purchases: { column: "first_due_date", ascending: false },
  assets: { column: "value", ascending: false },
  goals: { column: "created_at", ascending: true },
  budgets: { column: "created_at", ascending: true },
  card_invoice_payments: { column: "due_date", ascending: true },
  net_worth_snapshots: { column: "date", ascending: true },
  fixed_expenses: { column: "name", ascending: true },
  fixed_expense_payments: { column: "due_date", ascending: true },
  recurrence_dismissals: { column: "created_at", ascending: true },
};

export function useUser() {
  const [userId, setUserId] = useState<string | null>(null);
  const [email, setEmail] = useState<string | null>(null);
  useEffect(() => {
    supabase.auth.getUser().then(({ data }) => {
      setUserId(data.user?.id ?? null);
      setEmail(data.user?.email ?? null);
    });
  }, []);
  return { userId, email };
}

/** True once a Supabase session is confirmed, so queries never fire unauthenticated. */
export function useSessionReady() {
  const [ready, setReady] = useState(false);
  useEffect(() => {
    let active = true;
    supabase.auth.getSession().then(({ data }) => {
      if (active) setReady(Boolean(data.session));
    });
    const { data: sub } = supabase.auth.onAuthStateChange((_event, session) => {
      if (active) setReady(Boolean(session));
    });
    return () => {
      active = false;
      sub.subscription.unsubscribe();
    };
  }, []);
  return ready;
}

export function useRows<T extends TableName>(table: T) {
  const ready = useSessionReady();
  return useQuery({
    queryKey: [table],
    enabled: ready,
    queryFn: async () => {
      const order = ORDER[table];
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Sessão expirada");
      const rows: Tables<T>[] = [];
      for (let offset = 0; ; offset += 500) {
        const { data, error } = await supabase.from(table).select("*")
          .filter("user_id", "eq", auth.user.id)
          .order(order.column, { ascending: order.ascending }).order("id")
          .range(offset, offset + 499);
        if (error) throw error;
        const page = (data ?? []) as Tables<T>[];
        rows.push(...page);
        if (page.length < 500) return rows;
      }
    },
  });
}

export function useEmergencyFund() {
  const ready = useSessionReady();
  return useQuery({
    queryKey: ["emergency_fund"],
    enabled: ready,
    queryFn: async () => {
      const { data, error } = await supabase.from("emergency_fund").select("*").maybeSingle();
      if (error) throw error;
      return data;
    },
  });
}

export function useProfile() {
  const ready = useSessionReady();
  return useQuery({
    queryKey: ["profiles"],
    enabled: ready,
    queryFn: async () => {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) return null;
      const { data, error } = await supabase
        .from("profiles")
        .select("*")
        .eq("id", auth.user.id)
        .maybeSingle();
      if (error) throw error;
      return data;
    },
  });
}

function invalidate(qc: ReturnType<typeof useQueryClient>, table: string) {
  qc.invalidateQueries({ queryKey: [table] });
  qc.invalidateQueries({ queryKey: ["emergency_fund"] });
  if (table !== "net_worth_snapshots") qc.invalidateQueries({ queryKey: ["net_worth_snapshots"] });
}

type LooseQuery = {
  update: (values: unknown) => {
    eq: (column: string, value: string) => PromiseLike<{ error: { message: string } | null }>;
  };
  delete: () => {
    eq: (column: string, value: string) => PromiseLike<{ error: { message: string } | null }>;
  };
};

const loose = (table: TableName) => supabase.from(table) as unknown as LooseQuery;

export function useCreate<T extends TableName>(table: T, label = "Salvo") {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (values: Omit<TablesInsert<T>, "user_id">) => {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Sessão expirada");
      const { error } = await supabase
        .from(table)
        .insert({ ...values, user_id: auth.user.id } as never);
      if (error) throw error;
    },
    onSuccess: () => {
      invalidate(qc, table);
      toast.success(label);
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

export function useUpdate<T extends TableName>(table: T, label = "Atualizado") {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async ({ id, values }: { id: string; values: TablesUpdate<T> }) => {
      const { error } = await loose(table).update(values).eq("id", id);
      if (error) throw error;
    },
    onSuccess: () => {
      invalidate(qc, table);
      toast.success(label);
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

export function useRemove<T extends TableName>(table: T, label = "Excluído") {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (id: string) => {
      const { error } = await loose(table).delete().eq("id", id);
      if (error) throw error;
    },
    onSuccess: () => {
      invalidate(qc, table);
      toast.success(label);
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

export function useSaveFund() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (values: {
      current_amount: number;
      target_amount: number;
      months_target: number;
      monthly_expense: number;
    }) => {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Sessão expirada");
      const { error } = await supabase
        .from("emergency_fund")
        .upsert({ ...values, user_id: auth.user.id }, { onConflict: "user_id" });
      if (error) throw error;
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["emergency_fund"] });
      toast.success("Reserva atualizada");
    },
    onError: (e: Error) => toast.error(e.message),
  });
}
/** Bulk insert of imported statement transactions. */
export function useImportTransactions() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (rows: Omit<TablesInsert<"transactions">, "user_id">[]) => {
      if (rows.length === 0) return 0;
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Sessão expirada");
      const payload = rows.map((r) => ({ ...r, user_id: auth.user!.id }));
      for (let i = 0; i < payload.length; i += 200) {
        const { error } = await supabase.from("transactions").insert(payload.slice(i, i + 200) as never);
        if (error) throw error;
      }
      return rows.length;
    },
    onSuccess: (count) => {
      invalidate(qc, "transactions");
      qc.invalidateQueries();
      toast.success(`${count} lançamento(s) importado(s)`);
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

/** Marca a fatura como paga e cria o lançamento de despesa vinculado (idempotente). */
export function usePayInvoice() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (input: {
      card_id: string;
      card_name: string;
      invoice_key: string;
      invoice_label: string;
      due_date: string;
      amount: number;
    }) => {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Sessão expirada");
      const userId = auth.user.id;

      const { data: payment, error: payErr } = await supabase
        .from("card_invoice_payments")
        .upsert(
          {
            user_id: userId,
            card_id: input.card_id,
            invoice_key: input.invoice_key,
            due_date: input.due_date,
            amount: input.amount,
          },
          { onConflict: "card_id,invoice_key" },
        )
        .select("id, paid_at")
        .single();
      if (payErr) throw payErr;

      const { data: existing } = await supabase
        .from("transactions")
        .select("id")
        .eq("invoice_payment_id", payment.id)
        .maybeSingle();
      if (existing) return;

      const { data: categories } = await supabase
        .from("categories")
        .select("id, name, kind")
        .eq("kind", "expense");
      const category = (categories ?? []).find((c) =>
        /fatura|cart[ãa]o/i.test(c.name ?? ""),
      );

      const paidDate = (payment.paid_at ?? new Date().toISOString()).slice(0, 10);
      const { error: txErr } = await supabase.from("transactions").insert({
        user_id: userId,
        type: "expense",
        amount: input.amount,
        date: paidDate,
        card_id: input.card_id,
        category_id: category?.id ?? null,
        payment_method: "transfer",
        description: `Pagamento da fatura ${input.card_name} — ${input.invoice_label}`,
        invoice_payment_id: payment.id,
      } as never);
      if (txErr && txErr.code !== "23505") throw txErr;
    },
    onSuccess: () => {
      qc.invalidateQueries();
      toast.success("Fatura marcada como paga");
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

/** Desfaz o pagamento; o lançamento vinculado sai junto via ON DELETE CASCADE. */
export function useUnpayInvoice() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (paymentId: string) => {
      const { error } = await supabase.from("card_invoice_payments").delete().eq("id", paymentId);
      if (error) throw error;
    },
    onSuccess: () => {
      qc.invalidateQueries();
      toast.success("Pagamento desfeito");
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

/* ---------------------------------------------------------------------------
 * Gastos fixos: pagamento por período (idempotente) e sugestões ignoradas.
 * ------------------------------------------------------------------------- */

export type PayFixedInput = {
  fixedExpenseId: string;
  periodKey: string;
  dueDate: string;
  amount: number;
  /** Pagamentos de gastos fixos nunca criam despesas; podem vincular uma já existente. */
  mode: "status" | "link";
  transactionId?: string | null;
  /** Present only when this occurrence was charged to a specific card invoice. */
  cardId?: string | null;
  invoiceKey?: string | null;
};

export function usePayFixedExpense() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (input: PayFixedInput) => {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Sessão expirada");
      const userId = auth.user.id;
      if (!Number.isFinite(input.amount) || input.amount <= 0) throw new Error("Informe um valor pago válido");
      if (input.mode === "link" && !input.transactionId) throw new Error("Escolha o lançamento existente");
      // Idempotente: um pagamento por gasto fixo e período.
      const { data: existing, error: findErr } = await supabase
        .from("fixed_expense_payments")
        .select("id")
        .eq("fixed_expense_id", input.fixedExpenseId)
        .eq("period_key", input.periodKey)
        .maybeSingle();
      if (findErr) throw findErr;
      if (existing) return "already" as const;

      const transactionId = input.mode === "link" ? input.transactionId ?? null : null;
      const { error } = await supabase.from("fixed_expense_payments").insert({
        user_id: userId,
        fixed_expense_id: input.fixedExpenseId,
        period_key: input.periodKey,
        due_date: input.dueDate,
        amount: input.amount,
        transaction_id: transactionId,
        card_id: input.cardId ?? null,
        invoice_key: input.invoiceKey ?? null,
        created_transaction: false,
      });
      if (error) {
        if (error.code === "23505") {
          const { data: repeated } = await supabase.from("fixed_expense_payments").select("id").eq("fixed_expense_id", input.fixedExpenseId).eq("period_key", input.periodKey).maybeSingle();
          if (repeated) return "already" as const;
          throw new Error("Este lançamento já está vinculado a outro pagamento");
        }
        throw error;
      }
      return input.cardId ? "linked" as const : "paid" as const;
    },
    onSuccess: (result) => {
      qc.invalidateQueries({ queryKey: ["fixed_expense_payments"] });
      toast.success(result === "already" ? "Este vencimento já estava registrado" : result === "linked" ? "Vinculado à fatura" : "Marcado como pago");
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

export type LaunchFixedInput = {
  fixedExpenseId: string;
  dueDate: string;
  cardId: string;
};

/** Lança uma ocorrência no cartão somente por ação explícita, reconciliando cobranças existentes. */
export function useLaunchFixedExpense() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (input: LaunchFixedInput) => {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Sessão expirada");
      const userId = auth.user.id;

      const { data: fixed, error: fixedError } = await supabase
        .from("fixed_expenses")
        .select("*")
        .eq("id", input.fixedExpenseId)
        .eq("user_id", userId)
        .single();
      if (fixedError) throw fixedError;
      const { data: card, error: cardError } = await supabase
        .from("cards")
        .select("*")
        .eq("id", input.cardId)
        .eq("user_id", userId)
        .single();
      if (cardError) throw cardError;

      const [{ data: paymentRows, error: paymentsError }, { data: transactionRows, error: transactionsError }] = await Promise.all([
        supabase.from("fixed_expense_payments").select("*").eq("user_id", userId),
        supabase.from("transactions").select("*").eq("user_id", userId).eq("card_id", input.cardId).eq("type", "expense").is("invoice_payment_id", null),
      ]);
      if (paymentsError) throw paymentsError;
      if (transactionsError) throw transactionsError;

      const plan = planFixedExpenseLaunch({
        fixed,
        card,
        dueDate: input.dueDate,
        transactions: transactionRows ?? [],
        payments: paymentRows ?? [],
      });
      if (plan.existingPayment) return "already" as const;

      // O vínculo único da ocorrência funciona como trava de idempotência: um
      // segundo toque não cria outra cobrança, mesmo antes da atualização da lista.
      const { data: locked, error: lockError } = await supabase
        .from("fixed_expense_payments")
        .insert({
          user_id: userId,
          fixed_expense_id: fixed.id,
          period_key: plan.periodKey,
          due_date: input.dueDate,
          amount: plan.amount,
          transaction_id: plan.transaction?.id ?? null,
          card_id: card.id,
          invoice_key: plan.invoiceKey,
          created_transaction: false,
        })
        .select("id")
        .single();
      if (lockError) {
        if (lockError.code === "23505") {
          const { data: repeated } = await supabase
            .from("fixed_expense_payments")
            .select("id")
            .eq("fixed_expense_id", fixed.id)
            .eq("period_key", plan.periodKey)
            .maybeSingle();
          if (repeated) return "already" as const;
          throw new Error("Esta cobrança já está vinculada a outro vencimento");
        }
        throw lockError;
      }

      if (plan.charge) {
        let createdTransactionId: string | null = null;
        try {
          const { data: created, error: chargeError } = await supabase
            .from("transactions")
            .insert(plan.charge as never)
            .select("id")
            .single();
          if (chargeError) throw chargeError;
          createdTransactionId = created.id;
          const { error: linkError } = await supabase
            .from("fixed_expense_payments")
            .update({ transaction_id: created.id, created_transaction: true })
            .eq("id", locked.id);
          if (linkError) throw linkError;
        } catch (error) {
          // Compensa uma falha intermediária sem apagar nenhuma cobrança preexistente.
          if (createdTransactionId) await supabase.from("transactions").delete().eq("id", createdTransactionId);
          await supabase.from("fixed_expense_payments").delete().eq("id", locked.id);
          throw error;
        }
      }
      return "launched" as const;
    },
    onSuccess: (result) => {
      qc.invalidateQueries();
      toast.success(result === "already" ? "Este vencimento já estava lançado" : "Lançado na fatura");
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

/** Desfaz só o status de pagamento; todos os lançamentos reais ficam preservados. */
export function useUnpayFixedExpense() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (payment: { id: string; transaction_id: string | null; created_transaction: boolean }) => {
      // Desfaz apenas o status. Lançamentos reais são sempre preservados.
      const { error } = await supabase.from("fixed_expense_payments").delete().eq("id", payment.id);
      if (error) throw error;
      return false;
    },
    onSuccess: (removedTx) => {
      qc.invalidateQueries({ queryKey: ["fixed_expense_payments"] });
      if (removedTx) invalidate(qc, "transactions");
      toast.success("Pagamento desfeito");
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

export function useDismissRecurrence() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (signature: string) => {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Sessão expirada");
      const { error } = await supabase.from("recurrence_dismissals").insert({ user_id: auth.user.id, signature });
      if (error && error.code !== "23505") throw error;
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["recurrence_dismissals"] });
      toast.success("Sugestão ignorada");
    },
    onError: (e: Error) => toast.error(e.message),
  });
}
