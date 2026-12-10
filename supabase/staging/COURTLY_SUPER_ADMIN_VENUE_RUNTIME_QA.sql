-- Courtly Super Admin Venue Runtime QA
--
-- Supabase SQL Editor compatible. Run as postgres against disposable staging
-- only after both Batch 9B migrations have been applied. The complete suite
-- runs in one transaction and ends with ROLLBACK; it creates no persistent
-- fixtures or records.
--
-- The script creates transaction-local venue, facility, pricing and recurring
-- lifecycle fixtures. Auth-backed profiles remain explicit prerequisites.

BEGIN;

DO $$
DECLARE
    v_super_admin_id UUID;
    v_venue_admin_id UUID;
    v_admin_venue_id UUID;
    v_venue_id UUID;
    v_facility_id UUID;
    v_paused_series_id UUID;
    v_materialize_series_id UUID;
    v_released_series_id UUID;
    v_released_date DATE;
    v_qa_slug TEXT := 'qa-runtime-' || substr(gen_random_uuid()::TEXT, 1, 8);
    v_missing_profile_id UUID := gen_random_uuid();
    v_unauthorized_profile_id UUID;
    v_otp_token UUID := gen_random_uuid();
    v_baseline_booking_count INTEGER;
    v_baseline_series_count INTEGER;
    v_audit_before INTEGER;
    v_audit_after INTEGER;
    v_result JSONB;
    v_series_date DATE := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE + 28;
    v_series_end DATE := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE + 35;
    v_error_caught BOOLEAN;
    v_sqlstate TEXT;
    v_error_message TEXT;
