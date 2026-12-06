-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Enforce Explicit Pricing Rules in DB
-- ============================================================================
-- Removes the silent fallback to venues.starting_price_per_hour / 2000.00 in
-- public.calculate_booking_price(UUID, DATE, TIME, TIME) so any booking or
-- price quote for an unconfigured facility or uncovered time window raises
-- an exception at the database layer.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.calculate_booking_price(
    p_facility_id UUID,
    p_booking_date DATE,
    p_start_time TIME,
    p_end_time TIME
)
RETURNS TABLE (
    total_price NUMERIC,
    effective_hourly_rate NUMERIC,
    duration_hours NUMERIC
) AS $$
DECLARE
    v_venue_id UUID;
    v_is_weekend BOOLEAN;
    v_day_type day_type;
    v_start_min INTEGER;
    v_end_min INTEGER;
    v_curr_min INTEGER;
    v_slot_price NUMERIC := 0;
    v_step_rate NUMERIC;
    v_total_hours NUMERIC;
BEGIN
    SELECT f.venue_id
    INTO v_venue_id
    FROM public.facilities f
    JOIN public.venues v ON v.id = f.venue_id
    WHERE f.id = p_facility_id;

    IF v_venue_id IS NULL THEN
        RAISE EXCEPTION 'Facility not found';
    END IF;

    IF (EXTRACT(MINUTE FROM p_start_time) NOT IN (0, 30)) OR (EXTRACT(MINUTE FROM p_end_time) NOT IN (0, 30)) THEN
        RAISE EXCEPTION 'Booking start and end times must be aligned to 30-minute intervals (:00 or :30).';
    END IF;

    v_is_weekend := EXTRACT(DOW FROM p_booking_date) IN (0, 6);
    v_day_type := CASE WHEN v_is_weekend THEN 'weekend'::day_type ELSE 'weekday'::day_type END;

    v_start_min := EXTRACT(HOUR FROM p_start_time) * 60 + EXTRACT(MINUTE FROM p_start_time);
    v_end_min := CASE WHEN p_end_time = '00:00:00'::TIME THEN 1440 
                      ELSE EXTRACT(HOUR FROM p_end_time) * 60 + EXTRACT(MINUTE FROM p_end_time) END;

    IF v_end_min <= v_start_min THEN
        RAISE EXCEPTION 'End time must be after start time';
    END IF;

    v_total_hours := (v_end_min - v_start_min)::NUMERIC / 60.0;

    v_curr_min := v_start_min;
    WHILE v_curr_min < v_end_min LOOP
        v_step_rate := NULL; -- Reset step rate so prior iteration values are never retained

        SELECT price_per_hour INTO v_step_rate
        FROM public.pricing_rules
        WHERE facility_id = p_facility_id
          AND (day_type = 'all' OR day_type = v_day_type)
          AND v_curr_min >= start_minutes AND v_curr_min < end_minutes
        ORDER BY (day_type = v_day_type) DESC, price_per_hour DESC
        LIMIT 1;

        IF v_step_rate IS NULL THEN
            RAISE EXCEPTION 'Pricing is not configured for this facility and selected time window.';
        END IF;

        v_slot_price := v_slot_price + (v_step_rate * 0.5);
        v_curr_min := v_curr_min + 30;
    END LOOP;

    total_price := ROUND(v_slot_price, 2);
    duration_hours := ROUND(v_total_hours, 2);
    effective_hourly_rate := ROUND(v_slot_price / v_total_hours, 2);
    RETURN NEXT;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.calculate_booking_price(UUID, DATE, TIME, TIME) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.calculate_booking_price(UUID, DATE, TIME, TIME) TO anon, authenticated;

INSERT INTO public.schema_migrations (version)
VALUES ('20261206135604_harden_calculate_booking_price_no_fallback')
ON CONFLICT (version) DO NOTHING;

COMMIT;

