# Courtly Batch 9B concurrency QA

This guide is for Supabase SQL Editor only. It does not require `psql`, the Supabase CLI, or session persistence.

## What this proves

The test uses two SQL Editor tabs (or two browser windows) and two independent PostgreSQL backends. Every test transaction contains its own authentication claims, fixture lookup, `pg_sleep(15)`, and `COMMIT` or `ROLLBACK`. Session B must be started while Session A is visibly sleeping.

The procedure covers:

- duplicate slug creation in both transaction orderings;
- venue deactivation versus booking creation, recurring-series creation, materialization, resume, and restore;
- advisory-lock contention, expected SQLSTATE/message, and final state;
- relative Asia/Colombo dates within the materialization horizon;
- dedicated fixture cleanup only.

It does not prove application HTTP behavior. Run the application regression QA separately after the SQL test.

## 1. SQL Editor setup and session checks

Open two SQL Editor tabs connected to the same staging project. Do not use “Run” on both blocks from one tab. In each tab, run:

```sql
SELECT pg_backend_pid() AS backend_pid,
       current_user,
       current_database(),
       now() AT TIME ZONE 'Asia/Colombo' AS colombo_now;
```

The two `backend_pid` values must differ. While Session A sleeps, run this in either tab:

```sql
SELECT pid, state, wait_event_type, wait_event, query_start,
       left(query, 160) AS query_preview
FROM pg_stat_activity
WHERE datname = current_database()
  AND pid <> pg_backend_pid()
ORDER BY query_start;
```

For a lifecycle test, Session B should show `wait_event_type = 'Lock'` while Session A is sleeping. If the PIDs are equal, or B completes before A is sleeping, discard the run; it was not a concurrency test.

The blocks below assume the SQL Editor connection can execute `SET LOCAL ROLE authenticated` and that the staging bootstrap has already created at least one `super_admin` profile. They do not print customer PII.

## 2. Dedicated fixture setup

Run this block once in either tab. It commits only the dedicated QA records. It refuses to reuse an existing venue with the same slug. The fixture uses a 60-minute facility, no buffer, 06:00–23:00 pricing, and dates relative to `Asia/Colombo` today.

