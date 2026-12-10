-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Permanent Booking Lifecycle RPCs
-- ============================================================================
-- Adds dedicated pause-cancellation tracking and SECURITY DEFINER lifecycle
-- management RPCs for recurring/permanent booking series:
--   0. public.permanent_booking_pause_cancellations (tracking table + RLS)
--   1. public.pause_permanent_booking_series(UUID, TEXT)
--   2. public.resume_permanent_booking_series(UUID)
--   3. public.cancel_permanent_booking_series(UUID, TEXT)
--
-- Lifecycle & Materialized Occurrence Rules:
--   - Direct writes to public.permanent_bookings and
--     public.permanent_booking_pause_cancellations remain revoked from client roles.
--   - All RPCs lock public.facilities FOR UPDATE before mutating series/bookings.
--   - Pausing atomically records ONLY the future unstarted 'confirmed' rows it
--     transitions to 'cancelled' in permanent_booking_pause_cancellations.
--   - Resuming reactivates ONLY occurrences present in
--     permanent_booking_pause_cancellations (never independently cancelled rows),
--     cleans up tracking rows on successful reactivation, and retains tracking
--     rows on exclusion_violation so a later resume retry remains possible.
--   - 'released', 'completed', 'no-show', and past/started occurrences are
--     always preserved (customer-released slots are never reclaimed).
--   - Cancelling a series clears its pause-tracking rows without restoring any
--     cancelled occurrences.
-- ============================================================================

BEGIN;

