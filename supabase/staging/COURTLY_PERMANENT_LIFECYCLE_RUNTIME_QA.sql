-- ============================================================================
-- COURTLY STAGING-ONLY RUNTIME QA SCRIPT: Batch 8A-3 Lifecycle & Pause Tracking
-- ============================================================================
-- PURPOSE:
--   Verifies runtime PostgreSQL behavior of:
--     supabase/migrations/20261207210000_permanent_booking_lifecycle_rpcs.sql
--   covering Scenarios A-G:
--     A. Independently cancelled occurrence before pause -> stays cancelled
--     B. Confirmed occurrence cancelled by pause -> restored on resume
--     C. Customer-released occurrence -> stays released
--     D. Customer/admin booking during pause -> stays confirmed on resume
--     E. Resume retry after exclusion conflict -> tracking row preserved & retried
--     F. Repeated pause/resume calls -> strict state guards, zero duplicates
--     G. Entire series cancellation -> does not restore pause-tracked rows
--
-- PREREQUISITES:
--   - Staging bootstrap + Batch 8A-2 migrations + 20261207210000 applied.
--   - A real super_admin profile in public.profiles.
--   - Runs inside BEGIN ... ROLLBACK (zero persistent test data).
-- ============================================================================

BEGIN;

DO $$
DECLARE
    v_venue1_id UUID;
    v_fac1_id UUID;
    v_admin_id UUID;

    v_today DATE := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    v_d1 DATE := v_today + 7;
    v_d2 DATE := v_today + 14;
    v_d3 DATE := v_today + 21;
    v_d4 DATE := v_today + 28;
    v_dow INTEGER := EXTRACT(DOW FROM (v_today + 7))::INTEGER;

    v_res JSONB;
    v_perm_id UUID;
    v_perm2_id UUID;
    v_b_indep_id UUID;
    v_b_pause_id UUID;
    v_b_rel_id UUID;
    v_b_slot4_id UUID;
    v_cust_booking_id UUID;

    v_err_caught BOOLEAN;
    v_sqlstate TEXT;
    v_err_msg TEXT;
    v_cnt INTEGER;
    v_status booking_status;