```sql
BEGIN;
SET LOCAL statement_timeout = '40s';
SET LOCAL lock_timeout = '20s';
SET LOCAL idle_in_transaction_session_timeout = '5min';

DO $qa$
DECLARE
  v_super_admin UUID;
  v_venue UUID;
  v_facility UUID;
  v_paused UUID;
  v_active UUID;
  v_release_date DATE;
  v_from DATE := (now() AT TIME ZONE 'Asia/Colombo')::date + 7;
  v_until DATE := (now() AT TIME ZONE 'Asia/Colombo')::date + 28;
  v_result JSONB;
BEGIN
  SELECT p.id INTO v_super_admin
  FROM public.profiles p
  WHERE p.role = 'super_admin'
  ORDER BY p.created_at, p.id
  LIMIT 1;
  ASSERT v_super_admin IS NOT NULL,
    'A staging profile with role=super_admin is required';

  ASSERT NOT EXISTS (
    SELECT 1 FROM public.venues
    WHERE slug IN ('qa-concurrency-venue-20261210-a',
                   'qa-concurrency-slug-20261210-a',
                   'qa-concurrency-slug-20261210-b')
  ), 'Dedicated QA slug already exists; run cleanup before setup';

  PERFORM set_config('request.jwt.claim.sub', v_super_admin::text, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_super_admin::text, 'role', 'authenticated')::text,
    false
  );

  v_result := public.superadmin_create_venue(jsonb_build_object(
    'name', 'Courtly QA Concurrency Venue',
    'slug', 'qa-concurrency-venue-20261210-a',
    'district', 'Colombo',
    'city', 'Colombo',
    'address', 'QA-only address',
    'phone', '+94110000000',
    'email', 'qa-concurrency@example.invalid',
    'opening_time', '06:00',
    'closing_time', '23:00',
    'sports_offered', '["Futsal"]'::jsonb,
    'starting_price_per_hour', 3000
  ));
  v_venue := (v_result ->> 'id')::uuid;
  ASSERT v_venue IS NOT NULL, 'Venue RPC did not return an id';

  INSERT INTO public.facilities
    (venue_id, name, sports, surface_type, slot_duration_minutes,
     buffer_minutes, is_active)
  VALUES
    (v_venue, 'Concurrency QA Futsal Court', ARRAY['Futsal'], 'QA-only fixture',
     60, 0, true)
  RETURNING id INTO v_facility;

  INSERT INTO public.pricing_rules
    (venue_id, facility_id, day_type, start_time, end_time,
     start_minutes, end_minutes, price_per_hour)
  VALUES
    (v_venue, v_facility, 'weekday', '06:00', '23:00', 360, 1380, 3000),
    (v_venue, v_facility, 'weekend', '06:00', '23:00', 360, 1380, 3000);

  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM set_config('request.jwt.claim.sub', v_super_admin::text, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_super_admin::text, 'role', 'authenticated')::text,
    false
  );

  v_result := public.create_permanent_booking_series(
    v_facility, 'QA paused series', '0770000000', 'Futsal',
    extract(dow from v_from)::integer, '12:00', '13:00',
    v_from, v_until, 'Concurrency QA paused fixture'
  );
  v_paused := (v_result ->> 'id')::uuid;
  ASSERT v_paused IS NOT NULL, 'Paused-series fixture creation failed';
  PERFORM public.pause_permanent_booking_series(v_paused, 'Concurrency QA setup');

  v_result := public.create_permanent_booking_series(
    v_facility, 'QA active series', '0770000001', 'Futsal',
    extract(dow from v_from)::integer, '14:00', '15:00',
    v_from, v_until, 'Concurrency QA active fixture'
  );
  v_active := (v_result ->> 'id')::uuid;
  ASSERT v_active IS NOT NULL, 'Active-series fixture creation failed';

  SELECT b.booking_date INTO v_release_date
  FROM public.bookings b
  WHERE b.permanent_booking_id = v_active
    AND b.status = 'confirmed'
  ORDER BY b.booking_date
  LIMIT 1;
  ASSERT v_release_date IS NOT NULL,
    'Active series did not materialize a confirmed occurrence';
  PERFORM public.release_permanent_booking_occurrence(
    v_active, v_release_date, 'Concurrency QA setup'
  );

  ASSERT EXISTS (
    SELECT 1 FROM public.bookings b
    WHERE b.permanent_booking_id = v_active
      AND b.booking_date = v_release_date
      AND b.status = 'released'
  ), 'Released occurrence fixture was not created';

  RAISE NOTICE 'QA venue %, facility %, paused series %, active series %, release date %',
    v_venue, v_facility, v_paused, v_active, v_release_date;
END
$qa$;

COMMIT;
```

The setup block intentionally uses the actual signatures:

- `create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT)`;
- `pause_permanent_booking_series(UUID, TEXT)`;
- `release_permanent_booking_occurrence(UUID, DATE, TEXT)`.

If setup fails, run `ROLLBACK` in that tab and do not continue. The block must be rerun only after cleanup or after confirming no dedicated QA slug was committed.

## 3. Common authenticated transaction prologue

Every test block below includes this prologue. It resolves the first staging `super_admin` profile at execution time; no UUID is copied between sessions.

```sql
BEGIN;
SET LOCAL statement_timeout = '40s';
SET LOCAL lock_timeout = '20s';
SET LOCAL idle_in_transaction_session_timeout = '5min';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',
  (SELECT id::text FROM public.profiles WHERE role = 'super_admin'
   ORDER BY created_at, id LIMIT 1), false);
SELECT set_config('request.jwt.claim.role', 'authenticated', false);
SELECT set_config('request.jwt.claims', json_build_object(
  'sub', (SELECT id::text FROM public.profiles WHERE role = 'super_admin'
          ORDER BY created_at, id LIMIT 1),
  'role', 'authenticated'
)::text, false);
```

## 4. Duplicate slug: Session A first

