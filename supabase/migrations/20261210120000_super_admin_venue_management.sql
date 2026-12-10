-- Courtly additive migration: audited super-admin venue management.
-- Unapplied by this batch. Run through the normal migration process before
-- enabling the live management mutations in a deployed environment.

BEGIN;

-- Keep operating-hours edits safe even when this migration is installed
-- without the later venue-admin hardening migration.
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

    IF EXTRACT(MINUTE FROM NEW.opening_time) NOT IN (0, 30)
       OR EXTRACT(MINUTE FROM NEW.closing_time) NOT IN (0, 30) THEN
        RAISE EXCEPTION 'Opening and closing times must be aligned to 30-minute intervals (:00 or :30).';
    END IF;

    v_open_min := (EXTRACT(HOUR FROM NEW.opening_time) * 60 + EXTRACT(MINUTE FROM NEW.opening_time))::INTEGER;
    v_close_min := CASE WHEN NEW.closing_time = '00:00:00'::TIME THEN 1440
                        ELSE (EXTRACT(HOUR FROM NEW.closing_time) * 60 + EXTRACT(MINUTE FROM NEW.closing_time))::INTEGER END;
    IF v_close_min <= v_open_min THEN
        RAISE EXCEPTION 'Closing time must be later than opening time.';
    END IF;

    PERFORM id FROM public.facilities WHERE venue_id = NEW.id ORDER BY id FOR UPDATE;
    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;

    SELECT id, booking_ref, booking_date, start_time, end_time INTO v_conflict_booking
    FROM public.bookings
    WHERE venue_id = NEW.id AND status = 'confirmed' AND booking_date >= v_today
      AND ((EXTRACT(HOUR FROM start_time) * 60 + EXTRACT(MINUTE FROM start_time))::INTEGER < v_open_min
       OR (CASE WHEN end_time = '00:00:00'::TIME THEN 1440 ELSE (EXTRACT(HOUR FROM end_time) * 60 + EXTRACT(MINUTE FROM end_time))::INTEGER END) > v_close_min)
    ORDER BY booking_date, start_time LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'Cannot update venue operating hours: Existing future confirmed booking % falls outside the proposed schedule.', v_conflict_booking.booking_ref;
    END IF;

    SELECT id, start_time, end_time INTO v_conflict_series
    FROM public.permanent_bookings
    WHERE venue_id = NEW.id AND status = 'active'
      AND ((EXTRACT(HOUR FROM start_time) * 60 + EXTRACT(MINUTE FROM start_time))::INTEGER < v_open_min
       OR (CASE WHEN end_time = '00:00:00'::TIME THEN 1440 ELSE (EXTRACT(HOUR FROM end_time) * 60 + EXTRACT(MINUTE FROM end_time))::INTEGER END) > v_close_min)
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'Cannot update venue operating hours: Active recurring booking series falls outside the proposed schedule.';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

DROP TRIGGER IF EXISTS trg_guard_venue_operating_hours_update ON public.venues;
CREATE TRIGGER trg_guard_venue_operating_hours_update
BEFORE UPDATE OF opening_time, closing_time ON public.venues
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_venue_operating_hours_update();

