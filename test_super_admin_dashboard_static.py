from pathlib import Path


ROOT = Path(__file__).parent
LOADER = (ROOT / "lib" / "supabase" / "superAdminDashboard.ts").read_text(encoding="utf-8")
VIEW = (ROOT / "components" / "admin" / "SuperAdminView.tsx").read_text(encoding="utf-8")
PAGE = (ROOT / "app" / "admin" / "super" / "page.tsx").read_text(encoding="utf-8")
VENUE_API = (ROOT / "lib" / "supabase" / "superAdminVenues.ts").read_text(encoding="utf-8")
VENUE_MIGRATION = next((ROOT / "supabase" / "migrations").glob("*super_admin_venue_management.sql")).read_text(encoding="utf-8")
HARDENING_MIGRATION = (ROOT / "supabase" / "migrations" / "20261210130000_super_admin_venue_management_hardening.sql").read_text(encoding="utf-8")
VENUE_ADMIN = (ROOT / "lib" / "supabase" / "venueAdmin.ts").read_text(encoding="utf-8")
STAGING_QA = (ROOT / "supabase" / "staging" / "COURTLY_SUPER_ADMIN_VENUE_RUNTIME_QA.sql").read_text(encoding="utf-8")
STAGING_README = (ROOT / "supabase" / "staging" / "README.md").read_text(encoding="utf-8")


def test_super_admin_dashboard_static_contract():
    assert "supabase.auth.getUser()" in LOADER
    assert "profile?.role !== 'super_admin'" in LOADER
    assert "createAdminClient" not in LOADER
    assert ".order('id', { ascending: true })" in LOADER
    assert "booking_date.gt." in LOADER
    assert "start_time.gte." in LOADER
    assert "Asia/Colombo" in LOADER
    assert "customer_name" not in LOADER
    assert "customer_mobile" not in LOADER
    assert "verifiedRevenue" in LOADER
    assert "Demo-only management preview" in VIEW
    assert "LiveSuperAdminVenues" in VIEW
    assert "getSuperAdminDashboard" in PAGE
    assert "requireSuperAdmin" in VENUE_API
    assert "superadmin_create_venue" in VENUE_API
    assert "superadmin_set_venue_active" in VENUE_API
    assert "Cache-Control" in (ROOT / "app" / "api" / "admin" / "super" / "venues" / "route.ts").read_text(encoding="utf-8")
    assert "IF NOT public.is_super_admin()" in VENUE_MIGRATION
    assert "fn_record_audit_log" in VENUE_MIGRATION
    assert "trg_guard_venue_operating_hours_update" in VENUE_MIGRATION
    assert "REVOKE ALL ON FUNCTION public.superadmin_create_venue" in VENUE_MIGRATION
    assert "REVOKE INSERT, UPDATE, DELETE ON public.venues FROM authenticated" in HARDENING_MIGRATION
    assert "CREATE OR REPLACE FUNCTION public.update_venue_admin_settings" in HARDENING_MIGRATION
    assert "auth.uid()" in HARDENING_MIGRATION
    assert "Tenant Violation" in HARDENING_MIGRATION
    assert "UPDATE_VENUE_SETTINGS" in HARDENING_MIGRATION
    assert "CREATE TRIGGER trg_guard_active_venue_booking" in HARDENING_MIGRATION
    assert "CREATE TRIGGER trg_guard_active_venue_permanent_booking" in HARDENING_MIGRATION
    assert "CREATE OR REPLACE FUNCTION public.fn_guard_active_venue_permanent_booking" in HARDENING_MIGRATION
    assert "fn_guard_active_venue_permanent_booking();" in HARDENING_MIGRATION
    assert "NEW.permanent_booking_id" in HARDENING_MIGRATION
    permanent_trigger_function = HARDENING_MIGRATION.split(
        "CREATE OR REPLACE FUNCTION public.fn_guard_active_venue_permanent_booking", 1
    )[1].split("CREATE OR REPLACE FUNCTION public.fn_guard_active_venue_series", 1)[0]
    assert "NEW.permanent_booking_id" not in permanent_trigger_function
    assert "CREATE TRIGGER trg_guard_active_venue_permanent_booking\nBEFORE INSERT ON public.permanent_bookings\nFOR EACH ROW EXECUTE FUNCTION public.fn_guard_active_venue_permanent_booking();" in HARDENING_MIGRATION
    assert "BEFORE INSERT OR UPDATE OF status ON public.bookings" in HARDENING_MIGRATION
    assert "CREATE TRIGGER trg_guard_active_venue_series" in HARDENING_MIGRATION
    assert "v_role IS NULL" in HARDENING_MIGRATION
    assert "jsonb_object_keys" in HARDENING_MIGRATION
    assert "fn_lock_venue_lifecycle" in HARDENING_MIGRATION
    assert "update_venue_admin_settings" in VENUE_ADMIN
    assert ".from('venues') as unknown as" not in VENUE_ADMIN[VENUE_ADMIN.index("export async function updateVenueAdminSettings"):VENUE_ADMIN.index("export async function updateVenueAdminBookingStatus")]
    assert "BEGIN;" in STAGING_QA and "ROLLBACK;" in STAGING_QA
    assert "DO $$" in STAGING_QA
    assert "GET STACKED DIAGNOSTICS" in STAGING_QA
    assert "SQLSTATE 42501" in STAGING_QA
    assert "\\set" not in STAGING_QA and "\\if" not in STAGING_QA and "\\gset" not in STAGING_QA
    assert "missing_profile_id" in STAGING_QA
    assert "create_guest_booking" in STAGING_QA
    assert "unrelease_permanent_booking_occurrence" in STAGING_QA
    assert "20261210120000_super_admin_venue_management.sql" in STAGING_README
    assert "20261210130000_super_admin_venue_management_hardening.sql" in STAGING_README
    assert "20261206152743_overnight_bookings_batch1_canonical_timestamps.sql" in STAGING_README


if __name__ == "__main__":
    test_super_admin_dashboard_static_contract()
    print("Super Admin dashboard static contract passed.")