Run Session A, start the `pg_sleep(15)`, then immediately run Session B. The second transaction should wait on the unique/index conflict and return SQLSTATE `23505`.

### 4A. Session A

```sql
BEGIN;
SET LOCAL statement_timeout = '40s'; SET LOCAL lock_timeout = '20s';
SET LOCAL idle_in_transaction_session_timeout = '5min'; SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claims',json_build_object('sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),'role','authenticated')::text,false);
SELECT public.superadmin_create_venue(jsonb_build_object(
  'name','QA duplicate slug A','slug','qa-concurrency-slug-20261210-a',
  'district','Colombo','city','Colombo','address','QA-only',
  'phone','+94110000002','email','qa-slug-a@example.invalid',
  'opening_time','06:00','closing_time','23:00',
  'sports_offered','["Futsal"]'::jsonb,'starting_price_per_hour',3000));
SELECT pg_sleep(15);
COMMIT;
```

### 4B. Session B

```sql
BEGIN;
SET LOCAL statement_timeout = '40s'; SET LOCAL lock_timeout = '20s';
SET LOCAL idle_in_transaction_session_timeout = '5min'; SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claims',json_build_object('sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),'role','authenticated')::text,false);
DO $qa$
DECLARE s text; m text;
BEGIN
  BEGIN
    PERFORM public.superadmin_create_venue(jsonb_build_object(
      'name','QA duplicate slug B','slug','qa-concurrency-slug-20261210-a',
      'district','Colombo','city','Colombo','address','QA-only',
      'phone','+94110000003','email','qa-slug-b@example.invalid',
      'opening_time','06:00','closing_time','23:00',
      'sports_offered','["Futsal"]'::jsonb,'starting_price_per_hour',3000));
    RAISE EXCEPTION 'duplicate slug unexpectedly succeeded';
  EXCEPTION WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS s = RETURNED_SQLSTATE, m = MESSAGE_TEXT;
    ASSERT s = '23505', format('expected 23505, got %s: %s',s,m);
  END;
END
$qa$;
SELECT pg_sleep(15);
ROLLBACK;
```

### 4C. Reverse ordering: Session B first

Run this exact block in Session B first.

```sql
BEGIN;
SET LOCAL statement_timeout = '40s'; SET LOCAL lock_timeout = '20s';
SET LOCAL idle_in_transaction_session_timeout = '5min'; SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claims',json_build_object('sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),'role','authenticated')::text,false);
SELECT public.superadmin_create_venue(jsonb_build_object(
  'name','QA reverse duplicate winner','slug','qa-concurrency-slug-20261210-b',
  'district','Colombo','city','Colombo','address','QA-only',
  'phone','+94110000004','email','qa-slug-reverse@example.invalid',
  'opening_time','06:00','closing_time','23:00',
  'sports_offered','["Futsal"]'::jsonb,'starting_price_per_hour',3000));
SELECT pg_sleep(15);
COMMIT;
```

### 4D. Reverse ordering: Session A duplicate

Run this while 4C is sleeping. The duplicate transaction must receive `23505` and roll back.

```sql
BEGIN;
SET LOCAL statement_timeout = '40s'; SET LOCAL lock_timeout = '20s';
SET LOCAL idle_in_transaction_session_timeout = '5min'; SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claims',json_build_object('sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),'role','authenticated')::text,false);
DO $qa$
DECLARE s text; m text;
BEGIN
  BEGIN
    PERFORM public.superadmin_create_venue(jsonb_build_object(
      'name','QA reverse duplicate loser','slug','qa-concurrency-slug-20261210-b',
      'district','Colombo','city','Colombo','address','QA-only',
      'phone','+94110000005','email','qa-slug-reverse-loser@example.invalid',
      'opening_time','06:00','closing_time','23:00',
      'sports_offered','["Futsal"]'::jsonb,'starting_price_per_hour',3000));
    RAISE EXCEPTION 'reverse duplicate slug unexpectedly succeeded';
  EXCEPTION WHEN unique_violation THEN
    GET STACKED DIAGNOSTICS s = RETURNED_SQLSTATE, m = MESSAGE_TEXT;
    ASSERT s = '23505', format('expected 23505, got %s: %s',s,m);
  END;
END
$qa$;
SELECT pg_sleep(15);
ROLLBACK;
```

