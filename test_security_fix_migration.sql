-- ============================================================================
-- COURTLY PLATFORM — SECURITY FIX REGRESSION TEST SUITE
-- Target: PostgreSQL 15+ / Supabase SQL Editor (after COURTLY_SECURITY_FIX_MIGRATION.sql)
-- Safety: Enclosed in BEGIN ... ROLLBACK to prevent any persistent database changes
-- ============================================================================

BEGIN;

DO $$
DECLARE
    v_super_admin_id UUID := gen_random_uuid();
    v_venue_a_admin_id UUID := gen_random_uuid();
    v_venue_b_admin_id UUID := gen_random_uuid();
    v_customer_a_id UUID := gen_random_uuid();
    v_customer_b_id UUID := gen_random_uuid();

    v_venue_a_id UUID;
    v_venue_b_id UUID;
    v_fac_a_id UUID;
    v_fac_b_id UUID;

    v_booking_cust_a_id UUID;
    v_booking_venue_b_id UUID;
    v_booking_pay_a_id UUID;
    v_perm_a_id UUID;
    v_perm_b_id UUID;

    v_future_date DATE := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE + 5;
    v_release_date DATE;
    v_res JSONB;
    v_mat_count INTEGER;
    v_err_caught BOOLEAN;
BEGIN
    RAISE NOTICE '=================================================================';
    RAISE NOTICE 'STARTING COURTLY SECURITY FIX REGRESSION SUITE';
    RAISE NOTICE '=================================================================';

    -- ------------------------------------------------------------------------
    -- SETUP: Temporary Auth Users, Profiles, Venues, Facilities, Bookings
    -- (Works whether or not a permanent super_admin already exists)
    -- ------------------------------------------------------------------------
    BEGIN
        INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
            (v_super_admin_id, 'sec-super@courtly.lk', '{"full_name": "Sec Super Admin"}'::jsonb),
            (v_venue_a_admin_id, 'sec-va@courtly.lk', '{"full_name": "Sec Venue A Admin"}'::jsonb),
            (v_venue_b_admin_id, 'sec-vb@courtly.lk', '{"full_name": "Sec Venue B Admin"}'::jsonb),
            (v_customer_a_id, 'sec-ca@courtly.lk', '{"full_name": "Sec Customer A"}'::jsonb),
            (v_customer_b_id, 'sec-cb@courtly.lk', '{"full_name": "Sec Customer B"}'::jsonb);
    EXCEPTION WHEN undefined_table THEN
        INSERT INTO public.profiles (id, full_name, role, venue_id) VALUES
            (v_super_admin_id, 'Sec Super Admin', 'customer', NULL),
            (v_venue_a_admin_id, 'Sec Venue A Admin', 'customer', NULL),
            (v_venue_b_admin_id, 'Sec Venue B Admin', 'customer', NULL),
            (v_customer_a_id, 'Sec Customer A', 'customer', NULL),
            (v_customer_b_id, 'Sec Customer B', 'customer', NULL);
    END;

    INSERT INTO public.venues (name, slug, district, city, address, phone, email, opening_time, closing_time, starting_price_per_hour)
    VALUES ('Sec Test Arena A', 'sec-test-arena-a-' || substr(v_venue_a_admin_id::text, 1, 8), 'Kandy', 'Kandy', '10 Road A', '0812000001', 'a@courtly.lk', '06:00:00', '23:00:00', 2000.00)
    RETURNING id INTO v_venue_a_id;

    INSERT INTO public.venues (name, slug, district, city, address, phone, email, opening_time, closing_time, starting_price_per_hour)
    VALUES ('Sec Test Arena B', 'sec-test-arena-b-' || substr(v_venue_b_admin_id::text, 1, 8), 'Colombo', 'Colombo', '20 Road B', '0112000002', 'b@courtly.lk', '06:00:00', '23:00:00', 2500.00)
    RETURNING id INTO v_venue_b_id;

    INSERT INTO public.facilities (venue_id, name, sports, slot_duration_minutes, buffer_minutes)
    VALUES (v_venue_a_id, 'Court A1', ARRAY['Badminton'], 60, 0)
    RETURNING id INTO v_fac_a_id;

    INSERT INTO public.facilities (venue_id, name, sports, slot_duration_minutes, buffer_minutes)
    VALUES (v_venue_b_id, 'Pitch B1', ARRAY['Futsal'], 60, 0)
    RETURNING id INTO v_fac_b_id;

    -- Promote temp super_admin & venue_admins as postgres (allowed by fn_protect_profile_roles)
    UPDATE public.profiles SET role = 'super_admin', venue_id = NULL WHERE id = v_super_admin_id;
    UPDATE public.profiles SET role = 'venue_admin', venue_id = v_venue_a_id WHERE id = v_venue_a_admin_id;
    UPDATE public.profiles SET role = 'venue_admin', venue_id = v_venue_b_id WHERE id = v_venue_b_admin_id;

    -- Seed a customer-owned future booking at Venue A and a booking at Venue B
    INSERT INTO public.bookings (
        booking_ref, venue_id, facility_id, reservation_type, customer_id,
        customer_name, customer_mobile, sport, booking_date, start_time, end_time,
        duration_hours, hourly_rate, total_price, status, payment_status, booking_source
    ) VALUES (
        'SEC-CA-' || substr(v_customer_a_id::text, 1, 6), v_venue_a_id, v_fac_a_id, 'casual', v_customer_a_id,
        'Sec Customer A', '0771111111', 'Badminton', v_future_date, '08:00:00', '09:00:00',
        1.00, 2000.00, 2000.00, 'confirmed', 'pending_at_venue', 'customer_web'
    ) RETURNING id INTO v_booking_cust_a_id;

    INSERT INTO public.bookings (
        booking_ref, venue_id, facility_id, reservation_type, customer_id,
        customer_name, customer_mobile, sport, booking_date, start_time, end_time,
        duration_hours, hourly_rate, total_price, status, payment_status, booking_source
    ) VALUES (
        'SEC-PA-' || substr(v_customer_a_id::text, 1, 6), v_venue_a_id, v_fac_a_id, 'casual', NULL,
        'Walkin Player A', '0771112222', 'Badminton', v_future_date, '10:00:00', '11:00:00',
        1.00, 2000.00, 2000.00, 'confirmed', 'pending_at_venue', 'venue_admin_walkin'
    ) RETURNING id INTO v_booking_pay_a_id;

    INSERT INTO public.bookings (
        booking_ref, venue_id, facility_id, reservation_type, customer_id,
        customer_name, customer_mobile, sport, booking_date, start_time, end_time,
        duration_hours, hourly_rate, total_price, status, payment_status, booking_source
    ) VALUES (
        'SEC-VB-' || substr(v_customer_b_id::text, 1, 6), v_venue_b_id, v_fac_b_id, 'casual', v_customer_b_id,
        'Sec Customer B', '0772222222', 'Futsal', v_future_date, '12:00:00', '13:00:00',
        1.00, 2500.00, 2500.00, 'confirmed', 'pending_at_venue', 'customer_web'
    ) RETURNING id INTO v_booking_venue_b_id;

    -- ------------------------------------------------------------------------
    -- TEST 1: Customer privilege escalation blocked (GRANT + SECURITY INVOKER trigger)
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 1] Customer privilege escalation defense...';
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
        UPDATE public.profiles SET role = 'super_admin' WHERE id = v_customer_a_id;
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_err_caught := TRUE;
    END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 1a FAILED: Column GRANT did not block role escalation.';

    EXECUTE 'GRANT UPDATE (role) ON public.profiles TO authenticated';
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
        UPDATE public.profiles SET role = 'super_admin' WHERE id = v_customer_a_id;
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%Access Denied: Only Super Administrators or trusted service role can alter roles or venue bindings.%' THEN
            v_err_caught := TRUE;
        ELSE
            RAISE;
        END IF;
    END;
    EXECUTE 'RESET ROLE';
    EXECUTE 'REVOKE UPDATE (role) ON public.profiles FROM authenticated';
    ASSERT v_err_caught = TRUE, 'TEST 1b FAILED: fn_protect_profile_roles trigger did not block escalation!';
    RAISE NOTICE '  --> PASSED: Customer escalation blocked by both column GRANT and trigger.';

    -- ------------------------------------------------------------------------
    -- TEST 2: Customer cannot cancel another customer's booking, CAN cancel own
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 2] Customer cancel_booking ownership enforcement...';
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_b_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_b_id, 'role', 'authenticated')::text, true);
        PERFORM public.cancel_booking(v_booking_cust_a_id, 'Malicious cancel');
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
    END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 2a FAILED: Customer B cancelled Customer A booking!';

    -- Customer A cancels own eligible future booking
    EXECUTE 'SET LOCAL ROLE authenticated';
    PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
    v_res := public.cancel_booking(v_booking_cust_a_id, 'Plans changed');
    EXECUTE 'RESET ROLE';
    ASSERT v_res->>'status' = 'cancelled', 'TEST 2b FAILED: Customer A could not cancel own booking.';
    RAISE NOTICE '  --> PASSED: Customer booking cancellation ownership verified.';

    -- ------------------------------------------------------------------------
    -- TEST 3: Legitimate Venue A admin permanent series + materialization + release/reclaim
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 3] Venue A admin permanent series & release/reclaim...';
    EXECUTE 'SET LOCAL ROLE authenticated';
    PERFORM set_config('request.jwt.claim.sub', v_venue_a_admin_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_venue_a_admin_id, 'role', 'authenticated')::text, true);

    v_res := public.create_permanent_booking_series(
        v_fac_a_id, 'Club A', '0773333333', 'Badminton',
        EXTRACT(DOW FROM v_future_date + 7)::int, '18:00:00', '19:00:00',
        v_future_date + 7, v_future_date + 35, 'Weekly Club A'
    );
    v_perm_a_id := (v_res->>'id')::uuid;
    v_release_date := v_future_date + 7;

    PERFORM public.release_permanent_booking_occurrence(v_perm_a_id, v_release_date, 'Holiday');
    PERFORM public.unrelease_permanent_booking_occurrence(v_perm_a_id, v_release_date);
    v_mat_count := public.materialize_permanent_occurrences(v_perm_a_id, 60);
    EXECUTE 'RESET ROLE';
    ASSERT v_perm_a_id IS NOT NULL, 'TEST 3 FAILED: Venue A admin permanent series creation failed.';
    RAISE NOTICE '  --> PASSED: Venue A admin permanent series lifecycle succeeded.';

    -- ------------------------------------------------------------------------
    -- TEST 4: Customer blocked from ALL administrative RPCs
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 4] Customer blocked from administrative RPCs...';
    -- 4a: create_permanent_booking_series
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
        PERFORM public.create_permanent_booking_series(v_fac_a_id, 'Rogue', '0770000001', 'Badminton', 1, '14:00:00', '15:00:00', v_future_date + 10, NULL, NULL);
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 4a FAILED: Customer called create_permanent_booking_series!';

    -- 4b: materialize_permanent_occurrences
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
        PERFORM public.materialize_permanent_occurrences(v_perm_a_id, 30);
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 4b FAILED: Customer called materialize_permanent_occurrences!';

    -- 4c: release_permanent_booking_occurrence
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
        PERFORM public.release_permanent_booking_occurrence(v_perm_a_id, v_release_date, 'Rogue');
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 4c FAILED: Customer called release_permanent_booking_occurrence!';

    -- 4d: unrelease_permanent_booking_occurrence
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
        PERFORM public.unrelease_permanent_booking_occurrence(v_perm_a_id, v_release_date);
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 4d FAILED: Customer called unrelease_permanent_booking_occurrence!';

    -- 4e: admin_update_booking_status
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
        PERFORM public.admin_update_booking_status(v_booking_pay_a_id, 'completed');
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 4e FAILED: Customer called admin_update_booking_status!';

    -- 4f: admin_collect_booking_payment
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_a_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_a_id, 'role', 'authenticated')::text, true);
        PERFORM public.admin_collect_booking_payment(v_booking_pay_a_id, 'Rogue');
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 4f FAILED: Customer called admin_collect_booking_payment!';
    RAISE NOTICE '  --> PASSED: Customer blocked from all 6 administrative RPCs.';

    -- ------------------------------------------------------------------------
    -- TEST 5: Cross-venue Venue Admin isolation (Venue B admin targeting Venue A)
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 5] Cross-venue Venue Admin isolation...';
    -- 5a: create_permanent_booking_series on Venue A
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_venue_b_admin_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_venue_b_admin_id, 'role', 'authenticated')::text, true);
        PERFORM public.create_permanent_booking_series(v_fac_a_id, 'Cross', '0770000002', 'Badminton', 2, '14:00:00', '15:00:00', v_future_date + 10, NULL, NULL);
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 5a FAILED: Venue B admin created permanent series at Venue A!';

    -- 5b: release_permanent_booking_occurrence on Venue A
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_venue_b_admin_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_venue_b_admin_id, 'role', 'authenticated')::text, true);
        PERFORM public.release_permanent_booking_occurrence(v_perm_a_id, v_release_date, 'Cross');
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 5b FAILED: Venue B admin released Venue A occurrence!';

    -- 5c: cancel_booking on Venue A
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_venue_b_admin_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_venue_b_admin_id, 'role', 'authenticated')::text, true);
        PERFORM public.cancel_booking(v_booking_pay_a_id, 'Cross');
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 5c FAILED: Venue B admin cancelled Venue A booking!';

    -- 5d: admin_update_booking_status on Venue A
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_venue_b_admin_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_venue_b_admin_id, 'role', 'authenticated')::text, true);
        PERFORM public.admin_update_booking_status(v_booking_pay_a_id, 'no-show');
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 5d FAILED: Venue B admin updated Venue A booking status!';

    -- 5e: admin_collect_booking_payment on Venue A
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_venue_b_admin_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_venue_b_admin_id, 'role', 'authenticated')::text, true);
        PERFORM public.admin_collect_booking_payment(v_booking_pay_a_id, 'Cross');
    EXCEPTION WHEN OTHERS THEN v_err_caught := TRUE; END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 5e FAILED: Venue B admin collected Venue A payment!';
    RAISE NOTICE '  --> PASSED: Cross-venue admin isolation strictly enforced.';

    -- ------------------------------------------------------------------------
    -- TEST 6: Own-venue Venue Admin payment collection & status update
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 6] Own-venue Venue Admin payment collection & status update...';
    EXECUTE 'SET LOCAL ROLE authenticated';
    PERFORM set_config('request.jwt.claim.sub', v_venue_a_admin_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_venue_a_admin_id, 'role', 'authenticated')::text, true);
    v_res := public.admin_collect_booking_payment(v_booking_pay_a_id, 'Cash received');
    ASSERT v_res->>'payment_status' = 'collected_at_venue', 'TEST 6a FAILED: Payment not collected.';
    v_res := public.admin_update_booking_status(v_booking_pay_a_id, 'completed');
    ASSERT v_res->>'status' = 'completed', 'TEST 6b FAILED: Booking status not completed.';
    EXECUTE 'RESET ROLE';
    RAISE NOTICE '  --> PASSED: Own-venue admin operations succeeded.';

    -- ------------------------------------------------------------------------
    -- TEST 7: Super Admin cross-venue operations
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 7] Super Admin privileged operations...';
    EXECUTE 'SET LOCAL ROLE authenticated';
    PERFORM set_config('request.jwt.claim.sub', v_super_admin_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_super_admin_id, 'role', 'authenticated')::text, true);
    v_res := public.create_permanent_booking_series(
        v_fac_b_id, 'Super League B', '0774444444', 'Futsal',
        EXTRACT(DOW FROM v_future_date + 8)::int, '19:00:00', '20:00:00',
        v_future_date + 8, v_future_date + 36, 'Super Admin created'
    );
    v_perm_b_id := (v_res->>'id')::uuid;
    v_res := public.admin_collect_booking_payment(v_booking_venue_b_id, 'Super admin collected');
    EXECUTE 'RESET ROLE';
    ASSERT v_perm_b_id IS NOT NULL AND v_res->>'payment_status' = 'collected_at_venue',
        'TEST 7 FAILED: Super Admin operation failed.';
    RAISE NOTICE '  --> PASSED: Super Admin privileges preserved.';

    -- ------------------------------------------------------------------------
    -- TEST 8: service_role operations
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 8] service_role operations...';
    EXECUTE 'SET LOCAL ROLE service_role';
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', 'service_role', true);
    PERFORM set_config('request.jwt.claims', '{"role":"service_role"}'::text, true);
    v_res := public.cancel_booking(v_booking_venue_b_id, 'System service_role cancellation');
    EXECUTE 'RESET ROLE';
    ASSERT v_res->>'status' = 'cancelled', 'TEST 8 FAILED: service_role cancel_booking failed.';
    RAISE NOTICE '  --> PASSED: service_role privileges preserved.';

    RAISE NOTICE '=================================================================';
    RAISE NOTICE 'ALL 8 SECURITY FIX REGRESSION TESTS PASSED';
    RAISE NOTICE '=================================================================';
END $$;

ROLLBACK;

