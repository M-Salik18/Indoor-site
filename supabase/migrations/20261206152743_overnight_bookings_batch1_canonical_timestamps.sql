-- ============================================================================
-- COURTLY OVERNIGHT HOURS — BATCH 1: Canonical Booking Timestamps
-- ============================================================================
-- 1. Adds start_at TIMESTAMPTZ and end_at TIMESTAMPTZ to public.bookings while
--    preserving booking_date, start_time, and end_time for compatibility.
-- 2. Backfills all existing bookings in Asia/Colombo (preserving end_time =
--    '00:00:00' as next-day midnight) and verifies 100% backfill consistency.
-- 3. Sets start_at / end_at NOT NULL and replaces single-day
--    check_booking_time_order with check_booking_canonical_order.
-- 4. Updates fn_compute_booking_slot_range() and
--    fn_cascade_facility_buffer_change() to derive slot_range from canonical
--    timestamps and keep legacy columns synchronized.
-- ============================================================================

BEGIN;

SET LOCAL timezone = 'Asia/Colombo';

-- 1. Add canonical timestamp columns
ALTER TABLE public.bookings
    ADD COLUMN IF NOT EXISTS start_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS end_at TIMESTAMPTZ;

-- 2. Backfill existing bookings safely using Asia/Colombo
UPDATE public.bookings
SET
    start_at = (booking_date + start_time) AT TIME ZONE 'Asia/Colombo',
    end_at = CASE
        WHEN end_time = '00:00:00'::TIME THEN
            ((booking_date + INTERVAL '1 day') + '00:00:00'::TIME) AT TIME ZONE 'Asia/Colombo'
        WHEN end_time < start_time THEN
            ((booking_date + INTERVAL '1 day') + end_time) AT TIME ZONE 'Asia/Colombo'
        ELSE
            (booking_date + end_time) AT TIME ZONE 'Asia/Colombo'
    END
WHERE start_at IS NULL OR end_at IS NULL;

-- 3. Verify backfill completeness and Asia/Colombo consistency before NOT NULL
DO $$
DECLARE
    v_invalid_count INTEGER;
BEGIN
    SELECT COUNT(*)
    INTO v_invalid_count
    FROM public.bookings
    WHERE start_at IS NULL
       OR end_at IS NULL
       OR end_at <= start_at
       OR (start_at AT TIME ZONE 'Asia/Colombo')::DATE IS DISTINCT FROM booking_date
       OR (start_at AT TIME ZONE 'Asia/Colombo')::TIME IS DISTINCT FROM start_time
       OR (end_at AT TIME ZONE 'Asia/Colombo')::TIME IS DISTINCT FROM end_time;

    IF v_invalid_count > 0 THEN
        RAISE EXCEPTION 'Backfill verification failed: % booking row(s) have inconsistent or NULL canonical timestamps.', v_invalid_count;
    END IF;
END $$;

-- 4. Enforce NOT NULL and canonical time-order constraint
ALTER TABLE public.bookings
    ALTER COLUMN start_at SET NOT NULL,
    ALTER COLUMN end_at SET NOT NULL;

ALTER TABLE public.bookings
    DROP CONSTRAINT IF EXISTS check_booking_time_order;

ALTER TABLE public.bookings
    DROP CONSTRAINT IF EXISTS check_booking_canonical_order;

ALTER TABLE public.bookings
    ADD CONSTRAINT check_booking_canonical_order CHECK (
        end_at > start_at
        AND (end_at - start_at) <= INTERVAL '24 hours'
    );

CREATE INDEX IF NOT EXISTS idx_bookings_facility_start_at
    ON public.bookings (facility_id, start_at);

-- 5. Update Trigger C: Compute canonical timestamps, sync legacy fields, and compute slot_range
CREATE OR REPLACE FUNCTION public.fn_compute_booking_slot_range()
RETURNS TRIGGER AS $$
DECLARE
    v_buffer_minutes INTEGER := 0;
    v_end_with_buffer TIMESTAMPTZ;
    v_canonical_changed BOOLEAN := FALSE;
    v_legacy_changed BOOLEAN := FALSE;
    v_expected_date DATE;
    v_expected_start TIME;
    v_expected_end TIME;