The first transaction must commit exactly one row; the duplicate transaction must receive `23505` and roll back. Check:

```sql
SELECT slug, count(*) FROM public.venues
WHERE slug IN ('qa-concurrency-slug-20261210-a','qa-concurrency-slug-20261210-b')
GROUP BY slug ORDER BY slug;
```

## 5. Lifecycle tests: deactivation versus every protected path

Use the following five-operation transaction as the operation side. It resolves the dedicated venue, facility, paused series, active series, and released date by slug/notes. It executes all five calls in one transaction so each protected path is tested against the same deactivation lock. The booking call uses the real signature:

`create_admin_booking(UUID, TEXT, TEXT, TEXT, DATE, TIME, TIME, TEXT, NUMERIC, TEXT)`.

### 5A. Session A operation-first block

Run this in Session A. Start Session B (5B) while A sleeps. Every operation should succeed before A rolls back; therefore no A-side booking or series mutation remains.

```sql
BEGIN;
SET LOCAL statement_timeout='40s'; SET LOCAL lock_timeout='20s'; SET LOCAL idle_in_transaction_session_timeout='5min'; SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claims',json_build_object('sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),'role','authenticated')::text,false);
DO $qa$
DECLARE v UUID; f UUID; paused UUID; active UUID; rel DATE; r JSONB;
BEGIN
  SELECT id INTO v FROM public.venues WHERE slug='qa-concurrency-venue-20261210-a';
  SELECT id INTO f FROM public.facilities WHERE venue_id=v AND name='Concurrency QA Futsal Court';
  SELECT id INTO paused FROM public.permanent_bookings WHERE venue_id=v AND notes='Concurrency QA paused fixture' AND status='paused';
  SELECT id INTO active FROM public.permanent_bookings WHERE venue_id=v AND notes='Concurrency QA active fixture' AND status='active';
  SELECT booking_date INTO rel FROM public.bookings WHERE permanent_booking_id=active AND status='released' ORDER BY booking_date LIMIT 1;
  ASSERT v IS NOT NULL AND f IS NOT NULL AND paused IS NOT NULL AND active IS NOT NULL AND rel IS NOT NULL, 'lifecycle fixtures missing';
  r := public.create_admin_booking(f,'QA concurrency booking','0770000010','Futsal',(now() at time zone 'Asia/Colombo')::date+14,'10:00','11:00','venue_admin_walkin',3000,'Concurrency QA booking');
  PERFORM public.create_permanent_booking_series(f,'QA concurrent series','0770000011','Futsal',extract(dow from ((now() at time zone 'Asia/Colombo')::date+21))::integer,'16:00','17:00',(now() at time zone 'Asia/Colombo')::date+21,(now() at time zone 'Asia/Colombo')::date+28,'Concurrency QA transient series');
  PERFORM public.materialize_permanent_occurrences(active,7);
  PERFORM public.resume_permanent_booking_series(paused);
  PERFORM public.unrelease_permanent_booking_occurrence(active,rel);
END
$qa$;
SELECT pg_sleep(15);
ROLLBACK;
```

### 5B. Session B deactivation block

Run this while 5A is sleeping. It should wait for A’s venue lifecycle lock, then commit deactivation after A rolls back.

```sql
BEGIN;
SET LOCAL statement_timeout='40s'; SET LOCAL lock_timeout='20s'; SET LOCAL idle_in_transaction_session_timeout='5min'; SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claims',json_build_object('sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),'role','authenticated')::text,false);
SELECT public.superadmin_set_venue_active((SELECT id FROM public.venues WHERE slug='qa-concurrency-venue-20261210-a'),false);
SELECT pg_sleep(15);
COMMIT;
```

### 5C. Reverse ordering: Session B first

Run 5B first, then run the following Session A block while B sleeps. Each operation must fail with SQLSTATE `P0001`; the assertions reject unrelated errors and unexpected success. The exact prefixes are those raised by the deployed RPCs/triggers.

