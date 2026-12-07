# Courtly Platform — Final Database Architecture & Technical Specification

**Document Version:** 2.0.0-PROD  
**Database Engine:** PostgreSQL 15+ (Supabase Native)  
**Authoritative Timezone:** `Asia/Colombo` (UTC+05:30)  
**Migration Target:** [COURTLY_FINAL_MIGRATION.sql](file:///f:/Indoor-site/COURTLY_FINAL_MIGRATION.sql)  
**Integration Test Suite:** [test_migration_suite.sql](file:///f:/Indoor-site/test_migration_suite.sql)  
**Automated Static Audit:** [test_sql_static_analysis.py](file:///f:/Indoor-site/test_sql_static_analysis.py) & [test_app_security.py](file:///f:/Indoor-site/test_app_security.py)  

---

## 1. Architectural Principles & Business Rules

1. **Direct Customer-to-Venue Payments (No Platform Commissions):**
   - Customers book courts online without upfront gateway fees and pay directly at the venue counter (cash or card) upon arrival.
   - Court reservations carry status `pending_at_venue` initially, updated to `collected_at_venue` when the venue receptionist marks payment as received.
2. **Fixed Venue SaaS Subscription (LKR 10,000/month):**
   - Courtly generates revenue exclusively via a recurring monthly SaaS fee of LKR 10,000 charged to venue partners.
   - Subscriptions are managed independently via `public.venue_subscriptions` and `public.subscription_payments` with bank slip reference tracking.
3. **Unified Physical Booking Ledger:**
   - Both casual bookings and recurring weekly permanent bookings are stored in the authoritative `public.bookings` physical ledger.
   - Recurring templates materialized into concrete rows (`reservation_type = 'permanent_instance'`) allow a single PostgreSQL `GiST` exclusion constraint to prevent double bookings across all categories.
4. **Physical Turnaround Buffer Space:**
   - Facility turnaround buffers (`facilities.buffer_minutes`) are physically incorporated into the `slot_range` column (`TSTZRANGE`). Overlaps with buffer intervals are rejected by the database indexing engine (`23P01 exclusion_violation`).
5. **Zero-Trust Client Access (RPC-Exclusive Mutations):**
   - Direct `INSERT`, `UPDATE`, and `DELETE` access on `bookings`, `permanent_bookings`, `pricing_rules`, `venue_subscriptions`, and `audit_logs` is revoked from client roles (`anon`, `authenticated`). All state transitions occur through audited, transactional `SECURITY DEFINER` procedures with fixed search paths (`SET search_path = public, pg_temp`).
6. **Mobile Number Integrity via Cryptographic OTP Sessions:**
   - Guest bookings require server-verified, single-use tokens. Failed attempts persist across transaction boundaries without rollback vulnerabilities, and session lockouts trigger after 5 consecutive failures.

---

## 2. Entity-Relationship Model (ERD)

```mermaid
erDiagram
    VENUES ||--o{ FACILITIES : contains
    VENUES ||--o{ VENUE_SUBSCRIPTIONS : maintains
    VENUES ||--o{ SUBSCRIPTION_PAYMENTS : submits
    VENUES ||--o{ PROFILES : employs
    VENUES ||--o{ AUDIT_LOGS : logs
    FACILITIES ||--o{ PRICING_RULES : applies
    FACILITIES ||--o{ BOOKINGS : reserves
    FACILITIES ||--o{ PERMANENT_BOOKINGS : templates
    PERMANENT_BOOKINGS ||--o{ BOOKINGS : materializes
    PERMANENT_BOOKINGS ||--o{ PERMANENT_BOOKING_RELEASES : releases
    BOOKINGS ||--o{ BOOKING_PAYMENTS : records
```

### Table Schema Index

| Table Name | Description | Key Constraints |
| :--- | :--- | :--- |
| `venues` | Indoor sports venues in Sri Lanka | `slug UNIQUE`, `district IN (...)`, `starting_price_per_hour >= 500` |
| `profiles` | User profiles linked to `auth.users` | Composite trigger `fn_protect_profile_roles` prevents self-escalation |
| `facilities` | Pitches, courts, nets, and tables | Composite `UNIQUE (id, venue_id)`, `buffer_minutes <= 60` |
| `pricing_rules` | Dynamic hourly rates (weekday/weekend/all) | GiST exclusion `no_overlapping_pricing_rules` on `int4range` |
| `permanent_bookings` | Weekly recurring reservation templates | GiST exclusion on `(facility_id, day_of_week, time_range, daterange)` allowing disjoint date series |
| `permanent_booking_releases` | Per-date releases of recurring occurrences | `UNIQUE (permanent_booking_id, release_date)` |
| `guest_otp_sessions` | Server-verified cryptographic OTP tokens | Bcrypt hash, rate limiting, attempt persistence, single-use token |
| `bookings` | Authoritative physical reservation ledger | GiST exclusion `no_overlapping_court_reservations` on `slot_range` |
| `booking_payments` | Customer payment tracking (venue desk/online) | Composite foreign key `(booking_id, venue_id)`, refund caps |
| `venue_subscriptions` | LKR 10,000/mo fixed SaaS subscription records | `venue_id UNIQUE REFERENCES venues(id)` |
| `subscription_payments` | Bank transfer slips & subscription payments | `payment_ref UNIQUE`, verification status workflow |
| `audit_logs` | Platform security and administrative event ledger | Immutable audit records; read-only for super_admin |

---

## 3. Concurrency, Conflict Protection & Turnaround Buffers

### 3.1 Buffer-Aware Exclusion Range
Turnaround buffers (e.g., 15 minutes between matches) are enforced at the database storage engine layer:
```sql
ALTER TABLE public.bookings
ADD CONSTRAINT no_overlapping_court_reservations
EXCLUDE USING gist (
    facility_id WITH =,
    slot_range WITH &&
)
WHERE (status NOT IN ('cancelled', 'released'));
```
- For a booking from `18:00` to `19:00` on a court with a 15-minute buffer, `slot_range` is computed via trigger as `[2026-11-20 18:00:00+05:30, 2026-11-20 19:15:00+05:30)`.
- If a concurrent transaction attempts to book `19:00` to `20:00`, its candidate range `[19:00, 20:15)` intersects the existing reservation's buffer. The GiST index immediately aborts the conflicting transaction with code `23P01 (exclusion_violation)`.

### 3.2 Permanent Booking Lifecycle & Disjoint Date Ranges
- **Disjoint Date Range Support:** The exclusion constraint on `permanent_bookings` includes `daterange(effective_from, COALESCE(effective_until, 'infinity'::date), '[]') WITH &&`. This allows Team A to book Fridays 18:00–20:00 for Q1 (Jan–Mar), and Team B to book the exact same Friday slot for Q2 (Apr–Jun) without conflict.
- **Materialization:** Occurrences are generated 60 days into the future. If a casual customer already booked a specific date, the materialization engine checks availability first and wraps insertions in an exception handler (`BEGIN ... EXCEPTION WHEN exclusion_violation THEN NULL; END;`), skipping occupied slots gracefully without failing the entire series.
- **Release:** When a regular club releases an upcoming date, the occurrence status is updated to `'released'`. The GiST index predicate `WHERE (status NOT IN ('cancelled', 'released'))` immediately opens the slot for casual bookings.
- **Anti-Reclaim Protection:** If a venue admin attempts to reclaim a permanent slot after a casual customer has booked it, `unrelease_permanent_booking_occurrence` locks the facility row and attempts to reactivate the occurrence. The GiST index detects the casual customer's reservation and blocks reclamation, guaranteeing customer bookings are never overwritten.

---

## 4. Security & Role Privilege Matrix

### 4.1 Client Table Access Matrix
| Table | `anon` | `authenticated` (Customer) | `authenticated` (Venue Admin) | `authenticated` (Super Admin) |
| :--- | :---: | :---: | :---: | :---: |
| `venues` | SELECT (active) | SELECT (active) | SELECT / UPDATE (own venue) | ALL |
| `facilities` | SELECT (active) | SELECT (active) | SELECT / ALL (own venue) | ALL |
| `pricing_rules` | SELECT | SELECT | SELECT / ALL (own venue) | ALL |
| `bookings` | ❌ (RPC only) | SELECT (own user_id) | SELECT (own venue) | ALL |
| `permanent_bookings` | ❌ | ❌ | SELECT (own venue) | ALL |
| `permanent_booking_releases` | ❌ | ❌ | SELECT (own venue) | ALL |
| `guest_otp_sessions` | ❌ (Strictly Revoked) | ❌ (Strictly Revoked) | ❌ (Strictly Revoked) | ❌ (Strictly Revoked) |
| `venue_subscriptions` | ❌ | ❌ | SELECT (own venue) | ALL |
| `subscription_payments` | ❌ | ❌ | SELECT / INSERT (slips for own venue) | ALL |
| `profiles` | ❌ | SELECT / UPDATE (own non-role) | SELECT / UPDATE (own non-role) | ALL |
| `audit_logs` | ❌ | ❌ | ❌ | SELECT (Audit oversight) |

---

## 5. Deployment Instructions for Fresh Supabase Projects
## 5. Deployment, Staging Verification & Rollback Guide

1. Log in to the [Supabase Dashboard](https://app.supabase.com).
2. Open the **SQL Editor** -> **New query**.
3. Copy and paste the entire contents of [COURTLY_FINAL_MIGRATION.sql](file:///f:/Indoor-site/COURTLY_FINAL_MIGRATION.sql).
4. Execute the query.
5. Bootstrap the initial super-administrator using the service role:
### 5.1 Staging Verification (Mandatory Pre-Flight)
Before executing in production, run the automated verification suite against a staging or test PostgreSQL 15+ database:
```bash
# 1. Execute static analyses locally
python test_sql_static_analysis.py
python test_app_security.py
npx tsc --noEmit

# 2. Run transactional test suite in staging (Safe: Enclosed in BEGIN ... ROLLBACK)
psql -h <staging-host> -U postgres -d postgres -f test_migration_suite.sql
```
Expected output:
`ALL 16 CORE INTEGRITY AND SECURITY VERIFICATIONS PASSED`

### 5.2 Production Deployment Procedure
1. Navigate to the [Supabase Dashboard](https://app.supabase.com) -> Select your Courtly Production Project.
2. Open the **SQL Editor** -> Click **New query**.
3. Paste the complete, unified contents of [COURTLY_FINAL_MIGRATION.sql](file:///f:/Indoor-site/COURTLY_FINAL_MIGRATION.sql).
4. Click **Run**. The entire migration executes within a single `BEGIN ... COMMIT` transaction.
5. Provision the platform's initial Super Administrator account via the SQL editor (running with postgres privileges):
   ```sql
   -- Pass either the auth user's email or auth user UUID
   SELECT public.bootstrap_first_super_admin('admin@courtly.lk');
   ```
6. In a staging environment, run [test_migration_suite.sql](file:///f:/Indoor-site/test_migration_suite.sql) to verify complete runtime integrity.
6. Verify the schema migration record:
   ```sql
   SELECT * FROM public.schema_migrations;
   ```

### 5.3 Rollback & Contingency Plan
Because `COURTLY_FINAL_MIGRATION.sql` is transactional, any error during execution triggers an automatic `ROLLBACK`, leaving the database in its pre-migration state.

If a post-deployment rollback is required on a freshly initialized database:
```sql
DROP SCHEMA IF EXISTS public CASCADE;
CREATE SCHEMA public;
GRANT ALL ON SCHEMA public TO postgres, anon, authenticated, service_role;
```
If rolling back on a database with existing data, backup before deployment using:
```bash
pg_dump -h <host> -U postgres -d postgres -F c -b -v -f courtly_pre_migration_backup.dump
```
And restore if necessary:
```bash
pg_restore -h <host> -U postgres -d postgres -v -c courtly_pre_migration_backup.dump
```

---

## 6. Overnight Operating Hours — Status: DEFERRED — NOT EXECUTED

- **Migration File:** `supabase/migrations/20261206152743_overnight_bookings_batch1_canonical_timestamps.sql` (preserved untouched for future use).
- **Execution Status:** **DEFERRED — NOT EXECUTED** (based on available project/session records; no independent live-database catalog check was run for this notice).
- **Current Product Behaviour:** Courtly supports **same-day operating hours only** (`closing_time > opening_time`, with `00:00:00` representing midnight at the end of the same operating day). Overnight schedules, post-midnight slot generation, and cross-midnight bookings are not active.
- **Reason for Deferral:**
  - The project currently runs on the Supabase Free Plan without a reliable full database backup and point-in-time recovery procedure.
  - Batch 1 alters `public.bookings` columns, constraints, triggers, and timestamp handling, so deferring avoids risking regressions to the working same-day booking system.
- **Future Reconsideration Criteria:**
  - A reliable database backup and recovery strategy is in place.
  - The migration and follow-on batches can be tested against a separate staging/test database environment.
  - All affected database functions, pricing rules, permanent series, and application flows are reviewed together end-to-end.
