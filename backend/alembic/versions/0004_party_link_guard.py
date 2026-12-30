"""Prevent a guessed party ID from being attached across inaccessible cases."""
from alembic import op

revision = '0004_party_link_guard'
down_revision = '0003_access_cases'
branch_labels = None
depends_on = None


def upgrade():
    op.get_bind().exec_driver_sql("""
ALTER TABLE parties ADD COLUMN created_by uuid REFERENCES users(user_id) DEFAULT auth.uid();
DROP POLICY parties_insert ON parties;
CREATE POLICY parties_insert ON parties FOR INSERT WITH CHECK(
 auth.app_role() IN ('admin','advocate','paralegal') AND created_by=auth.uid());
CREATE FUNCTION auth.party_link(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT coalesce(bool_or(created_by=auth.uid() OR auth.party_read(target)),false) FROM public.parties WHERE party_id=target
$$;
CREATE FUNCTION guard_party_link() RETURNS trigger LANGUAGE plpgsql
 SET search_path=pg_catalog,public,pg_temp AS $$ BEGIN
 IF current_user='lexledger_runtime' AND NOT auth.party_link(NEW.party_id) THEN
  RAISE EXCEPTION 'cannot link a party from an inaccessible case' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER case_party_link BEFORE INSERT OR UPDATE ON case_party FOR EACH ROW EXECUTE FUNCTION guard_party_link();
REVOKE EXECUTE ON FUNCTION auth.party_link(uuid),guard_party_link() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.party_link(uuid) TO lexledger_runtime;
""")


def downgrade():
    raise RuntimeError('Access guard downgrade is disabled.')