BEGIN
    ASSERT EXISTS (
        SELECT 1 FROM public.schema_migrations
        WHERE version = '20261210120000_super_admin_venue_management'
    ), 'PREREQUISITE FAILED: 20261210120000_super_admin_venue_management is not applied.';
    ASSERT EXISTS (
        SELECT 1 FROM public.schema_migrations
        WHERE version = '20261210130000_super_admin_venue_management_hardening'
    ), 'PREREQUISITE FAILED: 20261210130000_super_admin_venue_management_hardening is not applied.';

    SELECT id INTO v_super_admin_id FROM public.profiles
    WHERE role = 'super_admin' ORDER BY created_at LIMIT 1;
    ASSERT v_super_admin_id IS NOT NULL,
        'PREREQUISITE FAILED: a super_admin profile is required.';

    SELECT p.id, p.venue_id INTO v_venue_admin_id, v_admin_venue_id
    FROM public.profiles p JOIN public.venues v ON v.id = p.venue_id
    WHERE p.role = 'venue_admin' AND v.is_active ORDER BY p.created_at LIMIT 1;
    ASSERT v_venue_admin_id IS NOT NULL AND v_admin_venue_id IS NOT NULL,
        'PREREQUISITE FAILED: an active venue_admin fixture is required.';

    SELECT id INTO v_unauthorized_profile_id FROM public.profiles
    WHERE role = 'customer' ORDER BY created_at LIMIT 1;
    ASSERT v_unauthorized_profile_id IS NOT NULL,
        'PREREQUISITE FAILED: a customer profile is required for role rejection.';

    -- Create an isolated venue, facility and pricing window inside this
    -- transaction. The 06:00-23:00 window supports the 22:00-23:00
    -- regression slot plus a 20:00-21:00 lifecycle fixture without relying
    -- on existing data. Both are 60-minute aligned slots.
    INSERT INTO public.venues (
        name, slug, district, city, address, phone, email, sports_offered,
        opening_time, closing_time, opening_hours, starting_price_per_hour
    ) VALUES (
        'Courtly Runtime QA Venue', v_qa_slug, 'Colombo', 'Colombo',
        'Transaction-local runtime QA venue', '+94000000099',
        'runtime-qa@example.invalid', ARRAY['Futsal'], TIME '06:00', TIME '23:00',
        '06:00 AM - 11:00 PM', 3000
    ) RETURNING id INTO v_venue_id;

    INSERT INTO public.facilities (
        venue_id, name, sports, slot_duration_minutes, buffer_minutes,
        surface_type, features, is_active
    ) VALUES (
        v_venue_id, 'Runtime QA Futsal Court', ARRAY['Futsal'], 60, 0,
        'Synthetic QA Surface', ARRAY['Runtime QA'], TRUE
    ) RETURNING id INTO v_facility_id;

    INSERT INTO public.pricing_rules (
        venue_id, facility_id, day_type, start_time, end_time,
        start_minutes, end_minutes, price_per_hour
    ) VALUES (
        v_venue_id, v_facility_id, 'all', TIME '06:00', TIME '23:00',
        360, 1380, 3000
    );
    ASSERT v_venue_id IS NOT NULL AND v_facility_id IS NOT NULL,
        'FIXTURE FAILED: transaction-local venue or facility was not created.';
    ASSERT EXISTS (
        SELECT 1 FROM public.facilities
        WHERE id = v_facility_id AND venue_id = v_venue_id AND is_active
    ), 'FIXTURE FAILED: transaction-local facility is not active or tenant-scoped.';
    ASSERT EXISTS (
        SELECT 1 FROM public.pricing_rules
        WHERE facility_id = v_facility_id
          AND start_time = TIME '06:00' AND end_time = TIME '23:00'
          AND start_minutes = 360 AND end_minutes = 1380
    ), 'FIXTURE FAILED: transaction-local pricing coverage is missing.';
    ASSERT v_admin_venue_id IS DISTINCT FROM v_venue_id,
        'FIXTURE FAILED: venue-admin fixture must belong to a different venue.';

    INSERT INTO public.guest_otp_sessions
        (phone, otp_hash, verification_token, is_verified, expires_at)
    VALUES ('0771234567', 'runtime-qa-hash', v_otp_token, TRUE, NOW() + INTERVAL '1 hour');

    EXECUTE 'SET LOCAL ROLE authenticated';
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claims', json_build_object('role', 'authenticated')::TEXT, true);

    -- Missing authentication.
    PERFORM set_config('request.jwt.claim.sub', '', true);
    v_error_caught := FALSE;
    BEGIN
        PERFORM public.update_venue_admin_settings(v_venue_id, '{}'::JSONB);
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Authentication required.',
       format('AUTH FAILED: got %s / %s', v_sqlstate, v_error_message);

    -- Missing profile and unauthorized role.
    PERFORM set_config('request.jwt.claim.sub', v_missing_profile_id::TEXT, true);
    v_error_caught := FALSE;
    BEGIN
        PERFORM public.update_venue_admin_settings(v_venue_id, '{}'::JSONB);
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Access Denied: An administrator profile is required.',
       format('MISSING PROFILE FAILED: got %s / %s', v_sqlstate, v_error_message);

    PERFORM set_config('request.jwt.claim.sub', v_unauthorized_profile_id::TEXT, true);
    v_error_caught := FALSE;
    BEGIN
        PERFORM public.update_venue_admin_settings(v_venue_id, '{}'::JSONB);
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Access Denied: Venue administrator or super administrator role required.',
       format('ROLE AUTH FAILED: got %s / %s', v_sqlstate, v_error_message);

    -- Cross-venue tenant isolation.
    PERFORM set_config('request.jwt.claim.sub', v_venue_admin_id::TEXT, true);
    v_error_caught := FALSE;
    BEGIN
        PERFORM public.update_venue_admin_settings(v_venue_id, '{}'::JSONB);
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Tenant Violation: Venue administrators can only update their own venue.',
       format('TENANT AUTH FAILED: got %s / %s', v_sqlstate, v_error_message);

    -- Direct table writes must be rejected with PostgreSQL privilege failure.
    v_error_caught := FALSE;
    BEGIN
        UPDATE public.venues SET name = name WHERE id = v_venue_id;
    EXCEPTION WHEN insufficient_privilege THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    ASSERT v_error_caught AND v_sqlstate = '42501', 'DIRECT UPDATE FAILED: expected SQLSTATE 42501.';

    v_error_caught := FALSE;
    BEGIN
        INSERT INTO public.venues (name, slug, district, city, address, phone, email, sports_offered, opening_time, closing_time, starting_price_per_hour)
        VALUES ('QA Direct Write', 'qa-direct-write', 'Colombo', 'Colombo', 'QA direct write address', '0771234569', 'qa-direct@example.com', ARRAY['futsal'], TIME '08:00', TIME '22:00', 3000);
    EXCEPTION WHEN insufficient_privilege THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    ASSERT v_error_caught AND v_sqlstate = '42501', 'DIRECT INSERT FAILED: expected SQLSTATE 42501.';

    v_error_caught := FALSE;
    BEGIN
        DELETE FROM public.venues WHERE id = v_venue_id;
    EXCEPTION WHEN insufficient_privilege THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    ASSERT v_error_caught AND v_sqlstate = '42501', 'DIRECT DELETE FAILED: expected SQLSTATE 42501.';

    -- Unknown/platform-controlled fields must be rejected exactly.
    PERFORM set_config('request.jwt.claim.sub', v_super_admin_id::TEXT, true);
    v_error_caught := FALSE;
    BEGIN
        PERFORM public.update_venue_admin_settings(v_venue_id, jsonb_build_object('is_active', FALSE));
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Venue settings payload contains an unsupported or platform-controlled field.',
       format('PROTECTED FIELD FAILED: got %s / %s', v_sqlstate, v_error_message);

    SELECT COUNT(*) INTO v_audit_before FROM public.audit_logs
    WHERE target_entity = 'venues' AND target_id = v_venue_id AND action = 'UPDATE_VENUE_SETTINGS';
    v_result := public.update_venue_admin_settings(
        v_venue_id, jsonb_build_object('description', 'Rollback-safe venue QA description')
    );
    ASSERT (v_result->>'id')::UUID = v_venue_id, 'SETTINGS FAILED: RPC returned the wrong venue.';
    SELECT COUNT(*) INTO v_audit_after FROM public.audit_logs
    WHERE target_entity = 'venues' AND target_id = v_venue_id AND action = 'UPDATE_VENUE_SETTINGS';
    ASSERT v_audit_after = v_audit_before + 1,
        'AUDIT FAILED: settings audit was not visible atomically.';

    -- A valid recurring insert catches bookings-only NEW references.
    v_result := public.create_permanent_booking_series(
        v_facility_id, 'QA Trigger Regression', '0771234567', 'Futsal',
        EXTRACT(DOW FROM v_series_date)::INTEGER, TIME '22:00', TIME '23:00',
        v_series_date, v_series_end, 'Trigger regression QA'
    );
    ASSERT (v_result->>'id')::UUID IS NOT NULL,
        'RECURRING INSERT FAILED: valid active series creation did not return an id.';
    v_paused_series_id := (v_result->>'id')::UUID;
    PERFORM public.pause_permanent_booking_series(v_paused_series_id, 'Runtime QA pause fixture');
    ASSERT (SELECT status FROM public.permanent_bookings WHERE id = v_paused_series_id) = 'paused',
        'FIXTURE FAILED: paused recurring series was not created.';

    v_result := public.create_permanent_booking_series(
        v_facility_id, 'QA Lifecycle Regression', '0771234567', 'Futsal',
        EXTRACT(DOW FROM v_series_date)::INTEGER, TIME '20:00', TIME '21:00',
        v_series_date, v_series_end, 'Lifecycle regression QA'
    );
    v_materialize_series_id := (v_result->>'id')::UUID;
    ASSERT v_materialize_series_id IS NOT NULL,
        'FIXTURE FAILED: active materialization series was not created.';

    SELECT booking_date INTO v_released_date
    FROM public.bookings
    WHERE permanent_booking_id = v_materialize_series_id AND status = 'confirmed'
    ORDER BY booking_date LIMIT 1;
    ASSERT v_released_date IS NOT NULL,
        'FIXTURE FAILED: active recurring series produced no confirmed occurrence.';
    PERFORM public.release_permanent_booking_occurrence(
        v_materialize_series_id, v_released_date, 'Runtime QA release fixture'
    );
    v_released_series_id := v_materialize_series_id;
    ASSERT EXISTS (
        SELECT 1 FROM public.bookings
        WHERE permanent_booking_id = v_released_series_id
          AND booking_date = v_released_date AND status = 'released'
    ), 'FIXTURE FAILED: released occurrence was not created.';

    SELECT COUNT(*) INTO v_baseline_booking_count FROM public.bookings WHERE venue_id = v_venue_id;
    SELECT COUNT(*) INTO v_baseline_series_count FROM public.permanent_bookings WHERE venue_id = v_venue_id;

    -- Deactivate and verify every relevant inactive path with exact errors.
    PERFORM public.superadmin_set_venue_active(v_venue_id, FALSE);
    ASSERT (SELECT is_active FROM public.venues WHERE id = v_venue_id) IS FALSE,
        'LIFECYCLE FAILED: venue was not deactivated.';

    v_error_caught := FALSE;
    BEGIN
        PERFORM public.create_guest_booking(
            v_facility_id, v_otp_token, 'QA Guest', '0771234567', 'Futsal',
            DATE '2099-01-01', TIME '10:00', TIME '11:00', 'QA inactive venue'
        );
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Venue is currently inactive and not accepting reservations.',
       format('GUEST INACTIVE GUARD FAILED: got %s / %s', v_sqlstate, v_error_message);

    v_error_caught := FALSE;
    BEGIN
        PERFORM public.create_admin_booking(
            v_facility_id, 'QA Customer', '0771234567', 'Futsal',
            DATE '2099-01-02', TIME '10:00', TIME '11:00', 'venue_admin_walkin', 3000, 'QA inactive venue'
        );
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Venue is currently inactive and not accepting reservations.',
       format('ADMIN INACTIVE GUARD FAILED: got %s / %s', v_sqlstate, v_error_message);

    v_error_caught := FALSE;
    BEGIN
        PERFORM public.create_permanent_booking_series(
            v_facility_id, 'QA Recurring', '0771234567', 'Futsal',
            1, TIME '10:00', TIME '11:00', DATE '2099-01-01', DATE '2099-02-01', 'QA inactive venue'
        );
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Venue is currently inactive and not accepting recurring reservations.',
       format('RECURRING INSERT GUARD FAILED: got %s / %s', v_sqlstate, v_error_message);

    v_error_caught := FALSE;
    BEGIN
        PERFORM public.materialize_permanent_occurrences(v_materialize_series_id, 7);
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message LIKE 'Cannot materialize occurrences: venue % is currently inactive.',
       format('MATERIALIZATION GUARD FAILED: got %s / %s', v_sqlstate, v_error_message);

    v_error_caught := FALSE;
    BEGIN
        PERFORM public.resume_permanent_booking_series(v_paused_series_id);
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message LIKE 'Cannot resume recurring series: venue % is currently inactive.',
       format('RESUME GUARD FAILED: got %s / %s', v_sqlstate, v_error_message);

    v_error_caught := FALSE;
    BEGIN
        PERFORM public.unrelease_permanent_booking_occurrence(v_released_series_id, v_released_date);
    EXCEPTION WHEN OTHERS THEN
        v_error_caught := TRUE;
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
    END;
    ASSERT v_error_caught AND v_sqlstate = 'P0001'
       AND v_error_message = 'Venue is currently inactive and not accepting reservations.',
       format('RESTORE GUARD FAILED: got %s / %s', v_sqlstate, v_error_message);

    ASSERT (SELECT COUNT(*) FROM public.bookings WHERE venue_id = v_venue_id) = v_baseline_booking_count,
        'PRESERVATION FAILED: existing booking count changed.';
    ASSERT (SELECT COUNT(*) FROM public.permanent_bookings WHERE venue_id = v_venue_id) = v_baseline_series_count,
        'PRESERVATION FAILED: existing series count changed.';
END;
$$;

ROLLBACK;
