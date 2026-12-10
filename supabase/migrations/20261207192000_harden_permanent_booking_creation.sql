-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Harden Permanent / Recurring Booking Creation
-- ============================================================================
-- Hardens public.create_permanent_booking_series() and
-- public.materialize_permanent_occurrences() with full database-level
-- validation, operating-hour enforcement, buffer-aware conflict detection
-- against both normal bookings and active permanent series, facility/venue
-- active checks, authoritative pricing via calculate_booking_price(), and
-- serialized facility locking.
--
-- NOTE: Same-day operating hours only (overnight support remains deferred).
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.materialize_permanent_occurrences(
    p_permanent_booking_id UUID,
    p_horizon_days INTEGER DEFAULT 60
)
RETURNS INTEGER AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_fac public.facilities%ROWTYPE;
    v_ven public.venues%ROWTYPE;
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
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    IF v_pb.status != 'active' THEN
        RAISE EXCEPTION 'Cannot materialize occurrences for a % series.', v_pb.status;
    END IF;

    IF p_horizon_days IS NULL OR p_horizon_days < 7 OR p_horizon_days > 90 THEN
        RAISE EXCEPTION 'Materialization horizon must be between 7 and 90 days.';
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
        RAISE EXCEPTION 'Access Denied: Unauthorized to materialize occurrences for this venue.';
    END IF;

    -- Lock facility row to serialize against concurrent bookings, buffer updates, and series edits
    SELECT * INTO v_fac
    FROM public.facilities
    WHERE id = v_pb.facility_id
    FOR UPDATE;

    IF v_fac.id IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;
    IF NOT v_fac.is_active THEN
        RAISE EXCEPTION 'Cannot materialize occurrences: facility "%" is currently inactive.', v_fac.name;
    END IF;

    SELECT * INTO v_ven
    FROM public.venues
    WHERE id = v_pb.venue_id;

    IF v_ven.id IS NULL THEN
        RAISE EXCEPTION 'Venue not found.';
    END IF;
    IF NOT v_ven.is_active THEN
        RAISE EXCEPTION 'Cannot materialize occurrences: venue "%" is currently inactive.', v_ven.name;
    END IF;

    v_buffer_minutes := COALESCE(v_fac.buffer_minutes, 0);
    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    v_target_date := GREATEST(v_today, v_pb.effective_from);
    v_end_date := LEAST(
        v_today + p_horizon_days,
        COALESCE(v_pb.effective_until, v_today + p_horizon_days)
    );

    WHILE v_target_date <= v_end_date LOOP
        IF EXTRACT(DOW FROM v_target_date) = v_pb.day_of_week THEN
            IF NOT EXISTS (
                SELECT 1 FROM public.bookings
                WHERE permanent_booking_id = v_pb.id
                  AND booking_date = v_target_date
            ) AND NOT EXISTS (
                SELECT 1 FROM public.permanent_booking_releases
                WHERE permanent_booking_id = v_pb.id
                  AND release_date = v_target_date
            ) THEN
                v_start_ts := (v_target_date + v_pb.start_time) AT TIME ZONE 'Asia/Colombo';
                IF v_pb.end_time = '00:00:00'::TIME THEN
                    v_end_ts := ((v_target_date + INTERVAL '1 day') + '00:00:00'::TIME) AT TIME ZONE 'Asia/Colombo';
                ELSE
                    v_end_ts := (v_target_date + v_pb.end_time) AT TIME ZONE 'Asia/Colombo';
                END IF;
                IF v_buffer_minutes > 0 THEN
                    v_end_ts := v_end_ts + (v_buffer_minutes * INTERVAL '1 minute');
                END IF;
                v_slot_range := TSTZRANGE(v_start_ts, v_end_ts, '[)');

                -- Skip if a non-cancelled/non-released booking already occupies this buffered slot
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
                    EXCEPTION
                        WHEN exclusion_violation THEN
                            -- Narrowly skip only if a concurrent transaction claimed the overlapping slot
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

    -- Buffer-aware conflict detection against other active permanent booking series
    v_buffer_minutes := COALESCE(v_fac.buffer_minutes, 0);
    v_buffered_end_min := v_end_min + v_buffer_minutes;

    SELECT pb.series_ref
    INTO v_conflict_series_ref
    FROM public.permanent_bookings pb
    WHERE pb.facility_id = p_facility_id
      AND pb.status = 'active'
      AND pb.day_of_week = p_day_of_week
      AND daterange(pb.effective_from, COALESCE(pb.effective_until, 'infinity'::date), '[]')
          && daterange(p_effective_from, COALESCE(p_effective_until, 'infinity'::date), '[]')
      AND int4range(
          (EXTRACT(HOUR FROM pb.start_time) * 60 + EXTRACT(MINUTE FROM pb.start_time))::INTEGER,
          (CASE
              WHEN pb.end_time = '00:00:00'::TIME THEN 1440
              ELSE (EXTRACT(HOUR FROM pb.end_time) * 60 + EXTRACT(MINUTE FROM pb.end_time))::INTEGER
           END) + v_buffer_minutes,
          '[)'
      ) && int4range(v_start_min, v_buffered_end_min, '[)')
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Cannot create recurring series: overlaps with existing active recurring series % (including %-minute facility buffer).',
            v_conflict_series_ref, v_buffer_minutes;
    END IF;

    -- Buffer-aware conflict detection against existing non-cancelled/non-released bookings
    SELECT b.booking_ref, b.booking_date
    INTO v_conflict_booking_ref, v_conflict_booking_date
    FROM public.bookings b
    WHERE b.facility_id = p_facility_id
      AND b.status NOT IN ('cancelled', 'released')
      AND b.booking_date >= p_effective_from
      AND (p_effective_until IS NULL OR b.booking_date <= p_effective_until)
      AND EXTRACT(DOW FROM b.booking_date)::INTEGER = p_day_of_week
      AND b.slot_range && TSTZRANGE(
          (b.booking_date + p_start_time) AT TIME ZONE 'Asia/Colombo',
          ((CASE
              WHEN p_end_time = '00:00:00'::TIME THEN (b.booking_date + INTERVAL '1 day') + '00:00:00'::TIME
              ELSE b.booking_date + p_end_time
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

REVOKE ALL ON FUNCTION public.materialize_permanent_occurrences(UUID, INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.materialize_permanent_occurrences(UUID, INTEGER) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT) TO authenticated, service_role;

INSERT INTO public.schema_migrations (version)
VALUES ('20261207192000_harden_permanent_booking_creation')
ON CONFLICT (version) DO NOTHING;

COMMIT;

