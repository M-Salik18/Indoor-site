-- ============================================================================
-- COURTLY PLATFORM — CORRECTIVE SECURITY MIGRATION
-- Migration Identifier: 20261205_000002_courtly_security_definer_auth_fix
-- Target Database: Supabase / PostgreSQL 15+ (already running 20261120_000001)
-- Purpose: Remediate SECURITY DEFINER + current_user authorization bypass
--          in fn_protect_profile_roles() and 7 privileged RPCs.
-- ============================================================================

BEGIN;

SET timezone = 'Asia/Colombo';

-- ----------------------------------------------------------------------------
-- 1. TRIGGER FIX: fn_protect_profile_roles() -> SECURITY INVOKER
-- ----------------------------------------------------------------------------
-- SECURITY INVOKER ensures current_user inside the trigger reflects the actual
-- invoking PostgreSQL role (e.g. 'authenticated', 'service_role', 'postgres')
-- rather than the function owner ('postgres'). It performs no direct table
-- queries and relies only on TG_OP, NEW/OLD, auth.role(), and is_super_admin()
-- (which is SECURITY DEFINER and granted to anon, authenticated).
ALTER FUNCTION public.fn_protect_profile_roles() SECURITY INVOKER;

-- ----------------------------------------------------------------------------
-- 2. PRIVILEGED RPCs: Remove current_user IN ('postgres', 'supabase_admin')
-- ----------------------------------------------------------------------------
-- Why current_user MUST NOT be used for authorization inside SECURITY DEFINER:
-- In PostgreSQL, entering a SECURITY DEFINER function switches current_user to
-- the function's owner (typically 'postgres'). Checking
-- `current_user IN ('postgres', 'supabase_admin')` inside a SECURITY DEFINER
-- function owned by 'postgres' therefore ALWAYS evaluates to TRUE, even when
-- invoked by an ordinary 'authenticated' customer via PostgREST.
-- Trusted server-side callers authenticate via auth.role() = 'service_role',
-- while interactive admins authenticate via auth.uid() -> public.profiles.

-- Function 7: Materialize Occurrences for a Permanent Booking (Safe Skip of Pre-occupied Slots)
CREATE OR REPLACE FUNCTION public.materialize_permanent_occurrences(
    p_permanent_booking_id UUID,
    p_horizon_days INTEGER DEFAULT 60
)
RETURNS INTEGER AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_today DATE;
    v_target_date DATE;
    v_end_date DATE;
    v_inserted_count INTEGER := 0;
    v_ref TEXT;
    v_buffer_minutes INTEGER := 0;
    v_start_ts TIMESTAMPTZ;
    v_end_ts TIMESTAMPTZ;
    v_slot_range TSTZRANGE;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_pb FROM public.permanent_bookings WHERE id = p_permanent_booking_id;
    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found';
    END IF;

    IF v_pb.status != 'active' THEN
        RAISE EXCEPTION 'Cannot materialize occurrences for a % series.', v_pb.status;
    END IF;

    IF p_horizon_days < 7 OR p_horizon_days > 90 THEN
        RAISE EXCEPTION 'Materialization horizon must be between 7 and 90 days.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_pb.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access Denied: Unauthorized to materialize occurrences for this venue.';
    END IF;

    SELECT buffer_minutes INTO v_buffer_minutes 
    FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    v_target_date := GREATEST(v_today, v_pb.effective_from);
    v_end_date := LEAST(v_today + p_horizon_days, COALESCE(v_pb.effective_until, v_today + p_horizon_days));

    WHILE v_target_date <= v_end_date LOOP
        IF EXTRACT(DOW FROM v_target_date) = v_pb.day_of_week THEN
            IF NOT EXISTS (
                SELECT 1 FROM public.bookings
                WHERE permanent_booking_id = v_pb.id AND booking_date = v_target_date
            ) AND NOT EXISTS (
                SELECT 1 FROM public.permanent_booking_releases
                WHERE permanent_booking_id = v_pb.id AND release_date = v_target_date
            ) THEN
                v_start_ts := (v_target_date + v_pb.start_time) AT TIME ZONE 'Asia/Colombo';
                IF v_pb.end_time = '00:00:00'::TIME THEN
                    v_end_ts := ((v_target_date + INTERVAL '1 day') + '00:00:00'::TIME) AT TIME ZONE 'Asia/Colombo';
                ELSE
                    v_end_ts := (v_target_date + v_pb.end_time) AT TIME ZONE 'Asia/Colombo';
                END IF;
                IF COALESCE(v_buffer_minutes, 0) > 0 THEN
                    v_end_ts := v_end_ts + (v_buffer_minutes * INTERVAL '1 minute');
                END IF;
                v_slot_range := TSTZRANGE(v_start_ts, v_end_ts, '[)');

                -- Skip if a casual booking has already occupied this date/slot
                IF NOT EXISTS (
                    SELECT 1 FROM public.bookings
                    WHERE facility_id = v_pb.facility_id
                      AND status NOT IN ('cancelled', 'released')
                      AND slot_range && v_slot_range
                ) THEN
                    v_ref := v_pb.series_ref || '-' || TO_CHAR(v_target_date, 'YYYYMMDD');

                    BEGIN
                        INSERT INTO public.bookings (
                            booking_ref,
                            venue_id,
                            facility_id,
                            reservation_type,
                            permanent_booking_id,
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
                            booking_source
                        ) VALUES (
                            v_ref,
                            v_pb.venue_id,
                            v_pb.facility_id,
                            'permanent_instance',
                            v_pb.id,
                            v_pb.customer_name,
                            v_pb.customer_mobile,
                            v_pb.sport,
                            v_target_date,
                            v_pb.start_time,
                            v_pb.end_time,
                            v_pb.duration_hours,
                            v_pb.hourly_rate,
                            v_pb.price_per_occurrence,
                            'confirmed',
                            'pending_at_venue',
                            'permanent_series'
                        );
                        v_inserted_count := v_inserted_count + 1;
                    EXCEPTION WHEN exclusion_violation THEN
                        -- Safely skip if a concurrent transaction claimed this slot
                        NULL;
                    END;
                END IF;
            END IF;
        END IF;
        v_target_date := v_target_date + INTERVAL '1 day';
    END LOOP;

    RETURN v_inserted_count;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 8: Create Permanent Booking Series
