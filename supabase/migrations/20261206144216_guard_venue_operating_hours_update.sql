-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Guard Venue Operating Hours Updates
-- ============================================================================
-- Prevents venue operating-hour updates (opening_time / closing_time) from
-- invalidating existing future confirmed bookings or active recurring series,
-- while serializing against concurrent booking creation by locking the
-- venue's facility rows FOR UPDATE.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_guard_venue_operating_hours_update()
RETURNS TRIGGER AS $$
DECLARE
    v_open_min INTEGER;
    v_close_min INTEGER;
    v_today DATE;
    v_conflict_booking RECORD;
    v_conflict_series RECORD;
BEGIN
    IF NEW.opening_time IS NOT DISTINCT FROM OLD.opening_time
       AND NEW.closing_time IS NOT DISTINCT FROM OLD.closing_time THEN
        RETURN NEW;
    END IF;

    IF (EXTRACT(MINUTE FROM NEW.opening_time) NOT IN (0, 30))
       OR (EXTRACT(MINUTE FROM NEW.closing_time) NOT IN (0, 30)) THEN
        RAISE EXCEPTION 'Opening and closing times must be aligned to 30-minute intervals (:00 or :30).';
    END IF;

    v_open_min := (EXTRACT(HOUR FROM NEW.opening_time) * 60 + EXTRACT(MINUTE FROM NEW.opening_time))::INTEGER;
    v_close_min := CASE
        WHEN NEW.closing_time = '00:00:00'::TIME THEN 1440
        ELSE (EXTRACT(HOUR FROM NEW.closing_time) * 60 + EXTRACT(MINUTE FROM NEW.closing_time))::INTEGER
    END;

    IF v_close_min <= v_open_min THEN
        RAISE EXCEPTION 'Closing time must be later than opening time.';
    END IF;

    -- Serialize against concurrent create_guest_booking, create_admin_booking,
    -- and create_permanent_booking_series calls (which lock facilities FOR UPDATE).
    PERFORM id
    FROM public.facilities
    WHERE venue_id = NEW.id
    ORDER BY id
    FOR UPDATE;

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;

    SELECT id, booking_ref, booking_date, start_time, end_time
    INTO v_conflict_booking
    FROM public.bookings
    WHERE venue_id = NEW.id
      AND status = 'confirmed'
      AND booking_date >= v_today
      AND (
          (EXTRACT(HOUR FROM start_time) * 60 + EXTRACT(MINUTE FROM start_time))::INTEGER < v_open_min
          OR (
              CASE
                  WHEN end_time = '00:00:00'::TIME THEN 1440
                  ELSE (EXTRACT(HOUR FROM end_time) * 60 + EXTRACT(MINUTE FROM end_time))::INTEGER
              END
          ) > v_close_min
      )
    ORDER BY booking_date ASC, start_time ASC
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Cannot update venue operating hours: Existing future confirmed booking % on % (% - %) falls outside the proposed schedule.',
            v_conflict_booking.booking_ref,
            v_conflict_booking.booking_date,
            v_conflict_booking.start_time,
            v_conflict_booking.end_time;
    END IF;

    SELECT id, day_of_week, start_time, end_time
    INTO v_conflict_series
    FROM public.permanent_bookings
    WHERE venue_id = NEW.id
      AND status = 'active'
      AND (
          (EXTRACT(HOUR FROM start_time) * 60 + EXTRACT(MINUTE FROM start_time))::INTEGER < v_open_min
          OR (
              CASE
                  WHEN end_time = '00:00:00'::TIME THEN 1440
                  ELSE (EXTRACT(HOUR FROM end_time) * 60 + EXTRACT(MINUTE FROM end_time))::INTEGER
              END
          ) > v_close_min
      )
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Cannot update venue operating hours: Active recurring booking series (% - %) falls outside the proposed schedule.',
            v_conflict_series.start_time,
            v_conflict_series.end_time;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

DROP TRIGGER IF EXISTS trg_guard_venue_operating_hours_update ON public.venues;
CREATE TRIGGER trg_guard_venue_operating_hours_update
BEFORE UPDATE OF opening_time, closing_time ON public.venues
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_venue_operating_hours_update();

INSERT INTO public.schema_migrations (version)
VALUES ('20261206144216_guard_venue_operating_hours_update')
ON CONFLICT (version) DO NOTHING;

COMMIT;

