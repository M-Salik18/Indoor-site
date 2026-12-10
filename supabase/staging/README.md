# Courtly Staging Database Bootstrap

This directory prepares a **clean, empty** Supabase project to test the pending Batch 8A-2 recurring-booking migrations safely without touching production.

> **Warning:** Run `COURTLY_STAGING_BOOTSTRAP.sql` **only** against a new, empty staging Supabase project. It includes synthetic staging-only fixtures and must never be executed on production.

---

## Prerequisites

1. A new, empty Supabase project (PostgreSQL 15+ with Supabase `auth` schema present).
2. Access to the Supabase **SQL Editor** (as `postgres`) or `psql` connection string for the staging project.
3. Do **not** apply `supabase/migrations/20261206152743_overnight_bookings_batch1_canonical_timestamps.sql` (status: **DEFERRED — NOT EXECUTED**).

---

## Execution Order

Execute the scripts in this exact chronological order:

1. **Baseline & Pre-8A-2 Schema + Staging Fixtures**
   - Run: `supabase/staging/COURTLY_STAGING_BOOTSTRAP.sql`
   - Reproduces:
     1. `COURTLY_FINAL_MIGRATION.sql` (`20261120_000001_courtly_core_production_schema`)
     2. `COURTLY_SECURITY_FIX_MIGRATION.sql` (`20261205_000002_courtly_security_definer_auth_fix`)
     3. `COURTLY_BOOKING_VOLATILITY_FIX_MIGRATION.sql` (`20261205_000003_courtly_booking_volatility_fix`)
     4. `COURTLY_GUEST_BOOKING_RECORD_FIX_MIGRATION.sql` (`20261205_000004_courtly_booking_record_fix`)
     5. `COURTLY_TRIGGER_SECURITY_FIX_MIGRATION.sql` (`20261205_000005_courtly_trigger_security_definer_fix`)
     6. `COURTLY_OTP_SMS_BRIDGE_MIGRATION.sql` (`20261205_000006_courtly_otp_sms_bridge`)
     7. `supabase/migrations/20261206123115_harden_cancel_booking_no_show.sql`
     8. `supabase/migrations/20261206135604_harden_calculate_booking_price_no_fallback.sql`
     9. `supabase/migrations/20261206144216_guard_venue_operating_hours_update.sql`
     10. Synthetic staging-only venues (`courtly-staging-arena`, `courtly-staging-24h`), 30-minute buffer facilities, and full-day pricing rules.

2. **Pending Batch 8A-2 Hardening Migration**
   - Run: `supabase/migrations/20261207192000_harden_permanent_booking_creation.sql`

3. **Pending Batch 8A-2 Corrective Symmetry Migration**
   - Run: `supabase/migrations/20261207200000_corrective_harden_permanent_booking_symmetry.sql`

---

## Optional Staging Admin Setup

Because `public.profiles.id` references `auth.users(id)`, admin accounts are not pre-seeded in SQL. To test authenticated RPCs as `super_admin` or `venue_admin` in staging:

1. Create test auth users in the staging project's **Authentication → Users** panel.
2. Promote the first super-admin in SQL Editor:
   ```sql
   SELECT public.bootstrap_first_super_admin('<staging-admin-email>');
   ```
3. Verify applied versions in `public.schema_migrations`:
   ```sql
   SELECT version, applied_at FROM public.schema_migrations ORDER BY version;
   ```