BEGIN
    SELECT buffer_minutes INTO v_buffer_minutes
    FROM public.facilities WHERE id = NEW.facility_id;

    IF TG_OP = 'INSERT' THEN
        IF (NEW.start_at IS NULL) <> (NEW.end_at IS NULL) THEN
            RAISE EXCEPTION 'Both start_at and end_at must be provided together.';
        END IF;

        IF NEW.start_at IS NOT NULL AND NEW.end_at IS NOT NULL THEN
            v_expected_date := (NEW.start_at AT TIME ZONE 'Asia/Colombo')::DATE;
            v_expected_start := (NEW.start_at AT TIME ZONE 'Asia/Colombo')::TIME;
            v_expected_end := (NEW.end_at AT TIME ZONE 'Asia/Colombo')::TIME;

            IF (NEW.booking_date IS NOT NULL AND NEW.booking_date IS DISTINCT FROM v_expected_date)
               OR (NEW.start_time IS NOT NULL AND NEW.start_time IS DISTINCT FROM v_expected_start)
               OR (NEW.end_time IS NOT NULL AND NEW.end_time IS DISTINCT FROM v_expected_end) THEN
                RAISE EXCEPTION 'Canonical timestamps (start_at, end_at) conflict with legacy (booking_date, start_time, end_time).';
            END IF;

            NEW.booking_date := v_expected_date;
            NEW.start_time := v_expected_start;
            NEW.end_time := v_expected_end;
        ELSE
            IF NEW.booking_date IS NULL OR NEW.start_time IS NULL OR NEW.end_time IS NULL THEN
                RAISE EXCEPTION 'Booking requires either (start_at, end_at) or (booking_date, start_time, end_time).';
            END IF;
            NEW.start_at := (NEW.booking_date + NEW.start_time) AT TIME ZONE 'Asia/Colombo';
            IF NEW.end_time <= NEW.start_time THEN
                NEW.end_at := ((NEW.booking_date + INTERVAL '1 day') + NEW.end_time) AT TIME ZONE 'Asia/Colombo';
            ELSE
                NEW.end_at := (NEW.booking_date + NEW.end_time) AT TIME ZONE 'Asia/Colombo';
            END IF;
        END IF;
    ELSE
        v_canonical_changed := (NEW.start_at IS DISTINCT FROM OLD.start_at)
                            OR (NEW.end_at IS DISTINCT FROM OLD.end_at);
        v_legacy_changed := (NEW.booking_date IS DISTINCT FROM OLD.booking_date)
                         OR (NEW.start_time IS DISTINCT FROM OLD.start_time)
                         OR (NEW.end_time IS DISTINCT FROM OLD.end_time);

        IF v_canonical_changed THEN
            IF NEW.start_at IS NULL OR NEW.end_at IS NULL THEN
                RAISE EXCEPTION 'Canonical timestamps (start_at, end_at) cannot be NULL.';
            END IF;

            v_expected_date := (NEW.start_at AT TIME ZONE 'Asia/Colombo')::DATE;
            v_expected_start := (NEW.start_at AT TIME ZONE 'Asia/Colombo')::TIME;
            v_expected_end := (NEW.end_at AT TIME ZONE 'Asia/Colombo')::TIME;

            IF v_legacy_changed AND (
                NEW.booking_date IS DISTINCT FROM v_expected_date
                OR NEW.start_time IS DISTINCT FROM v_expected_start
                OR NEW.end_time IS DISTINCT FROM v_expected_end
            ) THEN
                RAISE EXCEPTION 'Conflicting canonical (start_at, end_at) and legacy (booking_date, start_time, end_time) values in UPDATE.';
            END IF;

            NEW.booking_date := v_expected_date;
            NEW.start_time := v_expected_start;
            NEW.end_time := v_expected_end;
        ELSIF v_legacy_changed THEN
            IF NEW.booking_date IS NULL OR NEW.start_time IS NULL OR NEW.end_time IS NULL THEN
                RAISE EXCEPTION 'Legacy booking fields (booking_date, start_time, end_time) cannot be NULL.';
            END IF;
            NEW.start_at := (NEW.booking_date + NEW.start_time) AT TIME ZONE 'Asia/Colombo';
            IF NEW.end_time <= NEW.start_time THEN
                NEW.end_at := ((NEW.booking_date + INTERVAL '1 day') + NEW.end_time) AT TIME ZONE 'Asia/Colombo';
            ELSE
                NEW.end_at := (NEW.booking_date + NEW.end_time) AT TIME ZONE 'Asia/Colombo';
            END IF;
        END IF;
    END IF;

    v_end_with_buffer := NEW.end_at;
    IF COALESCE(v_buffer_minutes, 0) > 0 THEN
        v_end_with_buffer := v_end_with_buffer + (v_buffer_minutes * INTERVAL '1 minute');
    END IF;

    NEW.slot_range := TSTZRANGE(NEW.start_at, v_end_with_buffer, '[)');
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

DROP TRIGGER IF EXISTS trg_compute_booking_slot_range ON public.bookings;
CREATE TRIGGER trg_compute_booking_slot_range
BEFORE INSERT OR UPDATE OF booking_date, start_time, end_time, start_at, end_at, facility_id ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.fn_compute_booking_slot_range();

-- 6. Update Trigger C2: Cascade Facility Buffer Changes using canonical timestamps
CREATE OR REPLACE FUNCTION public.fn_cascade_facility_buffer_change()
RETURNS TRIGGER AS $$
DECLARE
    v_booking RECORD;
    v_end_ts TIMESTAMPTZ;
    v_new_range TSTZRANGE;
BEGIN
    IF OLD.buffer_minutes IS DISTINCT FROM NEW.buffer_minutes THEN
        FOR v_booking IN
            SELECT id, start_at, end_at, booking_date, start_time, end_time
            FROM public.bookings
            WHERE facility_id = NEW.id
              AND end_at > NOW()
              AND status = 'confirmed'
            ORDER BY start_at ASC
        LOOP
            v_end_ts := v_booking.end_at;
            IF COALESCE(NEW.buffer_minutes, 0) > 0 THEN
                v_end_ts := v_end_ts + (NEW.buffer_minutes * INTERVAL '1 minute');
            END IF;

            v_new_range := TSTZRANGE(v_booking.start_at, v_end_ts, '[)');

            BEGIN
                UPDATE public.bookings
                SET slot_range = v_new_range,
                    updated_at = NOW()
                WHERE id = v_booking.id;
            EXCEPTION WHEN exclusion_violation THEN
                RAISE EXCEPTION 'Cannot update facility buffer: Existing future confirmed booking on % (% - %) conflicts under the new buffer of % minutes.',
                    v_booking.booking_date, v_booking.start_time, v_booking.end_time, NEW.buffer_minutes;
            END;
        END LOOP;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

DROP TRIGGER IF EXISTS trg_cascade_facility_buffer_change ON public.facilities;
CREATE TRIGGER trg_cascade_facility_buffer_change
AFTER UPDATE OF buffer_minutes ON public.facilities
FOR EACH ROW EXECUTE FUNCTION public.fn_cascade_facility_buffer_change();

INSERT INTO public.schema_migrations (version)
VALUES ('20261206152743_overnight_bookings_batch1_canonical_timestamps')
ON CONFLICT (version) DO NOTHING;

COMMIT;