BEGIN
    RAISE NOTICE '=================================================================';
    RAISE NOTICE 'STARTING COURTLY BATCH 8A-3 LIFECYCLE STAGING RUNTIME QA';
    RAISE NOTICE '=================================================================';

    ASSERT EXISTS (
        SELECT 1 FROM public.schema_migrations
        WHERE version = '20261207210000_permanent_booking_lifecycle_rpcs'
    ), 'TEST 00 FAILED: Migration 20261207210000_permanent_booking_lifecycle_rpcs not applied.';

    SELECT id INTO v_venue1_id FROM public.venues WHERE slug = 'courtly-staging-arena';
    ASSERT v_venue1_id IS NOT NULL, 'TEST 00 FAILED: Staging venue courtly-staging-arena not found.';

    SELECT id INTO v_fac1_id FROM public.facilities
    WHERE venue_id = v_venue1_id AND name = 'Staging Futsal Court A';
    ASSERT v_fac1_id IS NOT NULL, 'TEST 00 FAILED: Staging Futsal Court A not found.';

    SELECT id INTO v_admin_id FROM public.profiles WHERE role = 'super_admin' ORDER BY created_at ASC LIMIT 1;
    IF v_admin_id IS NULL THEN
        RAISE EXCEPTION 'PREREQUISITE MISSING: A staging super_admin profile is mandatory.';
    END IF;

    EXECUTE 'SET LOCAL ROLE authenticated';
    PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id, 'role', 'authenticated')::text, true);

    ASSERT current_user = 'authenticated' AND auth.uid() = v_admin_id AND auth.role() = 'authenticated',
        'TEST 00 FAILED: Authenticated context assertion failed.';

    -- Create 4-week recurring series (d1, d2, d3, d4)
    v_res := public.create_permanent_booking_series(
        v_fac1_id, 'QA Lifecycle Series', '0771110000', 'Futsal',
        v_dow, '16:00:00'::TIME, '17:00:00'::TIME, v_d1, v_d4, 'Lifecycle QA'
    );
    v_perm_id := (v_res->>'id')::UUID;

    SELECT id INTO v_b_indep_id FROM public.bookings WHERE permanent_booking_id = v_perm_id AND booking_date = v_d1;
    SELECT id INTO v_b_pause_id FROM public.bookings WHERE permanent_booking_id = v_perm_id AND booking_date = v_d2;
    SELECT id INTO v_b_rel_id   FROM public.bookings WHERE permanent_booking_id = v_perm_id AND booking_date = v_d3;
    SELECT id INTO v_b_slot4_id FROM public.bookings WHERE permanent_booking_id = v_perm_id AND booking_date = v_d4;
    ASSERT v_b_indep_id IS NOT NULL AND v_b_pause_id IS NOT NULL AND v_b_rel_id IS NOT NULL AND v_b_slot4_id IS NOT NULL,
        'TEST 00 FAILED: Expected 4 materialized occurrences.';

    -- Scenario A setup: Independently cancel d1 BEFORE pause
    PERFORM public.cancel_booking(v_b_indep_id, 'Independent pre-pause cancellation');
    -- Scenario C setup: Release d3 BEFORE pause
    PERFORM public.release_permanent_booking_occurrence(v_perm_id, v_d3, 'Released before pause');

    -- Pause the series: should cancel & track ONLY d2 and d4 (2 occurrences)
    v_res := public.pause_permanent_booking_series(v_perm_id, 'QA pause');
    ASSERT (v_res->>'cancelled_occurrences')::INTEGER = 2,
        format('SCENARIO B FAILED: Expected 2 cancelled occurrences on pause, got %s.', v_res->>'cancelled_occurrences');

    ASSERT NOT EXISTS (
        SELECT 1 FROM public.permanent_booking_pause_cancellations WHERE booking_id IN (v_b_indep_id, v_b_rel_id)
    ), 'SCENARIO A/C FAILED: Independently cancelled or released occurrence must not be pause-tracked.';

    SELECT COUNT(*) INTO v_cnt FROM public.permanent_booking_pause_cancellations
    WHERE booking_id IN (v_b_pause_id, v_b_slot4_id);
    ASSERT v_cnt = 2, 'SCENARIO B FAILED: Expected 2 pause-tracking rows for d2 and d4.';

    -- Scenario F1: Repeated pause on already-paused series must fail
    v_err_caught := FALSE;
    BEGIN
        PERFORM public.pause_permanent_booking_series(v_perm_id, 'Double pause');
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught AND v_sqlstate = 'P0001' AND v_err_msg LIKE '%Only active series can be paused%',
        format('SCENARIO F1 FAILED: Unexpected double-pause result (%s): %s', v_sqlstate, v_err_msg);

    -- Scenario D setup: Book freed slot d4 while series is paused
    v_res := public.create_admin_booking(
        v_fac1_id, 'QA Customer During Pause', '0772220000', 'Futsal',
        v_d4, '16:00:00'::TIME, '17:00:00'::TIME
    );
    v_cust_booking_id := (v_res->>'id')::UUID;

    -- Resume the series:
    --   - d1 (independent cancel) MUST stay cancelled
    --   - d2 (pause-cancelled) MUST become confirmed and lose tracking row
    --   - d3 (released) MUST stay released
    --   - d4 (customer booked during pause) MUST stay cancelled, customer booking stays confirmed, tracking row preserved!
    v_res := public.resume_permanent_booking_series(v_perm_id);
    ASSERT (v_res->>'reactivated_occurrences')::INTEGER = 1,
        format('SCENARIO B/D FAILED: Expected 1 reactivated occurrence (d2 only), got %s.', v_res->>'reactivated_occurrences');

    SELECT status INTO v_status FROM public.bookings WHERE id = v_b_indep_id;
    ASSERT v_status = 'cancelled', 'SCENARIO A FAILED: Independently cancelled d1 was wrongly reactivated!';

    SELECT status INTO v_status FROM public.bookings WHERE id = v_b_pause_id;
    ASSERT v_status = 'confirmed', 'SCENARIO B FAILED: Pause-cancelled d2 was not restored on resume!';
    ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_pause_cancellations WHERE booking_id = v_b_pause_id),
        'SCENARIO B FAILED: Tracking row for d2 was not cleaned up after reactivation.';

    SELECT status INTO v_status FROM public.bookings WHERE id = v_b_rel_id;
    ASSERT v_status = 'released', 'SCENARIO C FAILED: Customer-released d3 was altered!';

    SELECT status INTO v_status FROM public.bookings WHERE id = v_cust_booking_id;
    ASSERT v_status = 'confirmed', 'SCENARIO D FAILED: Customer booking on d4 was displaced!';
    SELECT status INTO v_status FROM public.bookings WHERE id = v_b_slot4_id;
    ASSERT v_status = 'cancelled', 'SCENARIO D FAILED: Conflicting d4 series row should remain cancelled!';

    -- Scenario E: Tracking row for d4 must still exist after exclusion_violation;
    -- cancel customer booking, pause & resume again -> d4 must now restore cleanly!
    ASSERT EXISTS (SELECT 1 FROM public.permanent_booking_pause_cancellations WHERE booking_id = v_b_slot4_id),
        'SCENARIO E FAILED: Tracking row for d4 was lost after exclusion conflict!';

    PERFORM public.cancel_booking(v_cust_booking_id, 'Customer cancelled slot d4');
    PERFORM public.pause_permanent_booking_series(v_perm_id, 'Pause before retry');
    v_res := public.resume_permanent_booking_series(v_perm_id);
    SELECT status INTO v_status FROM public.bookings WHERE id = v_b_slot4_id;
    ASSERT v_status = 'confirmed', 'SCENARIO E FAILED: d4 was not restored on resume retry after conflict cleared!';
    ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_pause_cancellations WHERE permanent_booking_id = v_perm_id),
        'SCENARIO E FAILED: Expected zero remaining tracking rows after clean resume.';

    -- Scenario F2: Repeated resume on already-active series must fail
    v_err_caught := FALSE;
    BEGIN
        PERFORM public.resume_permanent_booking_series(v_perm_id);
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
    END;
    ASSERT v_err_caught AND v_sqlstate = 'P0001' AND v_err_msg LIKE '%Only paused series can be resumed%',
        format('SCENARIO F2 FAILED: Unexpected double-resume result (%s): %s', v_sqlstate, v_err_msg);

    -- Scenario G: Cancel entire paused series -> clears tracking & does NOT restore occurrences
    v_res := public.create_permanent_booking_series(
        v_fac1_id, 'QA Cancel Paused Series', '0773330000', 'Futsal',
        v_dow, '18:00:00'::TIME, '19:00:00'::TIME, v_d1, v_d2, 'Cancel QA'
    );
    v_perm2_id := (v_res->>'id')::UUID;
    PERFORM public.pause_permanent_booking_series(v_perm2_id, 'Pause before full cancel');
    ASSERT EXISTS (SELECT 1 FROM public.permanent_booking_pause_cancellations WHERE permanent_booking_id = v_perm2_id),
        'SCENARIO G SETUP FAILED: Expected tracking rows before cancel.';

    v_res := public.cancel_permanent_booking_series(v_perm2_id, 'Series ended');
    ASSERT (v_res->'series'->>'status') = 'cancelled', 'SCENARIO G FAILED: Series status not cancelled.';
    ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_pause_cancellations WHERE permanent_booking_id = v_perm2_id),
        'SCENARIO G FAILED: Pause tracking rows were not cleared on series cancellation.';
    ASSERT NOT EXISTS (
        SELECT 1 FROM public.bookings WHERE permanent_booking_id = v_perm2_id AND status = 'confirmed'
    ), 'SCENARIO G FAILED: Confirmed occurrences remain after series cancellation.';

    -- Idempotent second cancel
    v_res := public.cancel_permanent_booking_series(v_perm2_id, 'Repeat cancel');
    ASSERT (v_res->>'cancelled_occurrences')::INTEGER = 0, 'SCENARIO G FAILED: Repeat cancel should affect 0 rows.';

    EXECUTE 'RESET ROLE';
    ASSERT current_user <> 'authenticated', 'Role restoration failed before rollback.';
    RAISE NOTICE '=================================================================';
    RAISE NOTICE 'ALL BATCH 8A-3 LIFECYCLE QA SCENARIOS (A-G) PASSED (ROLLING BACK)';
    RAISE NOTICE '=================================================================';
END $$;

ROLLBACK;