```sql
BEGIN;
SET LOCAL statement_timeout='40s'; SET LOCAL lock_timeout='20s'; SET LOCAL idle_in_transaction_session_timeout='5min'; SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claims',json_build_object('sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),'role','authenticated')::text,false);
DO $qa$
DECLARE v UUID; f UUID; paused UUID; active UUID; rel DATE; s text; m text;
BEGIN
  SELECT id INTO v FROM public.venues WHERE slug='qa-concurrency-venue-20261210-a';
  SELECT id INTO f FROM public.facilities WHERE venue_id=v AND name='Concurrency QA Futsal Court';
  SELECT id INTO paused FROM public.permanent_bookings WHERE venue_id=v AND notes='Concurrency QA paused fixture';
  SELECT id INTO active FROM public.permanent_bookings WHERE venue_id=v AND notes='Concurrency QA active fixture';
  SELECT booking_date INTO rel FROM public.bookings WHERE permanent_booking_id=active AND status='released' ORDER BY booking_date LIMIT 1;
  ASSERT v IS NOT NULL AND f IS NOT NULL AND paused IS NOT NULL AND active IS NOT NULL AND rel IS NOT NULL, 'lifecycle fixtures missing';
  BEGIN PERFORM public.create_admin_booking(f,'QA blocked booking','0770000012','Futsal',(now() at time zone 'Asia/Colombo')::date+14,'10:00','11:00','venue_admin_walkin',3000,'QA'); RAISE EXCEPTION 'booking unexpectedly succeeded'; EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS s=RETURNED_SQLSTATE,m=MESSAGE_TEXT; ASSERT s='P0001' AND m='Venue is currently inactive and not accepting reservations.',format('booking: %s %s',s,m); END;
  BEGIN PERFORM public.create_permanent_booking_series(f,'QA blocked series','0770000013','Futsal',extract(dow from ((now() at time zone 'Asia/Colombo')::date+21))::integer,'16:00','17:00',(now() at time zone 'Asia/Colombo')::date+21,(now() at time zone 'Asia/Colombo')::date+28,'QA'); RAISE EXCEPTION 'series unexpectedly succeeded'; EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS s=RETURNED_SQLSTATE,m=MESSAGE_TEXT; ASSERT s='P0001' AND m='Venue is currently inactive and not accepting recurring reservations.',format('series: %s %s',s,m); END;
  BEGIN PERFORM public.materialize_permanent_occurrences(active,7); RAISE EXCEPTION 'materialization unexpectedly succeeded'; EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS s=RETURNED_SQLSTATE,m=MESSAGE_TEXT; ASSERT s='P0001' AND m LIKE 'Cannot materialize occurrences: venue "%" is currently inactive.',format('materialize: %s %s',s,m); END;
  BEGIN PERFORM public.resume_permanent_booking_series(paused); RAISE EXCEPTION 'resume unexpectedly succeeded'; EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS s=RETURNED_SQLSTATE,m=MESSAGE_TEXT; ASSERT s='P0001' AND m LIKE 'Cannot resume recurring series: venue "%" is currently inactive.',format('resume: %s %s',s,m); END;
  BEGIN PERFORM public.unrelease_permanent_booking_occurrence(active,rel); RAISE EXCEPTION 'restore unexpectedly succeeded'; EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS s=RETURNED_SQLSTATE,m=MESSAGE_TEXT; ASSERT s='P0001' AND m='Venue is currently inactive and not accepting reservations.',format('restore: %s %s',s,m); END;
END
$qa$;
SELECT pg_sleep(15);
ROLLBACK;
```

After either lifecycle ordering, restore the dedicated venue before the next run:

```sql
BEGIN;
SET LOCAL statement_timeout='20s'; SET LOCAL lock_timeout='8s'; SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claims',json_build_object('sub',(SELECT id::text FROM public.profiles WHERE role='super_admin' ORDER BY created_at,id LIMIT 1),'role','authenticated')::text,false);
SELECT public.superadmin_set_venue_active((SELECT id FROM public.venues WHERE slug='qa-concurrency-venue-20261210-a'),true);
COMMIT;
```

