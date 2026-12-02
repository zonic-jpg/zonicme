-- Applied to the live database on 2 Dec 2026.
-- New database functions start closed to guests and must be opened deliberately:
--   grant execute on function public.<name>(<inputs>) to anon;
-- Signed-in members and the services keep access by default. Existing functions are untouched.
do $$
begin
  execute format('alter default privileges for role %I in schema public grant execute on functions to authenticated, service_role', current_user);
  execute format('alter default privileges for role %I in schema public revoke execute on functions from anon', current_user);
  execute format('alter default privileges for role %I revoke execute on functions from public', current_user);
end $$;
