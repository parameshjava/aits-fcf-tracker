-- =============================================================================
-- 056 — Donations draw down the social contribution reserve.
--
-- 048 recorded what exiting members leave behind for future donations
-- (disposition = 'donate') but never subtracted the donations made from it, so
-- the dashboard reserve tile only ever grew. This migration adds the outflow:
--
--   * Every donation dated STRICTLY AFTER an exit's approval day (IST) draws on
--     the reserve first, oldest exit first, until the reserve hits ₹0. Any
--     excess is paid by the general fund. Strictly-after keeps cohort approval
--     self-consistent: approving a donate exit never re-funds a donation that
--     is already on the books, so the loss pool it validated stays unchanged.
--   * The reserve-funded part of a donation was paid with an exited member's
--     money, so it is EXCLUDED from:
--       - the exit loss pool P (member_exit_basis.total_donations and the
--         staleness gate in fn_approve_member_exits), and
--       - donation eligibility consumption (ledger + summary).
--     Gross donation totals elsewhere (dashboard, corpus) are unchanged —
--     the cash did leave the fund.
--
-- Still derived, no running counter (spec §5): allocation is recomputed from
-- member_exits + transactions on every read, so backdated donations re-flow.
--
-- Pending exits locked before this migration whose total_donations changes
-- will show as stale and need one re-lock. Approved exits keep their snapshot.
--
-- Re-runnable (create-or-replace only; appended columns go last).
-- =============================================================================

begin;

-- -----------------------------------------------------------------------------
-- 1. Tranches: one slice of the reserve per approved donate exit, FIFO-ordered.
--    [range_start, range_end) is the slice's position on the cumulative axis.
-- -----------------------------------------------------------------------------
create or replace view public.social_contribution_reserve_tranches
  with (security_invoker = true) -- base-table RLS applies to callers
as
select
  e.id                                                                as exit_id,
  e.member_id,
  e.refund_amount                                                     as reserved_amount,
  (coalesce(e.reviewed_at, e.created_at) at time zone 'Asia/Kolkata')::date
                                                                      as approved_on,
  sum(e.refund_amount) over w - e.refund_amount                       as range_start,
  sum(e.refund_amount) over w                                         as range_end
from public.member_exits e
where e.status = 'approved'
  and e.disposition = 'donate'
  and e.refund_amount > 0
window w as (order by coalesce(e.reviewed_at, e.created_at), e.id
             rows between unbounded preceding and current row);

-- -----------------------------------------------------------------------------
-- 2. Per-donation funding split.
--    Greedy draw C_k = min(C_{k-1} + a_k, R_k) unrolls to
--    C_k = A_k + min(0, min_{j<=k}(R_j - A_j)), with A = cumulative donations
--    and R = reserve approved before the donation's date — a running-min window.
-- -----------------------------------------------------------------------------
create or replace view public.donation_reserve_funding
  with (security_invoker = true) -- base-table RLS applies to callers
as
with d as (
  select
    t.id                                                              as txn_id,
    t.transaction_id,
    t.transaction_date,
    t.amount,
    sum(greatest(t.amount, 0)) over w                                 as cum_amount,
    coalesce((
      select sum(r.reserved_amount)
      from public.social_contribution_reserve_tranches r
      where r.approved_on < t.transaction_date
    ), 0)                                                             as reserve_available
  from public.transactions t
  where t.transaction_type = 'donation'
  window w as (order by t.transaction_date, t.transaction_id
               rows between unbounded preceding and current row)
),
c as (
  select
    d.*,
    d.cum_amount + least(0, min(d.reserve_available - d.cum_amount) over w) as cum_drawn
  from d
  window w as (order by d.transaction_date, d.transaction_id
               rows between unbounded preceding and current row)
),
f as (
  select
    c.*,
    c.cum_drawn - coalesce(lag(c.cum_drawn) over (order by c.transaction_date, c.transaction_id), 0)
                                                                      as reserve_funded
  from c
)
select
  txn_id,
  transaction_id,
  transaction_date,
  amount,
  reserve_funded::numeric(12,2)                                       as reserve_funded,
  (amount - reserve_funded)::numeric(12,2)                            as general_funded,
  (cum_drawn - reserve_funded)::numeric                               as drawn_range_start,
  cum_drawn::numeric                                                  as drawn_range_end
