-- ============================================================================
-- COURTLY STAGING-ONLY RUNTIME QA SCRIPT: Batch 8A-2 Permanent Bookings
-- ============================================================================
-- PURPOSE:
--   Verifies runtime PostgreSQL behavior of:
--     1. supabase/migrations/20261207192000_harden_permanent_booking_creation.sql
--     2. supabase/migrations/20261207200000_corrective_harden_permanent_booking_symmetry.sql
--   against the staging fixtures created by:
--     supabase/staging/COURTLY_STAGING_BOOTSTRAP.sql
--
-- HOW TO RUN IN SUPABASE STAGING SQL EDITOR (README):
--   1. Prerequisites:
--      - Run this ONLY on the separate staging Supabase project.
--      - Ensure COURTLY_STAGING_BOOTSTRAP.sql and both Batch 8A-2 migrations
--        have been applied.
--      - Ensure at least one real test user exists in Authentication -> Users
--        with a corresponding public.profiles row of role = 'super_admin'
--        (mandatory so both courtly-staging-arena and courtly-staging-24h
--        cross-midnight tests execute without skipping):
--          SELECT public.bootstrap_first_super_admin('<staging-admin-email>');
--   2. Open Supabase Dashboard -> SQL Editor -> New query.
--   3. Paste this entire script and click Run.
--   4. The script executes inside BEGIN ... ROLLBACK, stops immediately on the
--      first failed assertion, verifies no partial rows remain on failures,
--      and rolls back all synthetic QA records.
--   5. Concurrency note: Single-connection SQL Editor execution cannot test
--      simultaneous two-session FOR UPDATE blocking; test parallel sessions
--      separately via two psql clients or concurrent API calls.
-- ============================================================================

BEGIN;

DO $$
DECLARE
    v_venue1_id UUID;
    v_fac1_id UUID;
    v_venue2_id UUID;
    v_fac2_id UUID;
    v_admin_id UUID;

    v_today DATE := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    v_now_time TIME := (NOW() AT TIME ZONE 'Asia/Colombo')::TIME;
    v_fut_date DATE;
    v_fut_dow INTEGER;
    v_beyond_date DATE;
    v_sat_date DATE;
    v_sun_date DATE;
    v_mon_date DATE;
    v_tue_date DATE;

    v_res JSONB;
    v_perm_id UUID;
    v_perm2_id UUID;
    v_sat_perm_id UUID;
    v_tue_perm_id UUID;
    v_mat_count INTEGER;

    v_err_caught BOOLEAN;
    v_sqlstate TEXT;
    v_err_msg TEXT;
    v_before_cnt INTEGER;
    v_after_cnt INTEGER;
    v_before_bookings_cnt INTEGER;
    v_after_bookings_cnt INTEGER;
    v_is_avail BOOLEAN;
