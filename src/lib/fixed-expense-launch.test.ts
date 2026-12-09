import { describe, expect, it } from "vitest";
import type { Tables } from "@/integrations/supabase/types";
import type { FixedExpense, FixedPayment } from "./fixed-expenses";
import { fixedLaunchCards, planFixedExpenseLaunch } from "./fixed-expense-launch";

const card = (id: string, name: string, extra: Partial<Tables<"cards">> = {}): Tables<"cards"> => ({
  id, user_id: "user-a", name, brand: null, color: "#000000", limit_total: 1000,
  closing_day: 3, due_day: 10, invoice_alerts_enabled: true,
  created_at: "2026-01-01", updated_at: "2026-01-01", ...extra,
});
const nubank = card("card-nubank", "Nubank");
const meli = card("card-meli", "MELI+", { closing_day: 25, due_day: 5 });
const inter = card("card-inter", "Inter");
const fixed = (extra: Partial<FixedExpense> = {}): FixedExpense => ({
  id: "fixed-internet", user_id: "user-a", name: "Internet", amount: 100, is_estimate: false,
  category_id: "category-internet", frequency: "monthly", interval_months: 1, due_day: 5,
  start_date: "2026-01-01", payment_method: "credit", note: "Plano mensal", active: true,
  source_signature: null, created_at: "2026-01-01", updated_at: "2026-01-01", ...extra,
});
const charge = (extra: Partial<Tables<"transactions">> = {}): Tables<"transactions"> => ({
  id: "charge-a", user_id: "user-a", type: "expense", amount: 100, date: "2026-12-04",
  category_id: "category-internet", card_id: nubank.id, payment_method: "credito",
  description: "Internet", note: null, invoice_payment_id: null, receipt_path: null,
  receipt_mime: null, created_at: "2026-12-04", updated_at: "2026-12-04", ...extra,
});
const payment = (extra: Partial<FixedPayment> = {}): FixedPayment => ({
  id: "payment-a", user_id: "user-a", fixed_expense_id: fixed().id, period_key: "2026-12",
  due_date: "2026-12-05", amount: 100, transaction_id: "charge-a", card_id: nubank.id,
  invoice_key: "2026-12", invoice_payment_id: null, created_transaction: false,
  paid_at: "2026-12-02", created_at: "2026-12-02", ...extra,
});
const plan = (selected = nubank, transactions: Tables<"transactions">[] = [], payments: FixedPayment[] = [], date = "2026-12-05", expense = fixed()) =>
  planFixedExpenseLaunch({ fixed: expense, card: selected, dueDate: date, transactions, payments });

describe("lançamento de gasto fixo no cartão", () => {
  it("lista todos os cartões do usuário, inclusive MELI+, sem depender de cobranças existentes", () => {
    expect(fixedLaunchCards([nubank, meli, inter, card("other", "Alheio", { user_id: "user-b" })], "user-a").map((item) => item.name))
      .toEqual(["Inter", "MELI+", "Nubank"]);
  });

  it("MELI+ usa seu próprio fechamento e vencimento para escolher o mês", () => {
    const result = plan(meli);
    expect(result.invoiceKey).toBe("2027-01");
    expect(result.charge).toMatchObject({ card_id: meli.id, date: "2026-12-05", invoice_payment_id: null });
  });

  it("reutiliza uma cobrança correspondente já existente na fatura", () => {
    const existing = charge({ amount: 109.9 });
    const result = plan(nubank, [existing]);
    expect(result).toMatchObject({ invoiceKey: "2027-01", amount: 109.9, charge: null });
    expect(result.transaction?.id).toBe(existing.id);
  });

  it("cria somente a cobrança planejada quando a fatura ainda não a possui", () => {
    const transactions: Tables<"transactions">[] = [];
    const before = JSON.stringify(transactions);
    const result = plan(nubank, transactions);
    expect(result.charge).toMatchObject({
      user_id: "user-a", type: "expense", amount: 100, date: "2026-12-05",
      card_id: nubank.id, category_id: "category-internet", description: "Internet",
      payment_method: "credito", invoice_payment_id: null,
    });
    expect(JSON.stringify(transactions)).toBe(before);
  });

  it("não reutiliza cobrança de outro cartão, outra fatura ou pagamento de fatura", () => {
    const otherCard = charge({ card_id: meli.id });
    const otherInvoice = charge({ date: "2026-12-02" });
    const invoicePayment = charge({ invoice_payment_id: "invoice-payment" });
    for (const candidate of [otherCard, otherInvoice, invoicePayment]) {
      const result = plan(nubank, [candidate]);
      expect(result.transaction).toBeNull();
      expect(result.charge?.card_id).toBe(nubank.id);
    }
  });

  it("toque repetido encontra o registro da ocorrência e não planeja outra cobrança", () => {
    const result = plan(nubank, [], [payment()]);
    expect(result.existingPayment?.id).toBe("payment-a");
    expect(result.transaction).toBeNull();
    expect(result.charge).toBeNull();
  });

  it("recorrências de meses diferentes permanecem independentes", () => {
    const november = plan(nubank, [], [payment({ period_key: "2026-11", due_date: "2026-11-05" })], "2026-11-05");
    const december = plan(nubank, [], [payment({ period_key: "2026-11", due_date: "2026-11-05" })], "2026-12-05");
    expect(november.existingPayment).not.toBeNull();
    expect(december.existingPayment).toBeNull();
    expect(december.charge).not.toBeNull();
  });

  it("uma cobrança já vinculada a outro vencimento não é reutilizada", () => {
    const linkedElsewhere = payment({ id: "payment-other", fixed_expense_id: "fixed-other", transaction_id: "charge-a" });
    const result = plan(nubank, [charge()], [linkedElsewhere]);
    expect(result.transaction).toBeNull();
    expect(result.charge).not.toBeNull();
  });

  it("impede cruzamento de usuários e uso indevido para pagamento manual", () => {
    expect(() => plan(card("foreign", "MELI+", { user_id: "user-b" }))).toThrow("não pertence");
    expect(() => plan(nubank, [], [], "2026-12-05", fixed({ payment_method: "pix" }))).toThrow("não usa cartão");
  });
});