from f;

-- -----------------------------------------------------------------------------
-- 3. Attribution: how much of each exited member's reserve paid each donation.
-- -----------------------------------------------------------------------------
create or replace view public.social_contribution_reserve_allocations
  with (security_invoker = true) -- base-table RLS applies to callers
as
select
  r.exit_id,
  r.member_id,
  f.txn_id,
  f.transaction_id,
  f.transaction_date,
  (least(f.drawn_range_end, r.range_end)
   - greatest(f.drawn_range_start, r.range_start))::numeric(12,2)    as amount
from public.donation_reserve_funding f
join public.social_contribution_reserve_tranches r
  on least(f.drawn_range_end, r.range_end) > greatest(f.drawn_range_start, r.range_start)
where f.reserve_funded > 0;

-- -----------------------------------------------------------------------------
-- 4. Per-exited-member balance.
-- -----------------------------------------------------------------------------
create or replace view public.social_contribution_reserve_by_member
  with (security_invoker = true) -- base-table RLS applies to callers
as
select
  r.exit_id,
  r.member_id,
  m.name                                                              as member_name,
  m.alias                                                             as member_alias,
  r.approved_on,
  r.reserved_amount,
  coalesce(a.drawn, 0)::numeric(12,2)                                 as drawn_amount,
  (r.reserved_amount - coalesce(a.drawn, 0))::numeric(12,2)           as remaining_amount
from public.social_contribution_reserve_tranches r
join public.members m on m.id = r.member_id
left join (
  select exit_id, sum(amount) as drawn
  from public.social_contribution_reserve_allocations
  group by exit_id
) a on a.exit_id = r.exit_id;

-- -----------------------------------------------------------------------------
-- 5. Dashboard tile. reserve_amount is now the REMAINING balance; totals appended.
-- -----------------------------------------------------------------------------
create or replace view public.social_contribution_reserve as
select
  coalesce(sum(remaining_amount), 0)::numeric                         as reserve_amount,
  count(*)::int                                                       as donation_count,
  coalesce(sum(reserved_amount), 0)::numeric                          as reserved_total,
  coalesce(sum(drawn_amount), 0)::numeric                             as drawn_total
from public.social_contribution_reserve_by_member;

-- -----------------------------------------------------------------------------
-- 6. Exit loss pool: only the general-fund share of donations is a shared loss.
-- -----------------------------------------------------------------------------
create or replace view public.member_exit_basis as
with
  pool as (
    select
      coalesce((select sum(general_funded) from public.donation_reserve_funding), 0)::numeric
                                                                             as total_donations,
      coalesce((select sum(coalesce(bad_debt, 0)) from public.loans
                where status = 'write_off'), 0)::numeric                     as total_bad_debt,
      coalesce((select sum(settled_amount) from public.member_exits
                where status = 'approved'), 0)::numeric                      as settled_before,
      (select count(*) from public.members where status = 'active')::int     as active_count
  )
select
  m.id                                                                       as member_id,
  m.name,
  p.total_donations,
  p.total_bad_debt,
  p.settled_before,
  p.active_count,
  coalesce((select sum(t.amount) from public.transactions t
            where t.member_id = m.id and t.transaction_type = 'contribution'), 0)::numeric
                                                                             as total_contributions,
  (
    coalesce((select sum(lb.pending_principal) from public.loans_balances lb
              join public.loans l on l.id = lb.loan_id
              where lb.member_id = m.id and l.status = 'active'
                and l.repayment_model = 'accrual'), 0)
    + coalesce((select sum(eb.pending_principal) from public.loan_emi_balances eb
                join public.loans l on l.id = eb.loan_id
                where eb.member_id = m.id and l.status = 'active'), 0)
  )::numeric                                                                 as loan_balance
