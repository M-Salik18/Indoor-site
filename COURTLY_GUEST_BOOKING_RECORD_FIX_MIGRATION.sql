-- ============================================================================
-- COURTLY PLATFORM — NESTED RECORD COMPOSITE FIELD FIX MIGRATION
-- Migration Identifier: 20261205_000004_courtly_booking_record_fix
-- Target Database: Supabase / PostgreSQL 15+ (already running 20261120_000001
--                  through 20261205_000003)
-- Purpose: Replace invalid 3-part identifier v_val.o_ven.id with
--          parenthesized composite field access (v_val.o_ven).id in
--          create_guest_booking() and create_admin_booking().
-- ============================================================================

BEGIN;

-- Function 5: Secure Guest Booking Creation
CREATE OR REPLACE FUNCTION public.create_guest_booking(
    p_facility_id UUID,
    p_verification_token UUID,
    p_customer_name TEXT,
    p_customer_mobile TEXT,
    p_sport TEXT,
    p_booking_date DATE,
    p_start_time TIME,
    p_end_time TIME,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_verified_phone TEXT;
    v_val RECORD;
    v_ref TEXT;
    v_random_suffix TEXT;
    v_new_booking public.bookings%ROWTYPE;
BEGIN
    -- ATOMIC SINGLE-USE TOKEN CONSUMPTION
    UPDATE public.guest_otp_sessions
    SET is_used = TRUE,
        updated_at = NOW()
    WHERE verification_token = p_verification_token
      AND is_verified = TRUE
      AND is_used = FALSE
      AND expires_at > NOW()
    RETURNING phone INTO v_verified_phone;

    IF v_verified_phone IS NULL THEN
        RAISE EXCEPTION 'Invalid, expired, or already consumed OTP verification token.';
    END IF;

    -- Parity Validation
    SELECT * INTO v_val FROM public.fn_validate_and_prepare_booking(
        p_facility_id, p_customer_name, p_customer_mobile, p_sport,
        p_booking_date, p_start_time, p_end_time, NULL
    );

    IF v_val.o_clean_phone != v_verified_phone THEN
        RAISE EXCEPTION 'Customer phone number (%) does not match the verified OTP session phone (%).',
            v_val.o_clean_phone, v_verified_phone;
    END IF;

    -- Reference Generation
    LOOP
        v_random_suffix := LPAD(FLOOR(RANDOM() * 90000 + 10000)::TEXT, 5, '0');
        v_ref := 'CRTL-' || v_random_suffix;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.bookings WHERE booking_ref = v_ref);
    END LOOP;

    INSERT INTO public.bookings (
        booking_ref,
        venue_id,
        facility_id,
        reservation_type,
        customer_name,
        customer_mobile,
        sport,
        booking_date,
        start_time,
        end_time,
        duration_hours,
        hourly_rate,
        total_price,
        status,
        payment_status,
        notes,
        booking_source,
        is_otp_verified,
        customer_id
    ) VALUES (
        v_ref,
        (v_val.o_ven).id,
        p_facility_id,
        'casual',
        TRIM(p_customer_name),
        v_val.o_clean_phone,
        p_sport,
        p_booking_date,
        p_start_time,
        p_end_time,
        v_val.o_calc_hours,
        v_val.o_calc_rate,
        v_val.o_final_price,
        'confirmed',
        'pending_at_venue',
        p_notes,
        'customer_web',
        TRUE,
        auth.uid()
    ) RETURNING * INTO v_new_booking;

    PERFORM public.fn_record_audit_log('CREATE_GUEST_BOOKING', 'bookings', v_new_booking.id, (v_val.o_ven).id, jsonb_build_object('booking_ref', v_ref));

    RETURN to_jsonb(v_new_booking);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 6: Secure Admin Booking Creation (Bypasses OTP, Enforces Business Rules & Tenant Boundary)
CREATE OR REPLACE FUNCTION public.create_admin_booking(
    p_facility_id UUID,
    p_customer_name TEXT,
    p_customer_mobile TEXT,
    p_sport TEXT,
    p_booking_date DATE,
    p_start_time TIME,
    p_end_time TIME,
    p_booking_source TEXT DEFAULT 'venue_admin_walkin',
    p_custom_price NUMERIC DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_caller_role user_role;
    v_caller_venue UUID;
    v_val RECORD;
    v_ref TEXT;
    v_random_suffix TEXT;
    v_new_booking public.bookings%ROWTYPE;
BEGIN
    SELECT role, venue_id INTO v_caller_role, v_caller_venue
    FROM public.profiles WHERE id = auth.uid();

    IF v_caller_role IS NULL OR v_caller_role NOT IN ('venue_admin', 'super_admin') THEN
        RAISE EXCEPTION 'Access Denied: Only venue administrators or super admins can create admin bookings.';
    END IF;

    -- Parity Validation
    SELECT * INTO v_val FROM public.fn_validate_and_prepare_booking(
        p_facility_id, p_customer_name, p_customer_mobile, p_sport,
        p_booking_date, p_start_time, p_end_time, p_custom_price
    );

    IF v_caller_role = 'venue_admin' AND (v_caller_venue IS NULL OR v_caller_venue != (v_val.o_ven).id) THEN
        RAISE EXCEPTION 'Tenant Violation: Venue Admins can only create reservations within their own venue.';
    END IF;

    IF p_booking_source NOT IN ('venue_admin_walkin', 'venue_admin_phone') THEN
        p_booking_source := 'venue_admin_walkin';
    END IF;

    LOOP
        v_random_suffix := LPAD(FLOOR(RANDOM() * 90000 + 10000)::TEXT, 5, '0');
        v_ref := 'CRTL-' || v_random_suffix;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.bookings WHERE booking_ref = v_ref);
    END LOOP;

    INSERT INTO public.bookings (
        booking_ref,
        venue_id,
        facility_id,
        reservation_type,
        customer_name,
        customer_mobile,
        sport,
        booking_date,
        start_time,
        end_time,
        duration_hours,
        hourly_rate,
        total_price,
        status,
        payment_status,
        notes,
        booking_source,
        is_otp_verified,
        booked_by_profile_id
    ) VALUES (
        v_ref,
        (v_val.o_ven).id,
        p_facility_id,
        'casual',
        TRIM(p_customer_name),
        v_val.o_clean_phone,
        p_sport,
        p_booking_date,
        p_start_time,
        p_end_time,
        v_val.o_calc_hours,
        v_val.o_calc_rate,
        v_val.o_final_price,
        'confirmed',
        'pending_at_venue',
        p_notes,
        p_booking_source,
        FALSE,
        auth.uid()
    ) RETURNING * INTO v_new_booking;

    PERFORM public.fn_record_audit_log('CREATE_ADMIN_BOOKING', 'bookings', v_new_booking.id, (v_val.o_ven).id, jsonb_build_object('booking_ref', v_ref, 'booking_source', p_booking_source));

    RETURN to_jsonb(v_new_booking);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

INSERT INTO public.schema_migrations (version)
VALUES ('20261205_000004_courtly_booking_record_fix')
ON CONFLICT (version) DO NOTHING;

COMMIT;