CREATE OR REPLACE FUNCTION public.create_permanent_booking_series(
    p_facility_id UUID,
    p_customer_name TEXT,
    p_customer_mobile TEXT,
    p_sport TEXT,
    p_day_of_week INTEGER,
    p_start_time TIME,
    p_end_time TIME,
    p_effective_from DATE,
    p_effective_until DATE DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_fac public.facilities%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_calc_price NUMERIC;
    v_calc_rate NUMERIC;
    v_calc_hours NUMERIC;
    v_series_ref TEXT;
    v_random_suffix TEXT;
    v_pb public.permanent_bookings%ROWTYPE;
    v_test_date DATE;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_fac FROM public.facilities WHERE id = p_facility_id FOR UPDATE;
    IF v_fac.id IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_fac.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Venue admins can only create permanent bookings for their own venue.';
    END IF;

    IF NOT (p_sport = ANY(v_fac.sports)) THEN
        RAISE EXCEPTION 'Sport "%" is not offered at facility "%".', p_sport, v_fac.name;
    END IF;

    IF p_day_of_week NOT BETWEEN 0 AND 6 THEN
        RAISE EXCEPTION 'Day of week must be between 0 (Sunday) and 6 (Saturday).';
    END IF;

    IF p_effective_until IS NOT NULL AND p_effective_until < p_effective_from THEN
        RAISE EXCEPTION 'Effective end date cannot be earlier than start date.';
    END IF;

    v_test_date := p_effective_from + ((p_day_of_week - EXTRACT(DOW FROM p_effective_from)::int + 7) % 7);

    SELECT total_price, effective_hourly_rate, duration_hours
    INTO v_calc_price, v_calc_rate, v_calc_hours
    FROM public.calculate_booking_price(p_facility_id, v_test_date, p_start_time, p_end_time);

    v_random_suffix := LPAD(FLOOR(RANDOM() * 9000 + 1000)::TEXT, 4, '0');
    v_series_ref := 'PERM-' || v_random_suffix;

    INSERT INTO public.permanent_bookings (
        series_ref,
        venue_id,
        facility_id,
        customer_name,
        customer_mobile,
        sport,
        day_of_week,
        start_time,
        end_time,
        effective_from,
        effective_until,
        duration_hours,
        hourly_rate,
        price_per_occurrence,
        status,
        notes,
        created_by
    ) VALUES (
        v_series_ref,
        v_fac.venue_id,
        p_facility_id,
        TRIM(p_customer_name),
        REGEXP_REPLACE(p_customer_mobile, '\s+', '', 'g'),
        p_sport,
        p_day_of_week,
        p_start_time,
        p_end_time,
        p_effective_from,
        p_effective_until,
        v_calc_hours,
        v_calc_rate,
        v_calc_price,
        'active',
        p_notes,
        auth.uid()
    ) RETURNING * INTO v_pb;

    PERFORM public.fn_record_audit_log('CREATE_PERMANENT_SERIES', 'permanent_bookings', v_pb.id, v_fac.venue_id, jsonb_build_object('series_ref', v_series_ref));

    PERFORM public.materialize_permanent_occurrences(v_pb.id, 60);

    RETURN to_jsonb(v_pb);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 9: Release Permanent Booking Occurrence
CREATE OR REPLACE FUNCTION public.release_permanent_booking_occurrence(
    p_permanent_booking_id UUID,
    p_release_date DATE,
    p_reason TEXT DEFAULT 'Released by admin for customer bookings'
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_today DATE;
    v_updated_rows INTEGER;
    v_release public.permanent_booking_releases%ROWTYPE;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_pb FROM public.permanent_bookings WHERE id = p_permanent_booking_id;
    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_pb.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Cannot manage another venue''s permanent bookings.';
    END IF;

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    IF p_release_date < v_today THEN
        RAISE EXCEPTION 'Cannot release a past occurrence.';
    END IF;

    IF EXTRACT(DOW FROM p_release_date) != v_pb.day_of_week THEN
        RAISE EXCEPTION 'Release date does not match the recurring day of week for this series.';
    END IF;

    IF p_release_date < v_pb.effective_from OR (v_pb.effective_until IS NOT NULL AND p_release_date > v_pb.effective_until) THEN
        RAISE EXCEPTION 'Release date is outside the active effective range of this permanent series.';
    END IF;

    PERFORM id FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    UPDATE public.bookings
    SET status = 'released',
        updated_at = NOW()
    WHERE permanent_booking_id = v_pb.id
      AND booking_date = p_release_date
      AND status = 'confirmed';
    
    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows = 0 THEN
        RAISE EXCEPTION 'No confirmed occurrence found on % to release (may already be released or unmaterialized).', p_release_date;
    END IF;

    INSERT INTO public.permanent_booking_releases (
        permanent_booking_id,
        venue_id,
        release_date,
        reason,
        released_by
    ) VALUES (
        v_pb.id,
        v_pb.venue_id,
        p_release_date,
        p_reason,
        auth.uid()
    )
    ON CONFLICT (permanent_booking_id, release_date) DO UPDATE
    SET reason = EXCLUDED.reason, created_at = NOW()
    RETURNING * INTO v_release;

    PERFORM public.fn_record_audit_log('RELEASE_PERMANENT_OCCURRENCE', 'permanent_booking_releases', v_release.id, v_pb.venue_id, jsonb_build_object('release_date', p_release_date));

    RETURN to_jsonb(v_release);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 10: Un-Release (Reclaim) Permanent Occurrence
CREATE OR REPLACE FUNCTION public.unrelease_permanent_booking_occurrence(
    p_permanent_booking_id UUID,
    p_release_date DATE
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_updated_rows INTEGER;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_pb FROM public.permanent_bookings WHERE id = p_permanent_booking_id;
    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_pb.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Cannot manage another venue''s permanent bookings.';
    END IF;

    IF p_release_date < (NOW() AT TIME ZONE 'Asia/Colombo')::DATE THEN
        RAISE EXCEPTION 'Cannot reclaim a past occurrence.';
    END IF;

    PERFORM id FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    BEGIN
        -- Re-activate booking row (Physical GiST exclusion constraint blocks this if a replacement booking took the slot)
        UPDATE public.bookings
        SET status = 'confirmed',
            updated_at = NOW()
        WHERE permanent_booking_id = p_permanent_booking_id
          AND booking_date = p_release_date
          AND status = 'released';
    EXCEPTION WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Cannot reclaim this slot: An active customer booking has already claimed this released slot.';
    END;

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows = 0 THEN
        RAISE EXCEPTION 'No released occurrence found on % to reclaim.', p_release_date;
    END IF;

    DELETE FROM public.permanent_booking_releases
    WHERE permanent_booking_id = p_permanent_booking_id AND release_date = p_release_date;

    PERFORM public.fn_record_audit_log('RECLAIM_PERMANENT_OCCURRENCE', 'permanent_bookings', p_permanent_booking_id, v_pb.venue_id, jsonb_build_object('date', p_release_date));

    RETURN jsonb_build_object('success', TRUE, 'message', 'Permanent occurrence reclaimed successfully.');
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 11: Cancel Booking (Unified Authorization for Customers and Admins)
CREATE OR REPLACE FUNCTION public.cancel_booking(
    p_booking_id UUID,
    p_reason TEXT DEFAULT 'Cancelled by user'
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_id UUID;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_now TIMESTAMPTZ;
    v_booking_start TIMESTAMPTZ;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id FOR UPDATE;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    IF v_b.status = 'cancelled' THEN
        RETURN to_jsonb(v_b);
    END IF;

    IF v_b.status IN ('completed', 'released') THEN
        RAISE EXCEPTION 'Cannot cancel a booking that is %.', v_b.status;
    END IF;

    v_caller_id := auth.uid();
    IF v_caller_id IS NOT NULL THEN
        SELECT role, venue_id INTO v_caller_role, v_caller_venue 
        FROM public.profiles WHERE id = v_caller_id;
    END IF;

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_id IS NOT NULL AND v_b.customer_id IS NOT NULL AND v_b.customer_id = v_caller_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access Denied: You do not have permission to cancel this booking.';
    END IF;

    v_now := NOW() AT TIME ZONE 'Asia/Colombo';
    v_booking_start := (v_b.booking_date + v_b.start_time) AT TIME ZONE 'Asia/Colombo';

    IF v_caller_role = 'customer' AND v_booking_start <= v_now THEN
        RAISE EXCEPTION 'Cannot cancel a booking that has already started or elapsed.';
    END IF;

    UPDATE public.bookings
    SET status = 'cancelled',
        cancellation_reason = p_reason,
        cancelled_at = NOW(),
        cancelled_by = v_caller_id,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('CANCEL_BOOKING', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('reason', p_reason));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 12: Controlled Status Transitions & Audit (Admin Portal)
CREATE OR REPLACE FUNCTION public.admin_update_booking_status(
    p_booking_id UUID,
    p_new_status booking_status,
    p_cancellation_reason TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Cannot update booking of another venue.';
    END IF;

    IF v_b.status = 'confirmed' AND p_new_status NOT IN ('completed', 'cancelled', 'no-show') THEN
        RAISE EXCEPTION 'Invalid status transition from confirmed to %.', p_new_status;
    END IF;
    IF v_b.status IN ('completed', 'cancelled', 'no-show', 'released') THEN
        RAISE EXCEPTION 'Cannot change status of a % booking.', v_b.status;
    END IF;

    UPDATE public.bookings
    SET status = p_new_status,
        cancellation_reason = CASE WHEN p_new_status = 'cancelled' THEN p_cancellation_reason ELSE cancellation_reason END,
        cancelled_at = CASE WHEN p_new_status = 'cancelled' THEN NOW() ELSE cancelled_at END,
        cancelled_by = CASE WHEN p_new_status = 'cancelled' THEN auth.uid() ELSE cancelled_by END,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('UPDATE_BOOKING_STATUS', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('new_status', p_new_status));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 13: Controlled Payment Collection at Venue
CREATE OR REPLACE FUNCTION public.admin_collect_booking_payment(
    p_booking_id UUID,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Cannot collect payment for another venue.';
    END IF;

    IF v_b.status = 'cancelled' THEN
        RAISE EXCEPTION 'Cannot collect payment for a cancelled booking.';
    END IF;

    IF v_b.payment_status = 'collected_at_venue' THEN
        RETURN to_jsonb(v_b); -- Idempotent return
    END IF;

    UPDATE public.bookings
    SET payment_status = 'collected_at_venue',
        payment_collected_at = NOW(),
        notes = CASE WHEN p_notes IS NOT NULL THEN COALESCE(notes, '') || ' | ' || p_notes ELSE notes END,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('COLLECT_VENUE_PAYMENT', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('amount', v_b.total_price));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ----------------------------------------------------------------------------
-- 3. SERVICE ROLE EXECUTE GRANTS (Preserves REVOKE ALL FROM PUBLIC & authenticated grants)
-- ----------------------------------------------------------------------------
GRANT EXECUTE ON FUNCTION public.materialize_permanent_occurrences(UUID, INTEGER) TO service_role;
GRANT EXECUTE ON FUNCTION public.create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.release_permanent_booking_occurrence(UUID, DATE, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.unrelease_permanent_booking_occurrence(UUID, DATE) TO service_role;
GRANT EXECUTE ON FUNCTION public.cancel_booking(UUID, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.admin_update_booking_status(UUID, booking_status, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.admin_collect_booking_payment(UUID, TEXT) TO service_role;

-- Record corrective migration version
INSERT INTO public.schema_migrations (version)
VALUES ('20261205_000002_courtly_security_definer_auth_fix')
ON CONFLICT (version) DO NOTHING;

COMMIT;

