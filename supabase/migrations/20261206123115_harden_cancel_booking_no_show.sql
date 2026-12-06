-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Harden public.cancel_booking against no-show
-- ============================================================================
-- Rejects cancellation of 'no-show' bookings alongside 'completed' and
-- 'released', while preserving 'confirmed' cancellation, 'cancelled'
-- idempotency, row locking (FOR UPDATE), tenant isolation, audit logging,
-- SECURITY DEFINER / search_path, and existing EXECUTE grants.
-- ============================================================================

BEGIN;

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

    IF v_b.status = 'cancelled' THEN
        RETURN to_jsonb(v_b);
    END IF;

    IF v_b.status IN ('completed', 'no-show', 'released') THEN
        RAISE EXCEPTION 'Cannot cancel a booking that is %.', v_b.status;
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

REVOKE ALL ON FUNCTION public.cancel_booking(UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cancel_booking(UUID, TEXT) TO authenticated, service_role;

INSERT INTO public.schema_migrations (version)
VALUES ('20261206123115_harden_cancel_booking_no_show')
ON CONFLICT (version) DO NOTHING;

COMMIT;