from public.members m
cross join pool p
where m.status = 'active';

-- -----------------------------------------------------------------------------
-- 7. Cohort approval — identical to 048 except v_total_donations, which must
--    match member_exit_basis.total_donations or every exit reads as stale.
-- -----------------------------------------------------------------------------
create or replace function public.fn_approve_member_exits(p_exit_ids uuid[])
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_total_donations numeric(12,2);
  v_total_bad_debt  numeric(12,2);
  v_settled_before  numeric(12,2);
  v_active_count    integer;
  v_id              uuid;
  v_exit            public.member_exits%rowtype;
  v_c               numeric(12,2);
  v_l               numeric(12,2);
  v_settle_txn_id   uuid;
  v_loan_txn_id     uuid;
  v_loan            record;
begin
  if not public.is_admin() then
    raise exception 'not authorized';
  end if;

  select coalesce(sum(general_funded), 0) into v_total_donations
    from public.donation_reserve_funding;
  select coalesce(sum(coalesce(bad_debt, 0)), 0) into v_total_bad_debt
    from public.loans where status = 'write_off';
  select coalesce(sum(settled_amount), 0) into v_settled_before
    from public.member_exits where status = 'approved';
  select count(*) into v_active_count from public.members where status = 'active';

  -- Pass 1 — validate every selected exit against the frozen snapshot.
  foreach v_id in array p_exit_ids loop
    select * into v_exit from public.member_exits where id = v_id for update;
    if not found then
      raise exception 'exit % not found', v_id;
    end if;
    if v_exit.status <> 'pending' then
      raise exception 'exit % is not pending', v_id;
    end if;

    select coalesce(sum(t.amount), 0) into v_c
      from public.transactions t
      where t.member_id = v_exit.member_id and t.transaction_type = 'contribution';
    select
      coalesce((select sum(lb.pending_principal) from public.loans_balances lb
                join public.loans l on l.id = lb.loan_id
                where lb.member_id = v_exit.member_id and l.status = 'active'
                  and l.repayment_model = 'accrual'), 0)
      + coalesce((select sum(eb.pending_principal) from public.loan_emi_balances eb
                  join public.loans l on l.id = eb.loan_id
                  where eb.member_id = v_exit.member_id and l.status = 'active'), 0)
      into v_l;

    if v_exit.total_donations     <> v_total_donations
    or v_exit.total_bad_debt      <> v_total_bad_debt
    or v_exit.settled_before      <> v_settled_before
    or v_exit.active_count        <> v_active_count
    or v_exit.total_contributions <> v_c
    or v_exit.loan_balance        <> v_l then
      raise exception 'exit % is stale; re-lock before approving', v_id;
    end if;
  end loop;

  -- Pass 2 — apply each (loan close, settlement, status flip).
  foreach v_id in array p_exit_ids loop
    select * into v_exit from public.member_exits where id = v_id for update;
    v_loan_txn_id := null;

    if v_exit.loan_balance > 0 then
      for v_loan in
        select lb.loan_id as loan_id, lb.pending_principal as pending_principal, 'accrual'::text as model
        from public.loans_balances lb
        join public.loans l on l.id = lb.loan_id
        where lb.member_id = v_exit.member_id and l.status = 'active'
          and l.repayment_model = 'accrual' and lb.pending_principal > 0
        union all
        select eb.loan_id as loan_id, eb.pending_principal as pending_principal, 'emi'::text as model
        from public.loan_emi_balances eb
        join public.loans l on l.id = eb.loan_id
        where eb.member_id = v_exit.member_id and l.status = 'active'
          and eb.pending_principal > 0
      loop
        insert into public.transactions
          (amount, transaction_type, member_id, loan_id, transaction_date, description, created_by)
        values
          (v_loan.pending_principal, 'loan_repayment', v_exit.member_id, v_loan.loan_id,
           current_date, 'Loan closed on member exit ' || v_exit.id, auth.uid())
        returning id into v_loan_txn_id;

        update public.loans set status = 'paid', end_date = current_date
        where id = v_loan.loan_id;

        -- EMI loans: settle remaining installment rows so the EMI balances view
        -- (which counts every row except 'waived') stops showing a phantom balance.
        if v_loan.model = 'emi' then
          update public.loan_emi_schedule
          set status = 'waived'
          where loan_id = v_loan.loan_id and status not in ('paid', 'waived');
        end if;
      end loop;
    end if;

    insert into public.transactions
      (amount, transaction_type, member_id, transaction_date, description, created_by)
    values
      (v_exit.refund_amount, 'exit_settlement', v_exit.member_id, current_date,
       'Exit settlement (' || v_exit.disposition || ') for exit ' || v_exit.id, auth.uid())
    returning id into v_settle_txn_id;

    update public.members set status = 'inactive' where id = v_exit.member_id;

    update public.member_exits
    set status = 'approved',
        reviewed_by = auth.uid(),
        reviewed_at = now(),
        settlement_transaction_id = v_settle_txn_id,
        loan_repayment_transaction_id = v_loan_txn_id
    where id = v_exit.id;
  end loop;
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Donation eligibility: only the general-fund share consumes eligibility.
--    donations_in_period / total_donated stay GROSS (shown as "donations paid");
--    the reserve-funded share is appended and excluded from carry/available.
--    App code that re-derives carry must subtract (donations − reserve_funded).
-- -----------------------------------------------------------------------------
create or replace view public.donation_eligibility_ledger as
select
  p.period_end,
  p.contributions_basis,
  p.pct_used,
  p.threshold_used,
  p.corpus_at_period_end,
  p.threshold_met,
  p.amount_earned,
  coalesce(d.donations_in_period, 0)  as donations_in_period,
  coalesce(bd.bad_debts_in_period, 0) as bad_debts_in_period,
  sum(p.amount_earned
      - (coalesce(d.donations_in_period, 0) - coalesce(d.reserve_funded_in_period, 0))
      - coalesce(bd.bad_debts_in_period, 0))
    over (order by p.period_end) as carry_balance,
  coalesce(d.reserve_funded_in_period, 0) as reserve_funded_in_period
