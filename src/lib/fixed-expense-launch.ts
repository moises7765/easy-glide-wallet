import type { Tables, TablesInsert } from "@/integrations/supabase/types";
import { invoiceKeyForDate, num, parseDate, toISODate } from "@/lib/finance";
import { isCreditFixed, matchTransaction, periodKey, type FixedExpense, type FixedPayment } from "@/lib/fixed-expenses";

/** Todos os cartões do proprietário: a tabela não possui cartões arquivados/inativos. */
export function fixedLaunchCards(cards: Tables<"cards">[], userId: string) {
  return cards
    .filter((card) => card.user_id === userId)
    .sort((a, b) => a.name.localeCompare(b.name, "pt-BR"));
}

export type FixedLaunchPlan = {
  invoiceKey: string;
  periodKey: string;
  amount: number;
  existingPayment: FixedPayment | null;
  transaction: ReturnType<typeof matchTransaction>;
  charge: TablesInsert<"transactions"> | null;
};

/**
 * Planeja o lançamento explícito de uma ocorrência no cartão, sem alterar dados.
 * A fatura é derivada da data da ocorrência e do ciclo real do cartão.
 */
export function planFixedExpenseLaunch({
  fixed,
  card,
  dueDate,
  transactions,
  payments,
}: {
  fixed: FixedExpense;
  card: Tables<"cards">;
  dueDate: string;
  transactions: Tables<"transactions">[];
  payments: FixedPayment[];
}): FixedLaunchPlan {
  if (fixed.user_id !== card.user_id) throw new Error("O cartão não pertence ao proprietário do gasto fixo");
  if (!isCreditFixed(fixed)) throw new Error("Este gasto fixo não usa cartão de crédito");
  if (toISODate(parseDate(dueDate)) !== dueDate) throw new Error("Data da ocorrência inválida");
  if (!(num(fixed.amount) > 0)) throw new Error("Valor do gasto fixo inválido");

  const occurrencePeriod = periodKey(fixed, parseDate(dueDate));
  const invoiceKey = invoiceKeyForDate(card, dueDate);
  const existingPayment = payments.find((payment) =>
    payment.user_id === fixed.user_id &&
    payment.fixed_expense_id === fixed.id &&
    payment.period_key === occurrencePeriod,
  ) ?? null;
  if (existingPayment) {
    return { invoiceKey, periodKey: occurrencePeriod, amount: num(existingPayment.amount), existingPayment, transaction: null, charge: null };
  }

  const linkedTransactionIds = new Set(
    payments
      .filter((payment) => payment.user_id === fixed.user_id)
      .map((payment) => payment.transaction_id)
      .filter((id): id is string => Boolean(id)),
  );
  const invoiceTransactions = transactions.filter((transaction) =>
    transaction.user_id === fixed.user_id &&
    transaction.card_id === card.id &&
    transaction.type === "expense" &&
    !transaction.invoice_payment_id &&
    invoiceKeyForDate(card, transaction.date) === invoiceKey,
  );
  const transaction = matchTransaction(fixed, parseDate(dueDate), invoiceTransactions, linkedTransactionIds);
  const amount = transaction ? num(transaction.amount) : num(fixed.amount);
  const charge: TablesInsert<"transactions"> | null = transaction ? null : {
    user_id: fixed.user_id,
    type: "expense",
    amount,
    date: dueDate,
    category_id: fixed.category_id,
    card_id: card.id,
    payment_method: "credito",
    description: fixed.name,
    note: fixed.note,
    invoice_payment_id: null,
  };

  return { invoiceKey, periodKey: occurrencePeriod, amount, existingPayment: null, transaction, charge };
}
