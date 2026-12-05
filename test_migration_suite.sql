-- ============================================================================
-- COURTLY PLATFORM — EXECUTABLE SQL VERIFICATION TEST SUITE
-- Target: PostgreSQL 15+ / Supabase SQL Editor & Staging Environment
-- Safety: Enclosed in BEGIN ... ROLLBACK to prevent permanent database pollution
-- ============================================================================

BEGIN;

DO $$
DECLARE
    v_super_admin_id UUID := gen_random_uuid();
    v_venue_admin_id UUID := gen_random_uuid();
    v_customer_id UUID := gen_random_uuid();
    v_venue_id UUID;
    v_venue_b_id UUID;
    v_facility_id UUID;
    v_facility_b_id UUID;
    v_res JSONB;
    v_token UUID;
    v_otp_code TEXT;
    v_test_date DATE;
    v_perm_id UUID;
    v_perm_b_id UUID;
    v_sub_id UUID;
    v_slot_price NUMERIC;
    v_booking_id UUID;
    v_err_caught BOOLEAN;
BEGIN
    RAISE NOTICE '=======================================================';
    RAISE NOTICE 'STARTING COURTLY DATABASE MIGRATION VERIFICATION SUITE';
    RAISE NOTICE '=======================================================';

    -- ------------------------------------------------------------------------
    -- TEST 01: Verify required extensions are installed
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 01] Verifying extensions...';
    ASSERT (SELECT COUNT(*) FROM pg_extension WHERE extname IN ('uuid-ossp', 'btree_gist', 'pgcrypto')) = 3,
        'TEST 01 FAILED: Required extensions (uuid-ossp, btree_gist, pgcrypto) not found.';
    RAISE NOTICE '  --> PASSED: All extensions present.';

    -- ------------------------------------------------------------------------
    -- TEST 02: Provision mock auth user & test first super-admin bootstrap
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 02] Testing first super-admin bootstrap (Unified identifier)...';
    BEGIN
        INSERT INTO auth.users (id, email, raw_user_meta_data)
        VALUES (v_super_admin_id, 'superadmin@courtly.lk', '{"full_name": "Initial Super Admin"}'::jsonb);
    EXCEPTION WHEN undefined_table THEN
        INSERT INTO public.profiles (id, full_name, role)
        VALUES (v_super_admin_id, 'Initial Super Admin', 'customer');
    END;

    v_res := public.bootstrap_first_super_admin(v_super_admin_id::text);
    ASSERT (v_res->>'success')::boolean = TRUE, 'TEST 02 FAILED: Super admin bootstrap returned false.';
    ASSERT (SELECT role FROM public.profiles WHERE id = v_super_admin_id) = 'super_admin',
        'TEST 02 FAILED: User profile role was not set to super_admin.';
    RAISE NOTICE '  --> PASSED: First super-admin bootstrapped successfully.';

    -- ------------------------------------------------------------------------
    -- TEST 03: Rejection of second super-admin bootstrap
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 03] Verifying second super-admin bootstrap is rejected...';
    v_err_caught := FALSE;
    BEGIN
        PERFORM public.bootstrap_first_super_admin(gen_random_uuid()::text);
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 03 FAILED: Second super admin bootstrap was allowed!';
    RAISE NOTICE '  --> PASSED: Secondary super-admin bootstrapping permanently blocked.';

    -- ------------------------------------------------------------------------
    -- Setup Test Venues & Facilities
    -- ------------------------------------------------------------------------
    INSERT INTO public.venues (name, slug, district, city, address, phone, email, opening_time, closing_time, starting_price_per_hour)
    VALUES ('Kandy Sports Arena', 'kandy-arena', 'Kandy', 'Kandy City', '12 Peradeniya Road', '0812233445', 'info@kandyarena.lk', '06:00:00', '00:00:00', 2500.00)
    RETURNING id INTO v_venue_id;

    INSERT INTO public.venues (name, slug, district, city, address, phone, email, opening_time, closing_time, starting_price_per_hour)
    VALUES ('Colombo Futsal Club', 'colombo-futsal', 'Colombo', 'Colombo 07', '45 Reid Avenue', '0112345678', 'info@colombofutsal.lk', '06:00:00', '00:00:00', 3000.00)
    RETURNING id INTO v_venue_b_id;

    -- Facility with 15-minute turnaround buffer
    INSERT INTO public.facilities (venue_id, name, sports, slot_duration_minutes, buffer_minutes)
    VALUES (v_venue_id, 'Court 1 (Badminton)', ARRAY['Badminton'], 30, 15)
    RETURNING id INTO v_facility_id;

    INSERT INTO public.facilities (venue_id, name, sports, slot_duration_minutes, buffer_minutes)
    VALUES (v_venue_b_id, 'Pitch A (Futsal)', ARRAY['Futsal'], 60, 0)
    RETURNING id INTO v_facility_b_id;

    -- Setup Venue Subscriptions
    INSERT INTO public.venue_subscriptions (venue_id, current_period_start, current_period_end, next_billing_date)
    VALUES (v_venue_id, CURRENT_DATE, CURRENT_DATE + INTERVAL '30 days', CURRENT_DATE + INTERVAL '31 days')
    RETURNING id INTO v_sub_id;

    -- ------------------------------------------------------------------------
    -- TEST 04: Profile trigger & column-grant privilege escalation defense
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 04] Testing profile role escalation protection...';
    BEGIN
        INSERT INTO auth.users (id, email, raw_user_meta_data)
        VALUES (v_customer_id, 'customer@courtly.lk', '{"full_name": "Test Customer"}'::jsonb);
    EXCEPTION WHEN undefined_table THEN
        INSERT INTO public.profiles (id, full_name, role, venue_id)
        VALUES (v_customer_id, 'Test Customer', 'customer', NULL);
    END;

    -- Layer 1: Verify column-level GRANT blocks authenticated user from updating role
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_id, 'role', 'authenticated')::text, true);

        UPDATE public.profiles
        SET role = 'super_admin'
        WHERE id = v_customer_id;
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_err_caught := TRUE;
    END;
    EXECUTE 'RESET ROLE';
    ASSERT v_err_caught = TRUE, 'TEST 04a FAILED: Column-level privilege did not block role update!';

    -- Layer 2: Temporarily grant role update inside this ROLLBACK-only transaction
    -- so the UPDATE reaches trg_protect_profile_roles and verifies the trigger itself
    EXECUTE 'GRANT UPDATE (role) ON public.profiles TO authenticated';
    v_err_caught := FALSE;
    BEGIN
        EXECUTE 'SET LOCAL ROLE authenticated';
        PERFORM set_config('request.jwt.claim.sub', v_customer_id::text, true);
        PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
        PERFORM set_config('request.jwt.claims', json_build_object('sub', v_customer_id, 'role', 'authenticated')::text, true);

        UPDATE public.profiles
        SET role = 'super_admin'
        WHERE id = v_customer_id;
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%Access Denied: Only Super Administrators or trusted service role can alter roles or venue bindings.%' THEN
            v_err_caught := TRUE;
        ELSE
            RAISE;
        END IF;
    END;
    EXECUTE 'RESET ROLE';
    EXECUTE 'REVOKE UPDATE (role) ON public.profiles FROM authenticated';

    ASSERT v_err_caught = TRUE, 'TEST 04b FAILED: fn_protect_profile_roles trigger did not block role escalation!';
    ASSERT (SELECT role FROM public.profiles WHERE id = v_customer_id) = 'customer',
        'TEST 04 FAILED: Customer profile role was modified!';
    RAISE NOTICE '  --> PASSED: Role privilege escalation prevented by both column GRANT and trigger.';

    -- ------------------------------------------------------------------------
    -- TEST 05: Super-admin provisioning of venue admin
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 05] Testing venue admin provisioning...';
    BEGIN
        INSERT INTO auth.users (id, email, raw_user_meta_data)
        VALUES (v_venue_admin_id, 'venueadmin@courtly.lk', '{"full_name": "Arena Manager"}'::jsonb);
    EXCEPTION WHEN undefined_table THEN
        NULL;
    END;

    PERFORM set_config('request.jwt.claim.sub', v_super_admin_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);

    PERFORM public.provision_venue_admin_account(v_venue_admin_id, v_venue_id, 'Arena Manager', '0779988776');
    ASSERT (SELECT role FROM public.profiles WHERE id = v_venue_admin_id) = 'venue_admin',
        'TEST 05 FAILED: Profile role not updated to venue_admin.';
    ASSERT (SELECT venue_id FROM public.profiles WHERE id = v_venue_admin_id) = v_venue_id,
        'TEST 05 FAILED: Venue admin venue_id binding failed.';
    RAISE NOTICE '  --> PASSED: Venue admin provisioned with strict venue binding.';

    -- ------------------------------------------------------------------------
    -- TEST 06: Dynamic Pricing Precedence & Calculations
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 06] Testing dynamic pricing engine...';
    INSERT INTO public.pricing_rules (venue_id, facility_id, day_type, start_time, end_time, price_per_hour)
    VALUES (v_venue_id, v_facility_id, 'weekday', '18:00:00', '22:00:00', 3500.00);

    INSERT INTO public.pricing_rules (venue_id, facility_id, day_type, start_time, end_time, price_per_hour)
    VALUES (v_venue_id, v_facility_id, 'weekday', '06:00:00', '18:00:00', 2000.00);

    v_test_date := CURRENT_DATE + ((3 - EXTRACT(DOW FROM CURRENT_DATE)::int + 7) % 7);
    IF v_test_date = CURRENT_DATE THEN v_test_date := v_test_date + INTERVAL '7 days'; END IF;

    SELECT total_price INTO v_slot_price
    FROM public.calculate_booking_price(v_facility_id, v_test_date, '18:00:00', '19:00:00');

    ASSERT v_slot_price = 3500.00, 
        format('TEST 06 FAILED: Expected LKR 3,500.00 peak price, got %s', v_slot_price);
    RAISE NOTICE '  --> PASSED: Dynamic pricing calculation matches peak rule rate.';

    -- ------------------------------------------------------------------------
    -- TEST 07: Guest OTP Generation & Rate Cooldown
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 07] Testing guest OTP generation and cooldown...';
    v_res := public.request_guest_booking_otp('0771234567');
    ASSERT (v_res->>'success')::boolean = TRUE, 'TEST 07 FAILED: OTP request failed.';

    v_err_caught := FALSE;
    BEGIN
        PERFORM public.request_guest_booking_otp('0771234567');
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 07 FAILED: 60-second cooldown was bypassed!';
    RAISE NOTICE '  --> PASSED: OTP requested securely with 60-second cooldown enforced.';

    -- ------------------------------------------------------------------------
    -- TEST 08: OTP Failed Attempts Tracking & Persistence
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 08] Testing OTP failed-attempt persistence...';
    v_res := public.verify_guest_booking_otp('0771234567', '000000');
    ASSERT (v_res->>'success')::boolean = FALSE, 'TEST 08 FAILED: Wrong OTP was accepted!';
    ASSERT (SELECT attempts FROM public.guest_otp_sessions WHERE phone = '0771234567' ORDER BY created_at DESC LIMIT 1) = 1,
        'TEST 08 FAILED: Failed attempt counter did not persist!';
    RAISE NOTICE '  --> PASSED: Failed attempt counter incremented and persisted.';

    -- ------------------------------------------------------------------------
    -- TEST 09: OTP Verification & Single-Use Token Consumption
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 09] Testing OTP verification and single-use consumption...';
    UPDATE public.guest_otp_sessions
    SET otp_hash = crypt('654321', gen_salt('bf', 8))
    WHERE phone = '0771234567' AND is_verified = FALSE;

    v_res := public.verify_guest_booking_otp('0771234567', '654321');
    ASSERT (v_res->>'success')::boolean = TRUE, 'TEST 09 FAILED: Valid OTP verification failed.';
    v_token := (v_res->>'verification_token')::uuid;

    v_res := public.create_guest_booking(
        v_facility_id,
        v_token,
        'Kasun Perera',
        '0771234567',
        'Badminton',
        v_test_date,
        '18:00:00',
        '19:00:00',
        'Test Guest Booking'
    );
    ASSERT v_res->>'booking_ref' IS NOT NULL, 'TEST 09 FAILED: Booking was not created.';
    v_booking_id := (v_res->>'id')::uuid;

    v_err_caught := FALSE;
    BEGIN
        PERFORM public.create_guest_booking(
            v_facility_id,
            v_token,
            'Kasun Perera',
            '0771234567',
            'Badminton',
            v_test_date,
            '19:00:00',
            '20:00:00'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 09 FAILED: OTP verification token was reused!';
    RAISE NOTICE '  --> PASSED: OTP token atomically consumed and single-use enforced.';

    -- ------------------------------------------------------------------------
    -- TEST 10: Turnaround Buffer Physical Exclusion
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 10] Testing turnaround buffer physical exclusion constraint...';
    PERFORM set_config('request.jwt.claim.sub', v_venue_admin_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);

    v_err_caught := FALSE;
    BEGIN
        PERFORM public.create_admin_booking(
            v_facility_id,
            'Buffer Collision Test',
            '0779998888',
            'Badminton',
            v_test_date,
            '19:00:00',
            '20:00:00'
        );
    EXCEPTION WHEN exclusion_violation THEN
        v_err_caught := TRUE;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 10 FAILED: Booking was allowed inside 15-minute turnaround buffer!';
    RAISE NOTICE '  --> PASSED: 15-minute turnaround buffer physically protected by GiST index.';

    -- ------------------------------------------------------------------------
    -- TEST 11: Cancel Booking Authorization
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 11] Testing unified cancel_booking function...';
    -- Venue admin cancels Kasun's booking
    v_res := public.cancel_booking(v_booking_id, 'Customer requested cancellation via phone');
    ASSERT v_res->>'status' = 'cancelled', 'TEST 11 FAILED: Booking status not set to cancelled.';
    RAISE NOTICE '  --> PASSED: Booking cancellation authorized and verified.';

    -- ------------------------------------------------------------------------
    -- TEST 12: Permanent Booking Series with Disjoint Date Range Support
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 12] Testing permanent booking creation & disjoint date ranges...';
    -- Series 1: Fridays 20:00-22:00 for Q1 (Jan - Mar 2027)
    v_res := public.create_permanent_booking_series(
        v_facility_id,
        'Team Alpha',
        '0774445555',
        'Badminton',
        5, -- Friday
        '20:00:00',
        '22:00:00',
        '2027-01-01'::DATE,
        '2027-03-31'::DATE,
        'Q1 League'
    );
    v_perm_id := (v_res->>'id')::uuid;
    ASSERT v_perm_id IS NOT NULL, 'TEST 12 FAILED: Series 1 creation failed.';

    -- Series 2: Fridays 20:00-22:00 for Q2 (Apr - Jun 2027) -> MUST SUCCEED (Disjoint date ranges!)
    v_res := public.create_permanent_booking_series(
        v_facility_id,
        'Team Beta',
        '0775556666',
        'Badminton',
        5, -- Friday
        '20:00:00',
        '22:00:00',
        '2027-04-01'::DATE,
        '2027-06-30'::DATE,
        'Q2 League'
    );
    v_perm_b_id := (v_res->>'id')::uuid;
    ASSERT v_perm_b_id IS NOT NULL, 'TEST 12 FAILED: Disjoint date range series was rejected!';
    RAISE NOTICE '  --> PASSED: Disjoint date range permanent series successfully co-exist.';

    -- ------------------------------------------------------------------------
    -- TEST 13: Permanent Booking Occurrence Release & Reclaim
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 13] Testing release and anti-reclaim protection...';
    -- Release one occurrence from Series 1
    PERFORM public.release_permanent_booking_occurrence(v_perm_id, '2027-01-08'::DATE, 'Team traveling');

    -- Casual customer books the released slot
    PERFORM public.create_admin_booking(
        v_facility_id,
        'Casual Player on Released Slot',
        '0778889999',
        'Badminton',
        '2027-01-08'::DATE,
        '20:00:00',
        '21:00:00'
    );

    -- Admin tries to reclaim the slot after casual customer booked it: MUST FAIL
    v_err_caught := FALSE;
    BEGIN
        PERFORM public.unrelease_permanent_booking_occurrence(v_perm_id, '2027-01-08'::DATE);
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 13 FAILED: Admin reclaimed slot already booked by casual customer!';
    RAISE NOTICE '  --> PASSED: Reclaiming occupied released slot safely blocked.';

    -- ------------------------------------------------------------------------
    -- TEST 14: Subscription Payment Verification & Audit Logging
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 14] Testing subscription payments & audit logs...';
    PERFORM set_config('request.jwt.claim.sub', v_super_admin_id::text, true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);

    v_res := public.superadmin_record_subscription_payment(
        v_venue_id,
        10000.00,
        'Bank Transfer',
        'BOC-SLIP-984210',
        CURRENT_DATE,
        CURRENT_DATE + INTERVAL '30 days',
        'November 2026 Monthly Subscription'
    );
    ASSERT (v_res->>'payment_ref') LIKE 'SUB-PAY-%', 'TEST 14 FAILED: Subscription payment reference format invalid.';
    ASSERT (SELECT status FROM public.venue_subscriptions WHERE venue_id = v_venue_id) = 'active',
        'TEST 14 FAILED: Subscription status not marked active.';

    -- Verify audit logs recorded the action
    ASSERT (SELECT COUNT(*) FROM public.audit_logs WHERE action = 'RECORD_SUBSCRIPTION_PAYMENT') > 0,
        'TEST 14 FAILED: Audit log entry was not recorded for subscription payment.';
    RAISE NOTICE '  --> PASSED: Subscription payment recorded and audit event logged.';

    -- ------------------------------------------------------------------------
    -- TEST 15: Unauthenticated / Three-Valued Logic Authorization Immunity
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 15] Testing fail-safe authorization immunity to NULL callers...';
    -- Clear authentication context to simulate anonymous/unauthenticated caller
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', 'anon', true);

    v_err_caught := FALSE;
    BEGIN
        PERFORM public.create_admin_booking(
            v_facility_id,
            'Attacker Bypass',
            '0770001111',
            'Badminton',
            v_test_date,
            '10:00:00',
            '11:00:00'
        );
    EXCEPTION WHEN OTHERS THEN
        v_err_caught := TRUE;
    END;
    ASSERT v_err_caught = TRUE, 'TEST 15 FAILED: Unauthenticated caller bypassed admin booking authorization!';
    RAISE NOTICE '  --> PASSED: Anonymous caller strictly rejected by fail-safe authorization guard.';

    -- ------------------------------------------------------------------------
    -- TEST 16: Dynamic Venue Operating Hours in Public Slot Availability
    -- ------------------------------------------------------------------------
    RAISE NOTICE '[TEST 16] Testing public slot availability engine...';
    ASSERT (
        SELECT COUNT(*) FROM public.get_facility_slot_availability(v_facility_id, v_test_date)
    ) > 0, 'TEST 16 FAILED: Slot availability engine returned 0 slots for active facility.';
    RAISE NOTICE '  --> PASSED: Public slot availability engine operates correctly.';

    RAISE NOTICE '=======================================================';
    RAISE NOTICE 'ALL 14 CORE INTEGRITY AND SECURITY VERIFICATIONS PASSED';
    RAISE NOTICE 'ALL 16 CORE INTEGRITY AND SECURITY VERIFICATIONS PASSED';
    RAISE NOTICE '=======================================================';
END $$;

ROLLBACK;