from public.donation_eligibility_periods p
left join lateral (
  select
    sum(amount)         as donations_in_period,
    sum(reserve_funded) as reserve_funded_in_period
  from public.donation_reserve_funding
  where transaction_date >  (p.period_end - interval '1 month')::date
    and transaction_date <= p.period_end
) d on true
left join lateral (
  select sum(coalesce(bad_debt, 0)) as bad_debts_in_period
  from public.loans
  where status = 'write_off'
    and end_date is not null
    and end_date >  (p.period_end - interval '1 month')::date
    and end_date <= p.period_end
) bd on true;

create or replace view public.donation_eligibility_summary as
select
  (select coalesce(sum(amount_earned), 0) from public.donation_eligibility_periods) as total_earned,
  (select coalesce(sum(amount), 0)
     from public.transactions where transaction_type = 'donation')                  as total_donated,
  (select coalesce(sum(coalesce(bad_debt, 0)), 0)
     from public.loans where status = 'write_off')                                  as total_bad_debt,
  greatest(
    (select coalesce(sum(amount_earned), 0) from public.donation_eligibility_periods)
    - (select coalesce(sum(general_funded), 0) from public.donation_reserve_funding)
    - (select coalesce(sum(coalesce(bad_debt, 0)), 0)
         from public.loans where status = 'write_off'),
    0
  ) as available_now,
  (select coalesce(sum(reserve_funded), 0) from public.donation_reserve_funding)    as total_reserve_funded;

grant select on public.social_contribution_reserve_tranches   to authenticated;
grant select on public.donation_reserve_funding               to authenticated;
grant select on public.social_contribution_reserve_allocations to authenticated;
grant select on public.social_contribution_reserve_by_member  to authenticated;

commit;

notify pgrst, 'reload schema';
