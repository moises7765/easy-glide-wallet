<!-- LOVABLE:BEGIN -->
> [!IMPORTANT]
> This project is connected to [Lovable](https://lovable.dev). Avoid rewriting
> published git history — force pushing, or rebasing/amending/squashing commits
> that are already pushed — as it rewrites history on Lovable's side and the
> user will likely lose their project history.
>
> Commits you push to the connected branch sync back to Lovable and show up in
> the editor, so keep the branch in a working state.
<!-- LOVABLE:END -->

- Home "Saldo do mês" and the flow chart are cash flow (all expenses, including invoice payments); consumption metrics (category spending, savings rate) use `isConsumptionExpense` in `src/lib/savings.ts`, which excludes `invoice_payment_id` rows — card purchases already count when made, so this avoids double counting.
- Bottom sheets use vaul with `repositionInputs` off; `DrawerContent` anchors them to `window.visualViewport` via `--drawer-keyboard`/`--drawer-viewport` (the `drawer-viewport-anchor` utility) — vaul's iOS keyboard heuristic left stale inline heights/offsets. Focus fields with `focus({ preventScroll: true })`, never `autoFocus`, inside drawers, so iOS does not scroll the page while the sheet animates in.
- Do not add the `@streamdown/mermaid` plugin to the chat renderer: its graphlib chunk crashes Safari at load and blanks the app.
- Fixed expenses are planning commitments, not transactions; share the pure fixed-expenses module between their page and Fluxo IA, and record payments separately or link existing transactions to avoid duplicate cash/consumption effects.
- Installment settlement is the union of the manual paid prefix and matching card/invoice due-month payments; database triggers persist the effective installments_paid total, while all scheduled-line consumers pass invoice payments to finance helpers so out-of-order payments and undo never settle the wrong or future installments.

- Explicit fixed-expense card launches use the authenticated SECURITY INVOKER `launch_fixed_expense` RPC; it locks the commitment and atomically reconciles/creates the charge plus occurrence link, preventing duplicate or incomplete writes. Invoice cycles derive from the occurrence date, never from a user-selected invoice.