BEGIN
    RAISE NOTICE '=================================================================';
    RAISE NOTICE 'STARTING COURTLY BATCH 8A-2 STAGING RUNTIME QA';
    RAISE NOTICE '=================================================================';

    -- ------------------------------------------------------------------------
    -- TEST 01: Migration versions, staging fixtures, and mandatory super_admin
    -- ------------------------------------------------------------------------
    ASSERT EXISTS (
        SELECT 1 FROM public.schema_migrations
        WHERE version = '20261207192000_harden_permanent_booking_creation'
    ), 'TEST 01 FAILED: Migration 20261207192000_harden_permanent_booking_creation not applied.';

    ASSERT EXISTS (
        SELECT 1 FROM public.schema_migrations
        WHERE version = '20261207200000_corrective_harden_permanent_booking_symmetry'
    ), 'TEST 01 FAILED: Migration 20261207200000_corrective_harden_permanent_booking_symmetry not applied.';

    ASSERT NOT EXISTS (
        SELECT 1 FROM public.schema_migrations
        WHERE version = '20261206152743_overnight_bookings_batch1_canonical_timestamps'
    ), 'TEST 01 FAILED: Deferred overnight migration must not be applied in staging.';

    SELECT id INTO v_venue1_id FROM public.venues WHERE slug = 'courtly-staging-arena';
    ASSERT v_venue1_id IS NOT NULL, 'TEST 01 FAILED: Staging venue courtly-staging-arena not found.';

    SELECT id INTO v_fac1_id FROM public.facilities
    WHERE venue_id = v_venue1_id AND name = 'Staging Futsal Court A' AND buffer_minutes = 30;
    ASSERT v_fac1_id IS NOT NULL, 'TEST 01 FAILED: Staging Futsal Court A (30m buffer) not found.';

    SELECT id INTO v_venue2_id FROM public.venues WHERE slug = 'courtly-staging-24h';
    ASSERT v_venue2_id IS NOT NULL, 'TEST 01 FAILED: Staging venue courtly-staging-24h not found.';

    SELECT id INTO v_fac2_id FROM public.facilities
    WHERE venue_id = v_venue2_id AND name = 'Staging Midnight Court' AND buffer_minutes = 30;
    ASSERT v_fac2_id IS NOT NULL, 'TEST 01 FAILED: Staging Midnight Court (30m buffer) not found.';

    -- Require a real super_admin profile so all multi-venue & cross-midnight tests run
    SELECT id INTO v_admin_id
    FROM public.profiles
    WHERE role = 'super_admin'
    ORDER BY created_at ASC
    LIMIT 1;

    IF v_admin_id IS NULL THEN
        RAISE EXCEPTION 'PREREQUISITE MISSING: A staging super_admin profile is mandatory. Create a user in Authentication -> Users and run SELECT public.bootstrap_first_super_admin(''<email>''); before running QA.';
    END IF;

    -- Establish authenticated JWT context (no service_role bypass)
    EXECUTE 'SET LOCAL ROLE authenticated';
    PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', v_admin_id, 'role', 'authenticated')::text,
        true
    );

    ASSERT current_user = 'authenticated',
        format('TEST 01 FAILED: Expected current_user = authenticated, got %s.', current_user);
    ASSERT auth.uid() = v_admin_id,
        format('TEST 01 FAILED: auth.uid() (%s) does not match test profile (%s).', auth.uid(), v_admin_id);
    ASSERT auth.role() = 'authenticated',
        format('TEST 01 FAILED: Expected auth.role() = authenticated (no service_role bypass), got %s.', auth.role());
    ASSERT EXISTS (
        SELECT 1 FROM public.profiles
        WHERE id = auth.uid() AND role = 'super_admin'
    ), 'TEST 01 FAILED: Authenticated profile is not authorized as super_admin.';

    RAISE NOTICE '[TEST 01] PASSED: Pre-flight and authenticated context verified (uid=%).', auth.uid();

    -- Relative Asia/Colombo future dates
    v_fut_date := v_today + 7;
    v_fut_dow := EXTRACT(DOW FROM v_fut_date)::INTEGER;
    v_beyond_date := v_fut_date + 70; -- 10 weeks out (beyond 60-day materialization horizon)

    -- ------------------------------------------------------------------------
    -- TEST 02: Valid permanent series creation & materialization
    -- ------------------------------------------------------------------------
    v_res := public.create_permanent_booking_series(
        v_fac1_id,
        'QA Synthetic Player 1',
        '0771112233',
        'Futsal',
        v_fut_dow,
        '18:00:00'::TIME,
        '19:00:00'::TIME,
        v_fut_date,
        v_fut_date + 21,
        'QA Test 02'
    );
    v_perm_id := (v_res->>'id')::UUID;
    ASSERT v_perm_id IS NOT NULL, 'TEST 02 FAILED: Returned permanent series id is NULL.';
    ASSERT (v_res->>'series_ref') LIKE 'PERM-%', 'TEST 02 FAILED: Unexpected series_ref format.';
    ASSERT (v_res->>'price_per_occurrence')::NUMERIC = 3000.00, 'TEST 02 FAILED: Authoritative pricing mismatch.';

    SELECT COUNT(*) INTO v_mat_count
    FROM public.bookings
    WHERE permanent_booking_id = v_perm_id
      AND reservation_type = 'permanent_instance'
      AND status = 'confirmed';
    ASSERT v_mat_count = 4, format('TEST 02 FAILED: Expected 4 materialized occurrences, got %s.', v_mat_count);
    RAISE NOTICE '[TEST 02] PASSED: Created series % with 4 materialized occurrences.', v_res->>'series_ref';

    -- ------------------------------------------------------------------------
    -- TEST 03: Reject overlapping permanent series (30-min buffer violation)
    -- ------------------------------------------------------------------------
    SELECT COUNT(*) INTO v_before_cnt FROM public.permanent_bookings WHERE facility_id = v_fac1_id;
    SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;
    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_fac1_id,
            'QA Overlap Player',
            '0772223344',
            'Futsal',
            v_fut_dow,
            '19:00:00'::TIME,
            '20:00:00'::TIME,
            v_fut_date,
            v_fut_date + 21,
            'Should fail 30m buffer'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 03 FAILED: Adjacent 19:00-20:00 series was allowed despite 30m buffer!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%overlaps with existing active recurring series%',
        format('TEST 03 FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);

    SELECT COUNT(*) INTO v_after_cnt FROM public.permanent_bookings WHERE facility_id = v_fac1_id;
    SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;
    ASSERT v_after_cnt = v_before_cnt AND v_after_bookings_cnt = v_before_bookings_cnt,
        'TEST 03 FAILED: Failed creation left partial permanent_bookings or bookings rows.';
    RAISE NOTICE '[TEST 03] PASSED: Buffer-conflicting permanent series rejected cleanly.';

    -- ------------------------------------------------------------------------
    -- TEST 04: Normal booking vs unmaterialized permanent series (>60 days)
    -- ------------------------------------------------------------------------
    v_res := public.create_permanent_booking_series(
        v_fac1_id,
        'QA Horizon Player',
        '0773334455',
        'Futsal',
        v_fut_dow,
        '10:00:00'::TIME,
        '11:00:00'::TIME,
        v_fut_date,
        NULL,
        'Open-ended for >60d horizon test'
    );
    v_perm2_id := (v_res->>'id')::UUID;

    ASSERT NOT EXISTS (
        SELECT 1 FROM public.bookings
        WHERE permanent_booking_id = v_perm2_id AND booking_date = v_beyond_date
    ), 'TEST 04 FAILED: Day +70 should not be materialized yet.';

    SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;

    -- Before series (09:00-10:00 -> buffered 09:00-10:30 overlaps 10:00-11:30)
    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_admin_booking(
            v_fac1_id, 'QA Normal Before', '0774445566', 'Futsal',
            v_beyond_date, '09:00:00'::TIME, '10:00:00'::TIME
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 04 FAILED: Normal booking 09:00-10:00 bypassed >60d recurring buffer!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%reserved by a recurring permanent booking%',
        format('TEST 04 FAILED: Unexpected error on before-series booking (%s): %s', v_sqlstate, v_err_msg);

    -- After series (11:00-12:00 overlaps 10:00-11:30 buffer)
    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_admin_booking(
            v_fac1_id, 'QA Normal After', '0774445566', 'Futsal',
            v_beyond_date, '11:00:00'::TIME, '12:00:00'::TIME
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 04 FAILED: Normal booking 11:00-12:00 bypassed >60d recurring buffer!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%reserved by a recurring permanent booking%',
        format('TEST 04 FAILED: Unexpected error on after-series booking (%s): %s', v_sqlstate, v_err_msg);

    SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;
    ASSERT v_after_bookings_cnt = v_before_bookings_cnt,
        'TEST 04 FAILED: Rejected normal bookings left partial booking rows.';

    -- get_facility_slot_availability() returns 30-min candidate rows (v_open_min..v_close_min-30 BY 30).
    -- Verify candidate rows exist before asserting is_available:
    -- 11:00 ([11:00, 12:00) buffered) overlaps [10:00, 11:30) -> FALSE
    -- 11:30 ([11:30, 12:30) buffered) is disjoint from [10:00, 11:30) -> TRUE
    SELECT is_available INTO v_is_avail
    FROM public.get_facility_slot_availability(v_fac1_id, v_beyond_date)
    WHERE slot_time = '11:00';
    ASSERT FOUND, 'TEST 04 FAILED: Candidate slot 11:00 not returned by get_facility_slot_availability.';
    ASSERT v_is_avail = FALSE, 'TEST 04 FAILED: Availability advertised 11:00 despite 30m buffer.';

    SELECT is_available INTO v_is_avail
    FROM public.get_facility_slot_availability(v_fac1_id, v_beyond_date)
    WHERE slot_time = '11:30';
    ASSERT FOUND, 'TEST 04 FAILED: Candidate slot 11:30 not returned by get_facility_slot_availability.';
    ASSERT v_is_avail = TRUE, 'TEST 04 FAILED: Availability blocked valid 11:30 slot.';

    -- Disjoint booking at 11:30-12:30 (60m matching slot_duration_minutes) must succeed
    PERFORM public.create_admin_booking(
        v_fac1_id, 'QA Normal Disjoint', '0774445566', 'Futsal',
        v_beyond_date, '11:30:00'::TIME, '12:30:00'::TIME
    );
    RAISE NOTICE '[TEST 04] PASSED: >60d buffer symmetry verified in both directions.';

    -- ------------------------------------------------------------------------
    -- TEST 05: Reverse conflict (normal booking first -> conflicting series)
    -- ------------------------------------------------------------------------
    -- 5A: Same-day buffer conflict (existing normal 14:00-15:00 vs new 15:00-16:00 series)
    PERFORM public.create_admin_booking(
        v_fac1_id, 'QA Existing Normal', '0774445599', 'Futsal',
        v_fut_date, '14:00:00'::TIME, '15:00:00'::TIME
    );

    SELECT COUNT(*) INTO v_before_cnt FROM public.permanent_bookings WHERE facility_id = v_fac1_id;
    SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;
    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_fac1_id, 'QA Conflict Normal', '0774445500', 'Futsal',
            v_fut_dow, '15:00:00'::TIME, '16:00:00'::TIME,
            v_fut_date, v_fut_date + 14, 'Conflicts with 14:00-15:00 + 30m buffer'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 05A FAILED: Series 15:00-16:00 allowed despite existing 14:00-15:00 + 30m buffer!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%conflicts with existing booking%',
        format('TEST 05A FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);
    SELECT COUNT(*) INTO v_after_cnt FROM public.permanent_bookings WHERE facility_id = v_fac1_id;
    SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;
    ASSERT v_after_cnt = v_before_cnt AND v_after_bookings_cnt = v_before_bookings_cnt,
        'TEST 05A FAILED: Failed series creation left partial permanent_bookings or bookings rows.';

    -- 5B: Cross-midnight normal Sat 23:00-00:00 booking -> Sun 00:00-01:00 series rejected
    v_sat_date := v_today + 7 + ((6 - EXTRACT(DOW FROM (v_today + 7))::INTEGER + 7) % 7);
    v_sun_date := v_sat_date + 1;
    v_mon_date := v_sun_date + 1;
    v_tue_date := v_mon_date + 1;

    PERFORM public.create_admin_booking(
        v_fac2_id, 'QA Sat Normal Midnight', '0775556611', 'Badminton',
        v_sat_date, '23:00:00'::TIME, '00:00:00'::TIME
    );

    SELECT COUNT(*) INTO v_before_cnt FROM public.permanent_bookings WHERE facility_id = v_fac2_id;
    SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac2_id;
    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_fac2_id, 'QA Sun After Normal', '0775556622', 'Badminton',
            0, '00:00:00'::TIME, '01:00:00'::TIME,
            v_sun_date, v_sun_date + 14, 'Should fail Sat normal 00:00 spillover'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 05B FAILED: Sun 00:00-01:00 series allowed despite Sat 23:00-00:00 normal booking!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%conflicts with existing booking%',
        format('TEST 05B FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);
    SELECT COUNT(*) INTO v_after_cnt FROM public.permanent_bookings WHERE facility_id = v_fac2_id;
    SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac2_id;
    ASSERT v_after_cnt = v_before_cnt AND v_after_bookings_cnt = v_before_bookings_cnt,
        'TEST 05B FAILED: Failed series creation left partial permanent_bookings or bookings rows.';

    -- 5B-REV: Reverse cross-midnight normal Sun 00:00-01:00 booking -> Sat 23:00-00:00 series rejected
    -- (Uses +7 day offset so it does not overlap 5B's Sat/Sun test dates)
    PERFORM public.create_admin_booking(
        v_fac2_id, 'QA Sun Normal Midnight', '0775556633', 'Badminton',
        v_sun_date + 7, '00:00:00'::TIME, '01:00:00'::TIME
    );

    SELECT COUNT(*) INTO v_before_cnt FROM public.permanent_bookings WHERE facility_id = v_fac2_id;
    SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac2_id;
    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_fac2_id, 'QA Sat Before Sun Normal', '0775556644', 'Badminton',
            6, '23:00:00'::TIME, '00:00:00'::TIME,
            v_sat_date + 7, v_sat_date + 21, 'Should fail reverse Sun 00:00-01:00 normal booking conflict'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 05B-REV FAILED: Sat 23:00-00:00 series allowed despite Sun 00:00-01:00 normal booking!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%conflicts with existing booking%',
        format('TEST 05B-REV FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);
    SELECT COUNT(*) INTO v_after_cnt FROM public.permanent_bookings WHERE facility_id = v_fac2_id;
    SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac2_id;
    ASSERT v_after_cnt = v_before_cnt AND v_after_bookings_cnt = v_before_bookings_cnt,
        'TEST 05B-REV FAILED: Failed series creation left partial permanent_bookings or bookings rows.';

    -- 5C: Adjacent-weekday cross-midnight series vs series (both directions)
    -- Forward: Thu 23:00-00:00 series created first -> Fri 00:00-01:00 series rejected
    v_res := public.create_permanent_booking_series(
        v_fac2_id, 'QA Thu Midnight', '0775556677', 'Badminton',
        4, '23:00:00'::TIME, '00:00:00'::TIME,
        v_today + 7 + ((4 - EXTRACT(DOW FROM (v_today + 7))::INTEGER + 7) % 7),
        v_today + 21 + ((4 - EXTRACT(DOW FROM (v_today + 7))::INTEGER + 7) % 7),
        'Thu midnight'
    );
    v_sat_perm_id := (v_res->>'id')::UUID;

    SELECT COUNT(*) INTO v_before_cnt FROM public.permanent_bookings WHERE facility_id = v_fac2_id;
    SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac2_id;
    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_fac2_id, 'QA Fri Midnight', '0775556688', 'Badminton',
            5, '00:00:00'::TIME, '01:00:00'::TIME,
            v_today + 7 + ((4 - EXTRACT(DOW FROM (v_today + 7))::INTEGER + 7) % 7) + 1,
            v_today + 21 + ((4 - EXTRACT(DOW FROM (v_today + 7))::INTEGER + 7) % 7) + 1,
            'Should fail Thu 00:00 + 30m buffer'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 05C FAILED: Fri 00:00-01:00 allowed despite Thu 23:00-00:00 + 30m buffer!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%overlaps with existing active recurring series%',
        format('TEST 05C FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);
    SELECT COUNT(*) INTO v_after_cnt FROM public.permanent_bookings WHERE facility_id = v_fac2_id;
    SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac2_id;
    ASSERT v_after_cnt = v_before_cnt AND v_after_bookings_cnt = v_before_bookings_cnt,
        'TEST 05C FAILED: Failed series creation left partial permanent_bookings or bookings rows.';

    -- Reverse: Tue 00:00-01:00 series created first -> Mon 23:00-00:00 series rejected
    v_res := public.create_permanent_booking_series(
        v_fac2_id, 'QA Tue Midnight', '0775556699', 'Badminton',
        2, '00:00:00'::TIME, '01:00:00'::TIME, v_tue_date, v_tue_date + 14, 'Tue midnight'
    );
    v_tue_perm_id := (v_res->>'id')::UUID;

    SELECT COUNT(*) INTO v_before_cnt FROM public.permanent_bookings WHERE facility_id = v_fac2_id;
    SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac2_id;
    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_fac2_id, 'QA Mon Midnight', '0775556600', 'Badminton',
            1, '23:00:00'::TIME, '00:00:00'::TIME, v_mon_date, v_mon_date + 14, 'Should fail reverse'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 05C-REV FAILED: Reverse Mon 23:00-00:00 allowed despite Tue 00:00-01:00!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%overlaps with existing active recurring series%',
        format('TEST 05C-REV FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);
    SELECT COUNT(*) INTO v_after_cnt FROM public.permanent_bookings WHERE facility_id = v_fac2_id;
    SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac2_id;
    ASSERT v_after_cnt = v_before_cnt AND v_after_bookings_cnt = v_before_bookings_cnt,
        'TEST 05C-REV FAILED: Failed series creation left partial permanent_bookings or bookings rows.';
    RAISE NOTICE '[TEST 05] PASSED: Reverse normal->series and cross-midnight series conflicts verified.';

    -- ------------------------------------------------------------------------
    -- TEST 06: Release, availability after release, and unrelease (reclaim)
    -- ------------------------------------------------------------------------
    SELECT is_available INTO v_is_avail
    FROM public.get_facility_slot_availability(v_fac1_id, v_fut_date)
    WHERE slot_time = '18:00';
    ASSERT FOUND, 'TEST 06 FAILED: Candidate slot 18:00 not returned.';
    ASSERT v_is_avail = FALSE, 'TEST 06 FAILED: 18:00 should be unavailable before release.';

    PERFORM public.release_permanent_booking_occurrence(v_perm_id, v_fut_date, 'QA release test');

    SELECT is_available INTO v_is_avail
    FROM public.get_facility_slot_availability(v_fac1_id, v_fut_date)
    WHERE slot_time = '18:00';
    ASSERT FOUND, 'TEST 06 FAILED: Candidate slot 18:00 not returned after release.';
    ASSERT v_is_avail = TRUE, 'TEST 06 FAILED: 18:00 should become available after release.';

    PERFORM public.unrelease_permanent_booking_occurrence(v_perm_id, v_fut_date);

    SELECT is_available INTO v_is_avail
    FROM public.get_facility_slot_availability(v_fac1_id, v_fut_date)
    WHERE slot_time = '18:00';
    ASSERT FOUND, 'TEST 06 FAILED: Candidate slot 18:00 not returned after unrelease.';
    ASSERT v_is_avail = FALSE, 'TEST 06 FAILED: 18:00 should be unavailable again after unrelease.';
    RAISE NOTICE '[TEST 06] PASSED: Release, availability toggle, and unrelease verified.';

    -- ------------------------------------------------------------------------
    -- TEST 07: Same-day past-time rejection (when current Colombo time >= 06:30)
    -- ------------------------------------------------------------------------
    IF v_now_time >= '06:30:00'::TIME THEN
        SELECT COUNT(*) INTO v_before_cnt FROM public.permanent_bookings WHERE facility_id = v_fac1_id;
        SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;
        v_err_caught := FALSE;
        v_sqlstate := NULL;
        v_err_msg := NULL;
        BEGIN
            PERFORM public.create_permanent_booking_series(
                v_fac1_id, 'QA Past Time', '0776667788', 'Futsal',
                EXTRACT(DOW FROM v_today)::INTEGER,
                '06:00:00'::TIME, '07:00:00'::TIME,
                v_today, v_today + 7, 'Should fail past start'
            );
        EXCEPTION WHEN OTHERS THEN
            v_err_caught := TRUE;
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
        END;
        ASSERT v_err_caught = TRUE, 'TEST 07 FAILED: Same-day already-started recurring series was allowed!';
        ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%has already started%',
            format('TEST 07 FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);
        SELECT COUNT(*) INTO v_after_cnt FROM public.permanent_bookings WHERE facility_id = v_fac1_id;
        SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;
        ASSERT v_after_cnt = v_before_cnt AND v_after_bookings_cnt = v_before_bookings_cnt,
            'TEST 07 FAILED: Rejected past-time series left partial permanent_bookings or bookings rows.';
        RAISE NOTICE '[TEST 07] PASSED: Same-day past-time recurring creation rejected.';
    ELSE
        RAISE NOTICE '[TEST 07] SKIPPED: Current Asia/Colombo time (%) is before 06:30.', v_now_time;
    END IF;

    -- ------------------------------------------------------------------------
    -- TEST 08: Operating-hours validation (06:00-23:00 on courtly-staging-arena)
    -- ------------------------------------------------------------------------
    SELECT COUNT(*) INTO v_before_cnt FROM public.permanent_bookings WHERE facility_id = v_fac1_id;
    SELECT COUNT(*) INTO v_before_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;

    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_fac1_id, 'QA Early Hours', '0777778899', 'Futsal',
            v_fut_dow, '05:00:00'::TIME, '06:00:00'::TIME,
            v_fut_date, v_fut_date + 7, 'Before opening_time'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 08A FAILED: Series before opening_time was allowed!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%earlier than venue opening time%',
        format('TEST 08A FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);

    v_err_caught := FALSE;
    v_sqlstate := NULL;
    v_err_msg := NULL;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_fac1_id, 'QA Midnight Close', '0777778899', 'Futsal',
            v_fut_dow, '22:00:00'::TIME, '00:00:00'::TIME,
            v_fut_date, v_fut_date + 7, 'After closing_time 23:00'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 08B FAILED: Series ending at 00:00 on 23:00-closing venue was allowed!';
    ASSERT v_sqlstate = 'P0001' AND v_err_msg LIKE '%later than venue closing time%',
        format('TEST 08B FAILED: Unexpected error (%s): %s', v_sqlstate, v_err_msg);

    SELECT COUNT(*) INTO v_after_cnt FROM public.permanent_bookings WHERE facility_id = v_fac1_id;
    SELECT COUNT(*) INTO v_after_bookings_cnt FROM public.bookings WHERE facility_id = v_fac1_id;
    ASSERT v_after_cnt = v_before_cnt AND v_after_bookings_cnt = v_before_bookings_cnt,
        'TEST 08 FAILED: Rejected operating-hours series left partial permanent_bookings or bookings rows.';
    RAISE NOTICE '[TEST 08] PASSED: Operating-hours boundaries enforced.';

    -- ------------------------------------------------------------------------
    -- TEST 09: Idempotent re-materialization
    -- ------------------------------------------------------------------------
    v_mat_count := public.materialize_permanent_occurrences(v_perm_id, 60);
    ASSERT v_mat_count = 0, format('TEST 09 FAILED: Expected 0 new rows on idempotent materialize, got %s.', v_mat_count);
    RAISE NOTICE '[TEST 09] PASSED: Idempotent materialization returned 0.';

    -- Restore role cleanly before ROLLBACK
    EXECUTE 'RESET ROLE';
    ASSERT current_user <> 'authenticated', 'Role restoration failed before rollback.';
    RAISE NOTICE '=================================================================';
    RAISE NOTICE 'ALL STAGING RUNTIME QA CHECKS PASSED (ROLLING BACK TEST DATA)';
    RAISE NOTICE '=================================================================';
END $$;

ROLLBACK;