CREATE OR REPLACE FUNCTION public.superadmin_create_venue(p_payload JSONB)
RETURNS JSONB AS $$
DECLARE
    v_venue public.venues%ROWTYPE;
    v_name TEXT := NULLIF(BTRIM(p_payload->>'name'), '');
    v_slug TEXT := LOWER(NULLIF(BTRIM(p_payload->>'slug'), ''));
    v_district TEXT := NULLIF(BTRIM(p_payload->>'district'), '');
    v_city TEXT := NULLIF(BTRIM(p_payload->>'city'), '');
    v_address TEXT := NULLIF(BTRIM(p_payload->>'address'), '');
    v_phone TEXT := NULLIF(BTRIM(p_payload->>'phone'), '');
    v_email TEXT := LOWER(NULLIF(BTRIM(p_payload->>'email'), ''));
    v_opening_time TIME;
    v_closing_time TIME;
    v_starting_price NUMERIC;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Access Denied: Only Super Administrators can manage venues.';
    END IF;

    IF v_name IS NULL OR LENGTH(v_name) > 160
       OR v_slug IS NULL OR v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'
       OR v_city IS NULL OR LENGTH(v_city) > 120
       OR v_address IS NULL OR LENGTH(v_address) > 300
       OR v_phone IS NULL OR v_phone !~ '^[+0-9][0-9 ()-]{6,19}$'
       OR v_email IS NULL OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
       OR v_district NOT IN ('Kandy', 'Colombo', 'Gampaha', 'Kurunegala', 'Galle', 'Matara', 'Kalutara')
       OR jsonb_array_length(COALESCE(p_payload->'sports_offered', '[]'::JSONB)) = 0 THEN
        RAISE EXCEPTION 'Invalid venue business information.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.venues WHERE slug = v_slug) THEN
        RAISE EXCEPTION 'A venue with this slug already exists.';
    END IF;

    BEGIN
        v_opening_time := NULLIF(p_payload->>'opening_time', '')::TIME;
        v_closing_time := NULLIF(p_payload->>'closing_time', '')::TIME;
        v_starting_price := (p_payload->>'starting_price_per_hour')::NUMERIC;
    EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
        RAISE EXCEPTION 'Invalid venue operating hours or starting price.';
    END;

    IF v_opening_time IS NULL OR v_closing_time IS NULL
       OR EXTRACT(MINUTE FROM v_opening_time) NOT IN (0, 30)
       OR EXTRACT(MINUTE FROM v_closing_time) NOT IN (0, 30)
       OR (CASE WHEN v_closing_time = '00:00:00'::TIME THEN 1440 ELSE EXTRACT(HOUR FROM v_closing_time) * 60 + EXTRACT(MINUTE FROM v_closing_time) END)
          <= (EXTRACT(HOUR FROM v_opening_time) * 60 + EXTRACT(MINUTE FROM v_opening_time))
       OR v_starting_price IS NULL OR v_starting_price < 500 THEN
        RAISE EXCEPTION 'Invalid venue operating hours or starting price.';
    END IF;

    INSERT INTO public.venues (
        name, slug, district, city, address, phone, email, description,
        hero_image, gallery_images, sports_offered, opening_time, closing_time,
        opening_hours, opening_days, amenities, starting_price_per_hour, is_active
    ) VALUES (
        v_name, v_slug, v_district, v_city, v_address, v_phone, v_email,
        COALESCE(p_payload->>'description', ''),
        COALESCE(p_payload->>'hero_image', ''),
        ARRAY(SELECT jsonb_array_elements_text(COALESCE(p_payload->'gallery_images', '[]'::JSONB))),
        ARRAY(SELECT jsonb_array_elements_text(p_payload->'sports_offered')),
        v_opening_time, v_closing_time,
        COALESCE(NULLIF(p_payload->>'opening_hours', ''), '06:00 AM – 12:00 AM'),
        COALESCE(NULLIF(p_payload->>'opening_days', ''), 'Monday to Sunday (All 7 Days)'),
        ARRAY(SELECT jsonb_array_elements_text(COALESCE(p_payload->'amenities', '[]'::JSONB))),
        v_starting_price, TRUE
    ) RETURNING * INTO v_venue;

    PERFORM public.fn_record_audit_log(
        'CREATE_VENUE', 'venues', v_venue.id, v_venue.id,
        jsonb_build_object('slug', v_venue.slug)
    );
    RETURN to_jsonb(v_venue);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

