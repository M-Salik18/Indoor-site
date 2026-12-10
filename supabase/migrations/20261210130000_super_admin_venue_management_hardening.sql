-- Courtly additive migration: harden venue writes and venue lifecycle concurrency.
-- Apply after 20261210120000_super_admin_venue_management.sql.
-- This migration is intentionally unapplied by the batch.

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_lock_venue_lifecycle(p_venue_id UUID)
RETURNS VOID AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('courtly_venue_lifecycle:' || p_venue_id::TEXT));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

CREATE OR REPLACE FUNCTION public.update_venue_admin_settings(
    p_venue_id UUID,
    p_payload JSONB
)
RETURNS JSONB AS $$
DECLARE
    v_role TEXT;
    v_profile_venue UUID;
    v_existing public.venues%ROWTYPE;
    v_updated public.venues%ROWTYPE;
    v_name TEXT;
    v_district TEXT;
    v_city TEXT;
    v_address TEXT;
    v_phone TEXT;
    v_email TEXT;
    v_description TEXT;
    v_opening_time TIME;
    v_closing_time TIME;
    v_opening_hours TEXT;
    v_close_min INTEGER;
    v_open_min INTEGER;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    SELECT role::TEXT, venue_id
    INTO v_role, v_profile_venue
    FROM public.profiles
    WHERE id = auth.uid();

    IF NOT FOUND OR v_role IS NULL THEN
        RAISE EXCEPTION 'Access Denied: An administrator profile is required.';
    END IF;
    IF p_venue_id IS NULL THEN
        RAISE EXCEPTION 'Venue ID is required.';
    END IF;
    IF v_role = 'venue_admin' AND v_profile_venue IS DISTINCT FROM p_venue_id THEN
        RAISE EXCEPTION 'Tenant Violation: Venue administrators can only update their own venue.';
    END IF;
    IF v_role NOT IN ('venue_admin', 'super_admin') OR (v_role = 'venue_admin' AND v_profile_venue IS NULL) THEN
        RAISE EXCEPTION 'Access Denied: Venue administrator or super administrator role required.';
    END IF;
    IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Venue settings payload must be a JSON object.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM jsonb_object_keys(p_payload) AS payload_key
        WHERE payload_key NOT IN (
            'name', 'district', 'city', 'address', 'phone', 'email',
            'description', 'opening_time', 'closing_time', 'opening_hours'
        )
    ) THEN
        RAISE EXCEPTION 'Venue settings payload contains an unsupported or platform-controlled field.';
    END IF;

    SELECT * INTO v_existing
    FROM public.venues
    WHERE id = p_venue_id
    FOR UPDATE;
    IF v_existing.id IS NULL THEN
        RAISE EXCEPTION 'Venue not found.';
    END IF;

    v_name := BTRIM(COALESCE(p_payload->>'name', v_existing.name));
    v_district := BTRIM(COALESCE(p_payload->>'district', v_existing.district));
    v_city := BTRIM(COALESCE(p_payload->>'city', v_existing.city));
    v_address := BTRIM(COALESCE(p_payload->>'address', v_existing.address));
    v_phone := BTRIM(COALESCE(p_payload->>'phone', v_existing.phone));
    v_email := LOWER(BTRIM(COALESCE(p_payload->>'email', v_existing.email)));
    v_description := COALESCE(p_payload->>'description', v_existing.description, '');

    BEGIN
        v_opening_time := COALESCE(NULLIF(p_payload->>'opening_time', '')::TIME, v_existing.opening_time);
        v_closing_time := COALESCE(NULLIF(p_payload->>'closing_time', '')::TIME, v_existing.closing_time);
    EXCEPTION WHEN invalid_text_representation OR datetime_field_overflow THEN
        RAISE EXCEPTION 'Invalid venue operating hours.';
    END;

    v_open_min := (EXTRACT(HOUR FROM v_opening_time) * 60 + EXTRACT(MINUTE FROM v_opening_time))::INTEGER;
    v_close_min := CASE WHEN v_closing_time = '00:00:00'::TIME THEN 1440
                        ELSE (EXTRACT(HOUR FROM v_closing_time) * 60 + EXTRACT(MINUTE FROM v_closing_time))::INTEGER END;
    IF LENGTH(v_name) < 2 OR LENGTH(v_name) > 120
       OR v_district NOT IN ('Kandy', 'Colombo', 'Gampaha', 'Kurunegala', 'Galle', 'Matara', 'Kalutara')
       OR LENGTH(v_city) < 2 OR LENGTH(v_city) > 80
       OR LENGTH(v_address) < 5 OR LENGTH(v_address) > 250
       OR v_phone !~ '^[+0-9][0-9 ()-]{6,29}$'
       OR LENGTH(v_email) > 120 OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
       OR LENGTH(v_description) > 1500
       OR EXTRACT(MINUTE FROM v_opening_time) NOT IN (0, 30)
       OR EXTRACT(MINUTE FROM v_closing_time) NOT IN (0, 30)
       OR v_close_min <= v_open_min THEN
        RAISE EXCEPTION 'Invalid venue business information.';
    END IF;

    v_opening_hours := COALESCE(NULLIF(BTRIM(p_payload->>'opening_hours'), ''), v_existing.opening_hours);

    UPDATE public.venues
    SET name = v_name,
        district = v_district,
        city = v_city,
        address = v_address,
        phone = v_phone,
        email = v_email,
        description = v_description,
        opening_time = v_opening_time,
        closing_time = v_closing_time,
        opening_hours = v_opening_hours,
        updated_at = NOW()
    WHERE id = p_venue_id
    RETURNING * INTO v_updated;

    PERFORM public.fn_record_audit_log(
        'UPDATE_VENUE_SETTINGS', 'venues', v_updated.id, v_updated.id,
        jsonb_build_object('fields', ARRAY['name', 'district', 'city', 'address', 'phone', 'email', 'description', 'opening_time', 'closing_time', 'opening_hours'])
    );
    RETURN to_jsonb(v_updated);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- The RPC is the only supported venue profile write path after this migration.
