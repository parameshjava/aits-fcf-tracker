-- =============================================================================
-- 057 — Members manage their own bank accounts.
--
-- 004 made bank_accounts admin-only, but the members directory
-- (/dashboard/members) and saveBankAccount / deleteBankAccount already offer
-- self-service on a member's own row — every non-admin write was rejected by
-- RLS. These policies let a member read and write ONLY rows whose member_id is
-- their own member (public.current_member_id(), 022: auth email → members.id).
--
-- Permissive policies OR together, so the admin policies from 004 stay as-is.
-- current_member_id() is NULL for users with no member row, which matches
-- nothing. WITH CHECK on update stops a member re-pointing a row elsewhere.
--
-- Re-runnable (drop-if-exists + create).
-- =============================================================================

begin;

drop policy if exists "bank_accounts_select_self" on public.bank_accounts;
create policy "bank_accounts_select_self" on public.bank_accounts
  for select to authenticated
  using (member_id = public.current_member_id());

drop policy if exists "bank_accounts_insert_self" on public.bank_accounts;
create policy "bank_accounts_insert_self" on public.bank_accounts
  for insert to authenticated
  with check (member_id = public.current_member_id());

drop policy if exists "bank_accounts_update_self" on public.bank_accounts;
create policy "bank_accounts_update_self" on public.bank_accounts
  for update to authenticated
  using      (member_id = public.current_member_id())
  with check (member_id = public.current_member_id());

drop policy if exists "bank_accounts_delete_self" on public.bank_accounts;
create policy "bank_accounts_delete_self" on public.bank_accounts
  for delete to authenticated
  using (member_id = public.current_member_id());

commit;

notify pgrst, 'reload schema';