CREATE OR REPLACE FUNCTION public.superadmin_update_venue(p_venue_id UUID, p_payload JSONB)
RETURNS JSONB AS $$
DECLARE
    v_existing public.venues%ROWTYPE;
    v_updated public.venues%ROWTYPE;
    v_slug TEXT;
    v_opening_time TIME;
    v_closing_time TIME;
    v_starting_price NUMERIC;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Access Denied: Only Super Administrators can manage venues.';
    END IF;

    SELECT * INTO v_existing FROM public.venues WHERE id = p_venue_id FOR UPDATE;
    IF v_existing.id IS NULL THEN
        RAISE EXCEPTION 'Venue not found.';
    END IF;

    v_slug := LOWER(COALESCE(NULLIF(BTRIM(p_payload->>'slug'), ''), v_existing.slug));
    BEGIN
        v_opening_time := COALESCE(NULLIF(p_payload->>'opening_time', '')::TIME, v_existing.opening_time);
        v_closing_time := COALESCE(NULLIF(p_payload->>'closing_time', '')::TIME, v_existing.closing_time);
        v_starting_price := COALESCE(NULLIF(p_payload->>'starting_price_per_hour', '')::NUMERIC, v_existing.starting_price_per_hour);
    EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
        RAISE EXCEPTION 'Invalid venue operating hours or starting price.';
    END;

    IF EXISTS (SELECT 1 FROM public.venues WHERE slug = v_slug AND id <> p_venue_id) THEN
        RAISE EXCEPTION 'A venue with this slug already exists.';
    END IF;

    IF COALESCE(NULLIF(BTRIM(p_payload->>'name'), ''), v_existing.name) IS NULL
       OR LENGTH(COALESCE(NULLIF(BTRIM(p_payload->>'name'), ''), v_existing.name)) > 160
       OR LENGTH(COALESCE(NULLIF(BTRIM(p_payload->>'city'), ''), v_existing.city)) > 120
       OR LENGTH(COALESCE(NULLIF(BTRIM(p_payload->>'address'), ''), v_existing.address)) > 300
       OR v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'
       OR COALESCE(NULLIF(BTRIM(p_payload->>'phone'), ''), v_existing.phone) !~ '^[+0-9][0-9 ()-]{6,19}$'
       OR LOWER(COALESCE(NULLIF(BTRIM(p_payload->>'email'), ''), v_existing.email)) !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
       OR COALESCE(NULLIF(BTRIM(p_payload->>'district'), ''), v_existing.district) NOT IN ('Kandy', 'Colombo', 'Gampaha', 'Kurunegala', 'Galle', 'Matara', 'Kalutara')
       OR EXTRACT(MINUTE FROM v_opening_time) NOT IN (0, 30)
       OR EXTRACT(MINUTE FROM v_closing_time) NOT IN (0, 30)
       OR (CASE WHEN v_closing_time = '00:00:00'::TIME THEN 1440 ELSE EXTRACT(HOUR FROM v_closing_time) * 60 + EXTRACT(MINUTE FROM v_closing_time) END)
          <= (EXTRACT(HOUR FROM v_opening_time) * 60 + EXTRACT(MINUTE FROM v_opening_time))
       OR v_starting_price < 500
       OR (p_payload ? 'sports_offered' AND (jsonb_typeof(p_payload->'sports_offered') <> 'array' OR jsonb_array_length(p_payload->'sports_offered') = 0)) THEN
        RAISE EXCEPTION 'Invalid venue business information.';
    END IF;

    UPDATE public.venues
    SET name = COALESCE(NULLIF(BTRIM(p_payload->>'name'), ''), v_existing.name),
        slug = v_slug,
        district = COALESCE(NULLIF(BTRIM(p_payload->>'district'), ''), v_existing.district),
        city = COALESCE(NULLIF(BTRIM(p_payload->>'city'), ''), v_existing.city),
        address = COALESCE(NULLIF(BTRIM(p_payload->>'address'), ''), v_existing.address),
        phone = COALESCE(NULLIF(BTRIM(p_payload->>'phone'), ''), v_existing.phone),
        email = LOWER(COALESCE(NULLIF(BTRIM(p_payload->>'email'), ''), v_existing.email)),
        description = COALESCE(p_payload->>'description', v_existing.description),
        hero_image = COALESCE(p_payload->>'hero_image', v_existing.hero_image),
        gallery_images = CASE WHEN p_payload ? 'gallery_images' THEN ARRAY(SELECT jsonb_array_elements_text(p_payload->'gallery_images')) ELSE v_existing.gallery_images END,
        sports_offered = CASE WHEN p_payload ? 'sports_offered' THEN ARRAY(SELECT jsonb_array_elements_text(p_payload->'sports_offered')) ELSE v_existing.sports_offered END,
        opening_time = v_opening_time,
        closing_time = v_closing_time,
        opening_hours = COALESCE(NULLIF(p_payload->>'opening_hours', ''), v_existing.opening_hours),
        opening_days = COALESCE(NULLIF(p_payload->>'opening_days', ''), v_existing.opening_days),
        amenities = CASE WHEN p_payload ? 'amenities' THEN ARRAY(SELECT jsonb_array_elements_text(p_payload->'amenities')) ELSE v_existing.amenities END,
        starting_price_per_hour = v_starting_price,
        updated_at = NOW()
    WHERE id = p_venue_id
    RETURNING * INTO v_updated;

    PERFORM public.fn_record_audit_log(
        'UPDATE_VENUE', 'venues', v_updated.id, v_updated.id,
        jsonb_build_object('slug', v_updated.slug)
    );
    RETURN to_jsonb(v_updated);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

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

REVOKE ALL ON FUNCTION public.superadmin_create_venue(JSONB) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.superadmin_update_venue(UUID, JSONB) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.superadmin_set_venue_active(UUID, BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.superadmin_create_venue(JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.superadmin_update_venue(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.superadmin_set_venue_active(UUID, BOOLEAN) TO authenticated;

INSERT INTO public.schema_migrations (version)
VALUES ('20261210120000_super_admin_venue_management')
ON CONFLICT (version) DO NOTHING;

COMMIT;
