import { describe, expect, it } from "vitest";
import type { Tables } from "@/integrations/supabase/types";
import { dueSchedule, isPaid, isSettled, unpaidFixedDues, type FixedExpense, type FixedPayment } from "./fixed-expenses";
import { cashPicture } from "./fluxo-ai-planning";
import type { FluxoAiContext } from "./fluxo-ai";

const today = new Date(2026, 10, 6);
const card: Tables<"cards"> = {
  id: "card-a", user_id: "user-a", name: "Cartão A", brand: null, color: "#000000",
  limit_total: 1000, closing_day: 3, due_day: 10, invoice_alerts_enabled: true,
  created_at: "2026-01-01", updated_at: "2026-01-01",
};
const fixed = (extra: Partial<FixedExpense> = {}): FixedExpense => ({
  id: "fixed-a", user_id: "user-a", name: "Internet", amount: 100, is_estimate: false,
  category_id: null, frequency: "monthly", interval_months: 1, due_day: 5,
  start_date: "2026-01-01", payment_method: "credit", note: null, active: true,
  source_signature: null, created_at: "2026-01-01", updated_at: "2026-01-01", ...extra,
});
const charge = (extra: Partial<Tables<"transactions">> = {}): Tables<"transactions"> => ({
  id: "charge-november", user_id: "user-a", type: "expense", amount: 100,
  date: "2026-11-02", category_id: null, card_id: card.id, payment_method: "credito",
  description: "Internet", note: null, invoice_payment_id: null, receipt_path: null,
  receipt_mime: null, created_at: "2026-11-02", updated_at: "2026-11-02", ...extra,
});
const invoicePayment = (extra: Partial<Tables<"card_invoice_payments">> = {}): Tables<"card_invoice_payments"> => ({
  id: "invoice-payment-a", user_id: "user-a", card_id: card.id, invoice_key: "2026-11",
  due_date: "2026-11-10", amount: 100, paid_at: "2026-11-10T12:00:00Z",
  created_at: "2026-11-10", updated_at: "2026-11-10", ...extra,
});
const fixedPayment = (extra: Partial<FixedPayment> = {}): FixedPayment => ({
  id: "fixed-payment-a", user_id: "user-a", fixed_expense_id: "fixed-a", period_key: "2026-11",
  due_date: "2026-11-05", amount: 100, transaction_id: "charge-november", card_id: card.id,
  invoice_key: "2026-11", invoice_payment_id: null, created_transaction: false,
  paid_at: "2026-11-02", created_at: "2026-11-02", ...extra,
});
const november = (rows: FixedExpense[], payments: FixedPayment[] = [], transactions = [charge()], invoicePayments: Tables<"card_invoice_payments">[] = []) =>
  dueSchedule(rows, payments, transactions, today, new Date(2026, 10, 1), new Date(2026, 10, 30), { cards: [card], invoicePayments });

describe("gastos fixos vinculados à fatura", () => {
  it("cobrança no cartão fica lançada na fatura, não paga", () => {
    const [item] = november([fixed()]);
    expect(item).toMatchObject({ status: "lancada_fatura", cardId: card.id, invoiceKey: "2026-11" });
    expect(isPaid(item!)).toBe(false);
    expect(isSettled(item!)).toBe(true);
  });

  it("quitar a fatura correspondente marca o vencimento como pago", () => {
    expect(november([fixed()], [], [charge()], [invoicePayment()])[0]).toMatchObject({ status: "paga", invoiceKey: "2026-11" });
    expect(november([fixed()], [fixedPayment({ invoice_payment_id: "invoice-payment-a" })], [], [])[0]?.status).toBe("paga");
  });

  it("desfazer a quitação volta a lançado na fatura sem apagar o vínculo", () => {
    const linked = fixedPayment({ invoice_payment_id: null });
    expect(november([fixed()], [linked], [], [])[0]).toMatchObject({ status: "lancada_fatura", cardId: card.id, invoiceKey: "2026-11" });
  });

  it("pagamento manual continua pago e não depende de fatura", () => {
    const manual = fixedPayment({ card_id: null, invoice_key: null, invoice_payment_id: null, transaction_id: null });
    expect(november([fixed({ payment_method: "pix" })], [manual], [], [])[0]?.status).toBe("paga");
  });

  it("recorrências em meses diferentes são independentes", () => {
    const items = dueSchedule([fixed()], [], [charge(), charge({ id: "charge-december", date: "2026-12-02" })], today, new Date(2026, 10, 1), new Date(2026, 11, 31), { cards: [card], invoicePayments: [invoicePayment()] });
    expect(items.map((item) => [item.invoiceKey, item.status])).toEqual([["2026-11", "paga"], ["2026-12", "lancada_fatura"]]);
  });

  it("não cruza usuários, cartões ou períodos", () => {
    expect(november([fixed()], [], [charge()], [invoicePayment({ user_id: "user-b" })])[0]?.status).toBe("lancada_fatura");
    expect(november([fixed()], [], [charge()], [invoicePayment({ card_id: "card-b" })])[0]?.status).toBe("lancada_fatura");
    expect(november([fixed()], [], [charge()], [invoicePayment({ invoice_key: "2026-12" })])[0]?.status).toBe("lancada_fatura");
    expect(november([fixed()], [], [charge({ user_id: "user-b" })])[0]?.status).toBe("vencida");
  });

  it("não subtrai a cobrança fixa e a fatura duas vezes no dinheiro livre", () => {
    const context: FluxoAiContext = {
      transactions: [charge()], categories: [], cards: [card], purchases: [], goals: [],
      assets: [{ id: "cash", user_id: "user-a", name: "Conta", kind: "bank", value: 1000, liquid: true, created_at: "", updated_at: "" }],
      invoicePayments: [], fixedExpenses: [fixed({ start_date: "2026-11-01" })], fixedPayments: [],
    };
    const picture = cashPicture(context, today, new Date(2026, 10, 30));
    expect(picture.obligations.filter((item) => item.label.includes("Internet"))).toHaveLength(0);
    expect(picture.obligations.filter((item) => item.label.includes("Fatura"))).toHaveLength(1);
    expect(unpaidFixedDues(context.fixedExpenses!, [], context.transactions, today, new Date(2026, 10, 30), { cards: [card], invoicePayments: [] })).toHaveLength(0);
  });

  it("a análise é somente leitura e não cria uma segunda transação", () => {
    const transactions = [charge()];
    const before = JSON.stringify(transactions);
    november([fixed(), fixed({ id: "fixed-b" })], [], transactions, [invoicePayment()]);
    expect(JSON.stringify(transactions)).toBe(before);
    expect(transactions).toHaveLength(1);
  });
});