REVOKE INSERT, UPDATE, DELETE ON public.venues FROM authenticated;
REVOKE ALL ON FUNCTION public.fn_lock_venue_lifecycle(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.update_venue_admin_settings(UUID, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.update_venue_admin_settings(UUID, JSONB) TO authenticated;

-- Serialize lifecycle changes with booking inserts without changing existing booking RPCs.
CREATE OR REPLACE FUNCTION public.fn_guard_active_venue_booking()
RETURNS TRIGGER AS $$
DECLARE
    v_facility_venue UUID;
    v_facility_active BOOLEAN;
    v_is_active BOOLEAN;
    v_series_active BOOLEAN;
BEGIN
    IF TG_OP = 'UPDATE' AND (OLD.status IS NOT DISTINCT FROM NEW.status OR NEW.status IS DISTINCT FROM 'confirmed') THEN
        RETURN NEW;
    END IF;

    SELECT venue_id, is_active
    INTO v_facility_venue, v_facility_active
    FROM public.facilities
    WHERE id = NEW.facility_id
    FOR UPDATE;
    IF v_facility_venue IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;
    IF NOT COALESCE(v_facility_active, FALSE) THEN
        RAISE EXCEPTION 'Facility is currently inactive and not accepting reservations.';
    END IF;

    PERFORM public.fn_lock_venue_lifecycle(NEW.venue_id);
    SELECT is_active INTO v_is_active FROM public.venues WHERE id = NEW.venue_id;
    IF COALESCE(v_is_active, FALSE) = FALSE THEN
        RAISE EXCEPTION 'Venue is currently inactive and not accepting reservations.';
    END IF;
    IF NEW.venue_id IS DISTINCT FROM v_facility_venue THEN
        RAISE EXCEPTION 'Booking facility and venue do not match.';
    END IF;
    IF NEW.permanent_booking_id IS NOT NULL THEN
        SELECT status = 'active'
        INTO v_series_active
        FROM public.permanent_bookings
        WHERE id = NEW.permanent_booking_id;
        IF NOT COALESCE(v_series_active, FALSE) THEN
            RAISE EXCEPTION 'Recurring booking series is not active.';
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Permanent-series rows do not have bookings.permanent_booking_id. Keep this
-- trigger function table-specific so every NEW reference is schema-safe.
CREATE OR REPLACE FUNCTION public.fn_guard_active_venue_permanent_booking()
RETURNS TRIGGER AS $$
DECLARE
    v_facility_venue UUID;
    v_facility_active BOOLEAN;
    v_is_active BOOLEAN;
BEGIN
    SELECT venue_id, is_active
    INTO v_facility_venue, v_facility_active
    FROM public.facilities
    WHERE id = NEW.facility_id
    FOR UPDATE;
    IF v_facility_venue IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;
    IF NOT COALESCE(v_facility_active, FALSE) THEN
        RAISE EXCEPTION 'Facility is currently inactive and not accepting recurring reservations.';
    END IF;
    IF NEW.venue_id IS DISTINCT FROM v_facility_venue THEN
        RAISE EXCEPTION 'Recurring booking facility and venue do not match.';
    END IF;

    PERFORM public.fn_lock_venue_lifecycle(NEW.venue_id);
    SELECT is_active INTO v_is_active
    FROM public.venues
    WHERE id = NEW.venue_id;
    IF COALESCE(v_is_active, FALSE) = FALSE THEN
        RAISE EXCEPTION 'Venue is currently inactive and not accepting recurring reservations.';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

DROP TRIGGER IF EXISTS trg_guard_active_venue_booking ON public.bookings;
CREATE TRIGGER trg_guard_active_venue_booking
BEFORE INSERT OR UPDATE OF status ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_active_venue_booking();

DROP TRIGGER IF EXISTS trg_guard_active_venue_permanent_booking ON public.permanent_bookings;
CREATE TRIGGER trg_guard_active_venue_permanent_booking
BEFORE INSERT ON public.permanent_bookings
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_active_venue_permanent_booking();

CREATE OR REPLACE FUNCTION public.fn_guard_active_venue_series()
RETURNS TRIGGER AS $$
DECLARE
    v_facility_venue UUID;
    v_facility_active BOOLEAN;
    v_venue_active BOOLEAN;
BEGIN
    IF OLD.status IS NOT DISTINCT FROM NEW.status OR NEW.status IS DISTINCT FROM 'active' THEN
        RETURN NEW;
    END IF;

    SELECT venue_id, is_active
    INTO v_facility_venue, v_facility_active
    FROM public.facilities
    WHERE id = NEW.facility_id
    FOR UPDATE;
    IF v_facility_venue IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;
    IF NEW.venue_id IS DISTINCT FROM v_facility_venue THEN
        RAISE EXCEPTION 'Recurring booking facility and venue do not match.';
    END IF;
    IF NOT COALESCE(v_facility_active, FALSE) THEN
        RAISE EXCEPTION 'Facility is currently inactive and not accepting recurring reservations.';
    END IF;

    PERFORM public.fn_lock_venue_lifecycle(NEW.venue_id);
    SELECT is_active INTO v_venue_active FROM public.venues WHERE id = NEW.venue_id;
    IF COALESCE(v_venue_active, FALSE) = FALSE THEN
        RAISE EXCEPTION 'Venue is currently inactive and not accepting recurring reservations.';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

DROP TRIGGER IF EXISTS trg_guard_active_venue_series ON public.permanent_bookings;
CREATE TRIGGER trg_guard_active_venue_series
BEFORE UPDATE OF status ON public.permanent_bookings
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_active_venue_series();

-- Keep the original 9B function's row lock and audit behavior, adding the same
-- lifecycle gate used by booking inserts. Existing records are never changed.
CREATE OR REPLACE FUNCTION public.superadmin_set_venue_active(p_venue_id UUID, p_is_active BOOLEAN)
RETURNS JSONB AS $$
DECLARE
    v_venue public.venues%ROWTYPE;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Access Denied: Only Super Administrators can manage venues.';
    END IF;

    SELECT * INTO v_venue FROM public.venues WHERE id = p_venue_id FOR UPDATE;
    IF v_venue.id IS NULL THEN
        RAISE EXCEPTION 'Venue not found.';
    END IF;
    -- Existing operating-hours protection locks the venue row before its
    -- facility rows. Keep lifecycle updates in the same venue-first order.
    PERFORM public.fn_lock_venue_lifecycle(p_venue_id);

    UPDATE public.venues
    SET is_active = p_is_active, updated_at = NOW()
    WHERE id = p_venue_id
    RETURNING * INTO v_venue;

    PERFORM public.fn_record_audit_log(
        CASE WHEN p_is_active THEN 'ACTIVATE_VENUE' ELSE 'DEACTIVATE_VENUE' END,
        'venues', v_venue.id, v_venue.id,
        jsonb_build_object('is_active', p_is_active, 'preserves_bookings', TRUE)
    );
    RETURN to_jsonb(v_venue);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.fn_guard_active_venue_booking() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.fn_guard_active_venue_permanent_booking() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.fn_guard_active_venue_series() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.superadmin_set_venue_active(UUID, BOOLEAN) TO authenticated;

INSERT INTO public.schema_migrations (version)
VALUES ('20261210130000_super_admin_venue_management_hardening');

COMMIT;