-- 0. Pause-Cancellation Tracking Table
CREATE TABLE IF NOT EXISTS public.permanent_booking_pause_cancellations (
    booking_id UUID PRIMARY KEY REFERENCES public.bookings(id) ON DELETE CASCADE,
    permanent_booking_id UUID NOT NULL REFERENCES public.permanent_bookings(id) ON DELETE CASCADE,
    venue_id UUID NOT NULL REFERENCES public.venues(id) ON DELETE CASCADE,
    paused_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    paused_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_perm_pause_cancels_series
    ON public.permanent_booking_pause_cancellations (permanent_booking_id, booking_id);

ALTER TABLE public.permanent_booking_pause_cancellations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Venue admins view own permanent pause tracking" ON public.permanent_booking_pause_cancellations;
CREATE POLICY "Venue admins view own permanent pause tracking"
    ON public.permanent_booking_pause_cancellations
    FOR SELECT
    TO authenticated
    USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

REVOKE ALL ON TABLE public.permanent_booking_pause_cancellations FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.permanent_booking_pause_cancellations TO authenticated;

-- 1. Pause Permanent Booking Series
CREATE OR REPLACE FUNCTION public.pause_permanent_booking_series(
    p_permanent_booking_id UUID,
    p_reason TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
    v_clean_reason TEXT;
    v_cancelled_count INTEGER := 0;
BEGIN
    IF p_permanent_booking_id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series ID is required.';
    END IF;

    SELECT * INTO v_pb
    FROM public.permanent_bookings
    WHERE id = p_permanent_booking_id;

    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue
    FROM public.profiles
    WHERE id = auth.uid();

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

    -- Lock facility row first to serialize against concurrent bookings/materialization
    PERFORM id
    FROM public.facilities
    WHERE id = v_pb.facility_id
    FOR UPDATE;

    -- Re-read series under facility lock
    SELECT * INTO v_pb
    FROM public.permanent_bookings
    WHERE id = p_permanent_booking_id
    FOR UPDATE;

    IF v_pb.status != 'active' THEN
        RAISE EXCEPTION 'Cannot pause a % recurring series. Only active series can be paused.', v_pb.status;
    END IF;

    v_clean_reason := COALESCE(
        NULLIF(TRIM(COALESCE(p_reason, '')), ''),
        'Recurring series paused by admin'
    );

    UPDATE public.permanent_bookings
    SET status = 'paused',
        updated_at = NOW()
    WHERE id = v_pb.id
    RETURNING * INTO v_pb;

    -- Atomically cancel only future unstarted 'confirmed' materialized occurrences
    -- and record their exact booking IDs in permanent_booking_pause_cancellations.
    -- Independently cancelled, 'released', 'completed', 'no-show', and past rows
    -- are untouched and never recorded.
    WITH cancelled_rows AS (
        UPDATE public.bookings
        SET status = 'cancelled',
            cancellation_reason = v_clean_reason,
            cancelled_at = NOW(),
            cancelled_by = auth.uid(),
            updated_at = NOW()
        WHERE permanent_booking_id = v_pb.id
          AND status = 'confirmed'
          AND ((booking_date + start_time) AT TIME ZONE 'Asia/Colombo') > NOW()
        RETURNING id
    ),
    tracked AS (
        INSERT INTO public.permanent_booking_pause_cancellations (
            booking_id,
            permanent_booking_id,
            venue_id,
            paused_by
        )
        SELECT id, v_pb.id, v_pb.venue_id, auth.uid()
        FROM cancelled_rows
        ON CONFLICT (booking_id) DO NOTHING
        RETURNING booking_id
    )
    SELECT COUNT(*) INTO v_cancelled_count FROM cancelled_rows;

    PERFORM public.fn_record_audit_log(
        'PAUSE_PERMANENT_SERIES',
        'permanent_bookings',
        v_pb.id,
        v_pb.venue_id,
        jsonb_build_object(
            'series_ref', v_pb.series_ref,
            'reason', v_clean_reason,
            'cancelled_future_occurrences', v_cancelled_count
        )
    );

    RETURN jsonb_build_object(
        'series', to_jsonb(v_pb),
        'cancelled_occurrences', v_cancelled_count
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 2. Resume Permanent Booking Series
CREATE OR REPLACE FUNCTION public.resume_permanent_booking_series(
    p_permanent_booking_id UUID
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_fac public.facilities%ROWTYPE;
    v_ven public.venues%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
    v_today DATE;
    v_horizon_end DATE;
    v_start_min INTEGER;
    v_end_min INTEGER;
    v_buffer_minutes INTEGER := 0;
    v_buffered_end_min INTEGER;
    v_conflict_series_ref TEXT;
    v_occ RECORD;
    v_reactivated_count INTEGER := 0;
    v_newly_materialized INTEGER := 0;
BEGIN
    IF p_permanent_booking_id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series ID is required.';
    END IF;

    SELECT * INTO v_pb
    FROM public.permanent_bookings
    WHERE id = p_permanent_booking_id;

    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue
    FROM public.profiles
    WHERE id = auth.uid();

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

    -- Lock facility row first to serialize against concurrent bookings/series/hours updates
    SELECT * INTO v_fac
    FROM public.facilities
    WHERE id = v_pb.facility_id
    FOR UPDATE;

    IF v_fac.id IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;
    IF NOT v_fac.is_active THEN
        RAISE EXCEPTION 'Cannot resume recurring series: facility "%" is currently inactive.', v_fac.name;
    END IF;

    SELECT * INTO v_ven
    FROM public.venues
    WHERE id = v_pb.venue_id;

    IF v_ven.id IS NULL THEN
        RAISE EXCEPTION 'Venue not found.';
    END IF;
    IF NOT v_ven.is_active THEN
        RAISE EXCEPTION 'Cannot resume recurring series: venue "%" is currently inactive.', v_ven.name;
    END IF;

    -- Re-read series under facility lock
    SELECT * INTO v_pb
    FROM public.permanent_bookings
    WHERE id = p_permanent_booking_id
    FOR UPDATE;

    IF v_pb.status != 'paused' THEN
        RAISE EXCEPTION 'Cannot resume a % recurring series. Only paused series can be resumed.', v_pb.status;
    END IF;

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    IF v_pb.effective_until IS NOT NULL AND v_pb.effective_until < v_today THEN
        RAISE EXCEPTION 'Cannot resume recurring series: its effective end date (%) has already passed.', v_pb.effective_until;
    END IF;

    -- Verify series still fits within the venue's current same-day operating hours
    IF v_pb.start_time < v_ven.opening_time
       OR (
           v_ven.closing_time != '00:00:00'::TIME
           AND (v_pb.end_time = '00:00:00'::TIME OR v_pb.end_time > v_ven.closing_time)
       ) THEN
        RAISE EXCEPTION 'Cannot resume recurring series: schedule (% - %) falls outside venue operating hours (% - %).',
            v_pb.start_time, v_pb.end_time, v_ven.opening_time, v_ven.closing_time;
    END IF;

    -- Check buffer-aware overlap against other active recurring series (including adjacent weekdays)
    v_start_min := (EXTRACT(HOUR FROM v_pb.start_time) * 60 + EXTRACT(MINUTE FROM v_pb.start_time))::INTEGER;
    v_end_min := CASE
        WHEN v_pb.end_time = '00:00:00'::TIME THEN 1440
        ELSE (EXTRACT(HOUR FROM v_pb.end_time) * 60 + EXTRACT(MINUTE FROM v_pb.end_time))::INTEGER
    END;
    v_buffer_minutes := COALESCE(v_fac.buffer_minutes, 0);
    v_buffered_end_min := v_end_min + v_buffer_minutes;

    SELECT pb.series_ref
    INTO v_conflict_series_ref
    FROM public.permanent_bookings pb
    CROSS JOIN LATERAL (
        VALUES (0), (-1), (1)
    ) AS adj(day_offset)
    WHERE pb.facility_id = v_pb.facility_id
      AND pb.id != v_pb.id
      AND pb.status = 'active'
      AND pb.day_of_week = ((v_pb.day_of_week + adj.day_offset + 7) % 7)
      AND daterange(
          (pb.effective_from - (adj.day_offset * INTERVAL '1 day'))::DATE,
          (CASE
              WHEN pb.effective_until IS NULL THEN 'infinity'::DATE
              ELSE (pb.effective_until - (adj.day_offset * INTERVAL '1 day'))::DATE
           END),
          '[]'
      ) && daterange(GREATEST(v_today, v_pb.effective_from), COALESCE(v_pb.effective_until, 'infinity'::DATE), '[]')
      AND int4range(
          (EXTRACT(HOUR FROM pb.start_time) * 60 + EXTRACT(MINUTE FROM pb.start_time))::INTEGER
              + (adj.day_offset * 1440),
          (CASE
              WHEN pb.end_time = '00:00:00'::TIME THEN 1440
              ELSE (EXTRACT(HOUR FROM pb.end_time) * 60 + EXTRACT(MINUTE FROM pb.end_time))::INTEGER
           END) + v_buffer_minutes + (adj.day_offset * 1440),
          '[)'
      ) && int4range(v_start_min, v_buffered_end_min, '[)')
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Cannot resume recurring series: overlaps with active recurring series % (including %-minute facility buffer).',
            v_conflict_series_ref, v_buffer_minutes;
    END IF;

    UPDATE public.permanent_bookings
    SET status = 'active',
        updated_at = NOW()
    WHERE id = v_pb.id
    RETURNING * INTO v_pb;

    -- Clean up expired past tracking rows that can no longer be reactivated
    DELETE FROM public.permanent_booking_pause_cancellations pc
    USING public.bookings b
    WHERE pc.booking_id = b.id
      AND pc.permanent_booking_id = v_pb.id
      AND ((b.booking_date + b.start_time) AT TIME ZONE 'Asia/Colombo') <= NOW();

    -- Re-activate ONLY future unstarted occurrences explicitly tracked in
    -- permanent_booking_pause_cancellations (never independently cancelled rows),
    -- skipping any released or customer-claimed slots while retaining tracking
    -- rows on exclusion_violation for a future retry.
    v_horizon_end := LEAST(
        v_today + 60,
        COALESCE(v_pb.effective_until, v_today + 60)
    );

    FOR v_occ IN
        SELECT b.id, b.booking_date
        FROM public.permanent_booking_pause_cancellations pc
        JOIN public.bookings b ON b.id = pc.booking_id
        WHERE pc.permanent_booking_id = v_pb.id
          AND b.permanent_booking_id = v_pb.id
          AND b.status = 'cancelled'
          AND b.booking_date >= GREATEST(v_today, v_pb.effective_from)
          AND b.booking_date <= v_horizon_end
          AND ((b.booking_date + b.start_time) AT TIME ZONE 'Asia/Colombo') > NOW()
          AND NOT EXISTS (
              SELECT 1 FROM public.permanent_booking_releases pbr
              WHERE pbr.permanent_booking_id = v_pb.id
                AND pbr.release_date = b.booking_date
          )
        ORDER BY b.booking_date ASC
    LOOP
        BEGIN
            UPDATE public.bookings
            SET status = 'confirmed',
                cancellation_reason = NULL,
                cancelled_at = NULL,
                cancelled_by = NULL,
                updated_at = NOW()
            WHERE id = v_occ.id;

            DELETE FROM public.permanent_booking_pause_cancellations
            WHERE booking_id = v_occ.id;

            v_reactivated_count := v_reactivated_count + 1;
        EXCEPTION
            WHEN exclusion_violation THEN
                -- Customer claimed this slot while the series was paused;
                -- retain tracking row so a later retry remains possible.
                NULL;
        END;
    END LOOP;

    -- Materialize any remaining future dates in the 60-day horizon
    v_newly_materialized := public.materialize_permanent_occurrences(v_pb.id, 60);

    PERFORM public.fn_record_audit_log(
        'RESUME_PERMANENT_SERIES',
        'permanent_bookings',
        v_pb.id,
        v_pb.venue_id,
        jsonb_build_object(
            'series_ref', v_pb.series_ref,
            'reactivated_occurrences', v_reactivated_count,
            'newly_materialized_occurrences', v_newly_materialized
        )
    );

    RETURN jsonb_build_object(
        'series', to_jsonb(v_pb),
        'reactivated_occurrences', v_reactivated_count,
        'newly_materialized_occurrences', v_newly_materialized
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 3. Cancel Permanent Booking Series
CREATE OR REPLACE FUNCTION public.cancel_permanent_booking_series(
    p_permanent_booking_id UUID,
    p_reason TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
    v_clean_reason TEXT;
    v_cancelled_count INTEGER := 0;
BEGIN
    IF p_permanent_booking_id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series ID is required.';
    END IF;

    SELECT * INTO v_pb
    FROM public.permanent_bookings
    WHERE id = p_permanent_booking_id;

    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue
    FROM public.profiles
    WHERE id = auth.uid();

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

    -- Lock facility row first to serialize against concurrent bookings/materialization
    PERFORM id
    FROM public.facilities
    WHERE id = v_pb.facility_id
    FOR UPDATE;

    -- Re-read series under facility lock
    SELECT * INTO v_pb
    FROM public.permanent_bookings
    WHERE id = p_permanent_booking_id
    FOR UPDATE;

    IF v_pb.status = 'cancelled' THEN
        RETURN jsonb_build_object(
            'series', to_jsonb(v_pb),
            'cancelled_occurrences', 0
        );
    END IF;

    IF v_pb.status = 'completed' THEN
        RAISE EXCEPTION 'Cannot cancel a completed recurring series.';
    END IF;

    v_clean_reason := COALESCE(
        NULLIF(TRIM(COALESCE(p_reason, '')), ''),
        'Recurring series cancelled by admin'
    );

    UPDATE public.permanent_bookings
    SET status = 'cancelled',
        updated_at = NOW()
    WHERE id = v_pb.id
    RETURNING * INTO v_pb;

    -- Cancel only future unstarted 'confirmed' materialized occurrences;
    -- preserve 'released', 'completed', 'no-show', and past/started rows.
    UPDATE public.bookings
    SET status = 'cancelled',
        cancellation_reason = v_clean_reason,
        cancelled_at = NOW(),
        cancelled_by = auth.uid(),
        updated_at = NOW()
    WHERE permanent_booking_id = v_pb.id
      AND status = 'confirmed'
      AND ((booking_date + start_time) AT TIME ZONE 'Asia/Colombo') > NOW();

    GET DIAGNOSTICS v_cancelled_count = ROW_COUNT;

    -- Clear pause-tracking rows since a cancelled series can never be resumed
    DELETE FROM public.permanent_booking_pause_cancellations
    WHERE permanent_booking_id = v_pb.id;

    PERFORM public.fn_record_audit_log(
        'CANCEL_PERMANENT_SERIES',
        'permanent_bookings',
        v_pb.id,
        v_pb.venue_id,
        jsonb_build_object(
            'series_ref', v_pb.series_ref,
            'reason', v_clean_reason,
            'cancelled_future_occurrences', v_cancelled_count
        )
    );

    RETURN jsonb_build_object(
        'series', to_jsonb(v_pb),
        'cancelled_occurrences', v_cancelled_count
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.pause_permanent_booking_series(UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.pause_permanent_booking_series(UUID, TEXT) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.resume_permanent_booking_series(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resume_permanent_booking_series(UUID) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.cancel_permanent_booking_series(UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cancel_permanent_booking_series(UUID, TEXT) TO authenticated, service_role;

INSERT INTO public.schema_migrations (version)
VALUES ('20261207210000_permanent_booking_lifecycle_rpcs')
ON CONFLICT (version) DO NOTHING;

COMMIT;
