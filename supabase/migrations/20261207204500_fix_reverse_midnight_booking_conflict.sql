-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Fix Reverse Midnight Booking Conflict Check
-- ============================================================================
-- Closes the reverse cross-midnight normal-booking conflict gap in
-- public.create_permanent_booking_series():
--   When an existing non-cancelled/non-released booking sits on the following
--   calendar day (e.g., Sunday 00:00-01:00) and a new recurring series ends
--   at midnight on the preceding weekday (e.g., Saturday 23:00-00:00) with
--   facility buffer_minutes > 0, the recurring series' buffered TSTZRANGE
--   spills past 00:00 and conflicts with the Sunday booking.
--
-- Preserves exact function signature, return type, SECURITY DEFINER,
-- fixed search_path, authorization checks, facility FOR UPDATE locking,
-- grants, and same-day operating hours.
-- ============================================================================

BEGIN;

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
    v_ven public.venues%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_clean_phone TEXT;
    v_today DATE;
    v_start_min INTEGER;
    v_end_min INTEGER;
    v_buffer_minutes INTEGER := 0;
    v_buffered_end_min INTEGER;
    v_min_duration_minutes INTEGER;
    v_req_duration_minutes INTEGER;
    v_calc_price NUMERIC;
    v_calc_rate NUMERIC;
    v_calc_hours NUMERIC;
    v_series_ref TEXT;
    v_random_suffix TEXT;
    v_ref_attempts INTEGER := 0;
    v_pb public.permanent_bookings%ROWTYPE;
    v_test_date DATE;
    v_conflict_series_ref TEXT;
    v_conflict_booking_ref TEXT;
    v_conflict_booking_date DATE;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    IF p_facility_id IS NULL THEN
        RAISE EXCEPTION 'Facility ID is required.';
    END IF;

    -- Lock facility row first to serialize concurrent booking & series creation
    SELECT * INTO v_fac
    FROM public.facilities
    WHERE id = p_facility_id
    FOR UPDATE;

    IF v_fac.id IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue
    FROM public.profiles
    WHERE id = auth.uid();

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

    IF NOT v_fac.is_active THEN
        RAISE EXCEPTION 'Facility is currently inactive and not accepting recurring reservations.';
    END IF;

    SELECT * INTO v_ven
    FROM public.venues
    WHERE id = v_fac.venue_id;

    IF v_ven.id IS NULL THEN
        RAISE EXCEPTION 'Venue not found.';
    END IF;
    IF NOT v_ven.is_active THEN
        RAISE EXCEPTION 'Venue is currently inactive and not accepting recurring reservations.';
    END IF;

    -- Customer name & Sri Lankan mobile validation
    IF p_customer_name IS NULL OR TRIM(p_customer_name) = '' THEN
        RAISE EXCEPTION 'Customer full name is required.';
    END IF;

    IF p_customer_mobile IS NULL THEN
        RAISE EXCEPTION 'Valid Sri Lankan mobile number required (e.g., 0771234567 or +94771234567).';
    END IF;
    v_clean_phone := REGEXP_REPLACE(p_customer_mobile, '\s+', '', 'g');
    IF v_clean_phone !~ '^(?:\+94|0)?[1-9]\d{8}$' THEN
        RAISE EXCEPTION 'Valid Sri Lankan mobile number required (e.g., 0771234567 or +94771234567).';
    END IF;

    -- Sport validation
    IF p_sport IS NULL OR NOT (p_sport = ANY(v_fac.sports)) THEN
        RAISE EXCEPTION 'Sport "%" is not offered at facility "%". Offered sports: %',
            COALESCE(p_sport, ''), v_fac.name, array_to_string(v_fac.sports, ', ');
    END IF;

    -- Day of week validation
    IF p_day_of_week IS NULL OR p_day_of_week NOT BETWEEN 0 AND 6 THEN
        RAISE EXCEPTION 'Day of week must be between 0 (Sunday) and 6 (Saturday).';
    END IF;

    -- Time, alignment, and duration validation (same-day only; 00:00 = midnight end)
    IF p_start_time IS NULL OR p_end_time IS NULL THEN
        RAISE EXCEPTION 'Start time and end time are required.';
    END IF;

    IF EXTRACT(SECOND FROM p_start_time) != 0 OR EXTRACT(SECOND FROM p_end_time) != 0 THEN
        RAISE EXCEPTION 'Booking start and end times must have zero seconds (:00 or :30).';
    END IF;

    IF (EXTRACT(MINUTE FROM p_start_time) NOT IN (0, 30))
       OR (EXTRACT(MINUTE FROM p_end_time) NOT IN (0, 30)) THEN
        RAISE EXCEPTION 'Booking start and end times must be aligned to 30-minute intervals (:00 or :30).';
    END IF;

    v_start_min := (EXTRACT(HOUR FROM p_start_time) * 60 + EXTRACT(MINUTE FROM p_start_time))::INTEGER;
    v_end_min := CASE
        WHEN p_end_time = '00:00:00'::TIME THEN 1440
        ELSE (EXTRACT(HOUR FROM p_end_time) * 60 + EXTRACT(MINUTE FROM p_end_time))::INTEGER
    END;

    IF v_end_min <= v_start_min THEN
        RAISE EXCEPTION 'End time must be after start time.';
    END IF;

    v_min_duration_minutes := COALESCE(v_fac.slot_duration_minutes, 30);
    v_req_duration_minutes := v_end_min - v_start_min;

    IF v_req_duration_minutes < v_min_duration_minutes THEN
        RAISE EXCEPTION 'Booking duration (% min) must be at least the facility minimum (% min).',
            v_req_duration_minutes, v_min_duration_minutes;
    END IF;

    IF (v_req_duration_minutes % 30) != 0 THEN
        RAISE EXCEPTION 'Booking duration must be an exact multiple of 30 minutes.';
    END IF;

    -- Venue operating hours validation (same-day; 00:00 closing_time = end of day 1440)
    IF p_start_time < v_ven.opening_time THEN
        RAISE EXCEPTION 'Booking start time (%) is earlier than venue opening time (%).',
            p_start_time, v_ven.opening_time;
    END IF;

    IF v_ven.closing_time != '00:00:00'::TIME
       AND (p_end_time = '00:00:00'::TIME OR p_end_time > v_ven.closing_time) THEN
        RAISE EXCEPTION 'Booking end time (%) is later than venue closing time (%).',
            p_end_time, v_ven.closing_time;
    END IF;

    -- Effective date validation (prevent creating past recurring occurrences)
    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    IF p_effective_from IS NULL THEN
        RAISE EXCEPTION 'Effective start date is required.';
    END IF;
    IF p_effective_from < v_today THEN
        RAISE EXCEPTION 'Effective start date (%) cannot be in the past.', p_effective_from;
    END IF;
    IF p_effective_until IS NOT NULL AND p_effective_until < p_effective_from THEN
        RAISE EXCEPTION 'Effective end date cannot be earlier than start date.';
    END IF;

    v_test_date := p_effective_from + ((p_day_of_week - EXTRACT(DOW FROM p_effective_from)::INTEGER + 7) % 7);
    IF p_effective_until IS NOT NULL AND v_test_date > p_effective_until THEN
        RAISE EXCEPTION 'No occurrence of the selected weekday falls within the effective date range (% to %).',
            p_effective_from, p_effective_until;
    END IF;

    -- Reject if the first occurrence falls today in Asia/Colombo and has already started
    IF v_test_date = v_today
       AND ((v_test_date + p_start_time) AT TIME ZONE 'Asia/Colombo') <= NOW() THEN
        RAISE EXCEPTION 'First recurring occurrence on % at % has already started.',
            v_test_date, p_start_time;
    END IF;

    -- Buffer-aware conflict detection against other active permanent booking series
    -- Checks same weekday (offset 0) as well as adjacent weekdays (offsets -1, +1)
    -- so midnight-ending series whose buffer spills past 00:00 are symmetric in both directions.
    v_buffer_minutes := COALESCE(v_fac.buffer_minutes, 0);
    v_buffered_end_min := v_end_min + v_buffer_minutes;

    SELECT pb.series_ref
    INTO v_conflict_series_ref
    FROM public.permanent_bookings pb
    CROSS JOIN LATERAL (
        VALUES (0), (-1), (1)
    ) AS adj(day_offset)
    WHERE pb.facility_id = p_facility_id
      AND pb.status = 'active'
      AND pb.day_of_week = ((p_day_of_week + adj.day_offset + 7) % 7)
      AND daterange(
          (pb.effective_from - (adj.day_offset * INTERVAL '1 day'))::DATE,
          (CASE
              WHEN pb.effective_until IS NULL THEN 'infinity'::DATE
              ELSE (pb.effective_until - (adj.day_offset * INTERVAL '1 day'))::DATE
           END),
          '[]'
      ) && daterange(p_effective_from, COALESCE(p_effective_until, 'infinity'::DATE), '[]')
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
        RAISE EXCEPTION 'Cannot create recurring series: overlaps with existing active recurring series % (including %-minute facility buffer).',
            v_conflict_series_ref, v_buffer_minutes;
    END IF;

    -- Buffer-aware conflict detection against existing non-cancelled/non-released bookings:
    --   1. Same-day booking (DOW(b.booking_date) = p_day_of_week)
    --   2. Prior-day 00:00 booking whose buffer spills into p_day_of_week
    --   3. Following-day booking when the new recurring series ends at 00:00 with buffer > 0
    SELECT b.booking_ref, b.booking_date
    INTO v_conflict_booking_ref, v_conflict_booking_date
    FROM public.bookings b
    CROSS JOIN LATERAL (
        SELECT CASE
            WHEN EXTRACT(DOW FROM b.booking_date)::INTEGER = p_day_of_week THEN b.booking_date
            WHEN EXTRACT(DOW FROM (b.booking_date + INTERVAL '1 day')::DATE)::INTEGER = p_day_of_week
                 AND b.end_time = '00:00:00'::TIME THEN (b.booking_date + INTERVAL '1 day')::DATE
            ELSE (b.booking_date - INTERVAL '1 day')::DATE
        END AS occ_date
    ) AS occ
    WHERE b.facility_id = p_facility_id
      AND b.status NOT IN ('cancelled', 'released')
      AND b.booking_date >= (p_effective_from - INTERVAL '1 day')::DATE
      AND (p_effective_until IS NULL OR b.booking_date <= (p_effective_until + INTERVAL '1 day')::DATE)
      AND (
          EXTRACT(DOW FROM b.booking_date)::INTEGER = p_day_of_week
          OR (
              EXTRACT(DOW FROM (b.booking_date + INTERVAL '1 day')::DATE)::INTEGER = p_day_of_week
              AND b.end_time = '00:00:00'::TIME
          )
          OR (
              EXTRACT(DOW FROM (b.booking_date - INTERVAL '1 day')::DATE)::INTEGER = p_day_of_week
              AND p_end_time = '00:00:00'::TIME
              AND v_buffer_minutes > 0
          )
      )
      AND occ.occ_date >= p_effective_from
      AND (p_effective_until IS NULL OR occ.occ_date <= p_effective_until)
      AND b.slot_range && TSTZRANGE(
          (occ.occ_date + p_start_time) AT TIME ZONE 'Asia/Colombo',
          ((CASE
              WHEN p_end_time = '00:00:00'::TIME THEN (occ.occ_date + INTERVAL '1 day') + '00:00:00'::TIME
              ELSE occ.occ_date + p_end_time
           END) AT TIME ZONE 'Asia/Colombo') + (v_buffer_minutes * INTERVAL '1 minute'),
          '[)'
      )
    ORDER BY b.booking_date ASC, b.start_time ASC
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Cannot create recurring series: conflicts with existing booking % on % (including %-minute facility buffer).',
            v_conflict_booking_ref, v_conflict_booking_date, v_buffer_minutes;
    END IF;

    -- Authoritative occurrence pricing (no fallback; raises if pricing window is uncovered)
    SELECT total_price, effective_hourly_rate, duration_hours
    INTO v_calc_price, v_calc_rate, v_calc_hours
    FROM public.calculate_booking_price(p_facility_id, v_test_date, p_start_time, p_end_time);

    -- Generate unique series_ref with collision retry
    LOOP
        v_ref_attempts := v_ref_attempts + 1;
        v_random_suffix := LPAD(FLOOR(RANDOM() * 9000 + 1000)::TEXT, 4, '0');
        v_series_ref := 'PERM-' || v_random_suffix;

        EXIT WHEN NOT EXISTS (
            SELECT 1 FROM public.permanent_bookings WHERE series_ref = v_series_ref
        );

        IF v_ref_attempts >= 15 THEN
            RAISE EXCEPTION 'Unable to allocate unique recurring series reference. Please retry.';
        END IF;
    END LOOP;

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
        v_clean_phone,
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
        NULLIF(TRIM(COALESCE(p_notes, '')), ''),
        auth.uid()
    ) RETURNING * INTO v_pb;

    PERFORM public.fn_record_audit_log(
        'CREATE_PERMANENT_SERIES',
        'permanent_bookings',
        v_pb.id,
        v_fac.venue_id,
        jsonb_build_object('series_ref', v_series_ref)
    );

    PERFORM public.materialize_permanent_occurrences(v_pb.id, 60);

    RETURN to_jsonb(v_pb);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT) TO authenticated, service_role;

INSERT INTO public.schema_migrations (version)
VALUES ('20261207204500_fix_reverse_midnight_booking_conflict')
ON CONFLICT (version) DO NOTHING;

COMMIT;