The operation-first and reverse-order blocks intentionally use one transaction containing all five paths. This verifies the shared lifecycle lock and each inactive-state guard. If separate per-path timing is required, repeat the same two blocks with only one operation left in the `DO` block; do not remove the 15-second sleep or transaction-local claims.

## 6. Final state verification

Run after the venue has been reactivated. The transient operation-first records must have rolled back; the original paused and released fixtures must still exist.

```sql
SELECT v.slug, v.is_active,
       (SELECT count(*) FROM public.facilities f WHERE f.venue_id=v.id) AS facilities,
       (SELECT count(*) FROM public.bookings b WHERE b.venue_id=v.id) AS bookings,
       (SELECT count(*) FROM public.permanent_bookings p WHERE p.venue_id=v.id) AS series,
       (SELECT count(*) FROM public.permanent_bookings p WHERE p.venue_id=v.id AND p.notes='Concurrency QA transient series') AS transient_series,
       (SELECT count(*) FROM public.bookings b WHERE b.venue_id=v.id AND b.status='released') AS released_bookings
FROM public.venues v
WHERE v.slug='qa-concurrency-venue-20261210-a';
```

Expected: `is_active = true`, one facility, no `transient_series`, and at least one released booking. The paused fixture remains paused and the active fixture remains active. A failed assertion, timeout, or unexpected committed record invalidates the run; inspect before cleanup.

## 7. Consolidated final assertions and cleanup

Run [COURTLY_SUPER_ADMIN_VENUE_CONCURRENCY_CLEANUP.sql](./COURTLY_SUPER_ADMIN_VENUE_CONCURRENCY_CLEANUP.sql) only after Section 6 passes, using a database-owner/postgres SQL Editor connection. It is a single atomic transaction restricted to the three exact QA slugs. Before deletion it asserts the venue, facility, series and released-occurrence identities; verifies the deployed cleanup columns and relevant foreign keys; refuses deletion if subscriptions or unexpected records are present; and deletes in FK-safe order. It then performs post-commit zero-row verification.

If any assertion or statement fails, issue `ROLLBACK` in the same SQL Editor tab and investigate. Do not broaden the slug predicates or manually delete records.

## 8. Observed staging results

The completed staging run produced:

- advisory lock probe: 13.00 seconds;
- duplicate slug, A first: SQLSTATE `23505`, 13.40 seconds;
- duplicate slug, B first: SQLSTATE `23505`, 11.97 seconds;
- both duplicate slugs: exactly one committed venue each;
- operation-first deactivation: successful, 13.50 seconds;
- rollback verification: inactive venue, two series (one active and one paused), one released booking, zero transient bookings;
- deactivation-first: all five rejection assertions passed, 11.72 seconds.

The lifecycle result is valid shared-lock and guard evidence, but the five RPC paths were exercised inside one combined transaction per ordering. It is not five independent timing races. If path-specific contention evidence is required, repeat the operation blocks one path at a time before cleanup.

## 9. Interpretation and timeout handling

- `23505` on the losing duplicate-slug transaction is expected.
- Lifecycle calls started after a committed deactivation must fail with SQLSTATE `P0001` and the exact/prefix messages asserted in 5C.
- A lifecycle call started before deactivation may complete before the deactivation lock is acquired; its transaction is rolled back in the operation-first test, so the final records must be unchanged.
- A wait longer than 20 seconds is a failure/timeout, not a pass. If a tab appears stuck, cancel that statement, wait for the other tab to finish, then issue `ROLLBACK` in the stuck tab. Never close the browser tab while a transaction may remain open.
- Inspect `pg_stat_activity` for both PIDs and `wait_event_type='Lock'`. Two sequential successful runs are not concurrency evidence.

The staging migration order must already be complete before this guide is used: the original Batch 9B venue-management migration, then its hardening migration, then the recurring-booking lifecycle/materialization corrections that provide the RPCs named above. This guide does not apply migrations or execute any SQL automatically.
