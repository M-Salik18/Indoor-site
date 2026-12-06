-- ============================================================================
-- FICTIONAL DEVELOPMENT / TEST SEED DATA ONLY
-- This script creates a fictional test venue ("Courtly Test Arena") for local
-- and staging verification. It must NOT be used as real venue information.
-- ============================================================================

BEGIN;

DO $$
DECLARE
    v_venue_id UUID;
    v_facility_id UUID;
    v_existing_venue public.venues%ROWTYPE;
    v_existing_facility public.facilities%ROWTYPE;
    v_existing_rule public.pricing_rules%ROWTYPE;
BEGIN
    -- 1. Venue: Insert or verify exact match (fail closed on conflicting slug details)
    SELECT *
    INTO v_existing_venue
    FROM public.venues
    WHERE slug = 'courtly-test-arena'
    FOR UPDATE;

    IF FOUND THEN
        IF v_existing_venue.name IS DISTINCT FROM 'Courtly Test Arena'
           OR v_existing_venue.district IS DISTINCT FROM 'Kandy'
           OR v_existing_venue.city IS DISTINCT FROM 'Kandy'
           OR v_existing_venue.address IS DISTINCT FROM 'Fictional test address, Kandy, Sri Lanka'
           OR v_existing_venue.phone IS DISTINCT FROM '+94000000000'
           OR v_existing_venue.email IS DISTINCT FROM 'courtly-test@example.invalid'
           OR v_existing_venue.sports_offered IS DISTINCT FROM ARRAY['Futsal']::TEXT[]
           OR v_existing_venue.opening_time IS DISTINCT FROM '06:00:00'::TIME
           OR v_existing_venue.closing_time IS DISTINCT FROM '23:00:00'::TIME
           OR v_existing_venue.starting_price_per_hour IS DISTINCT FROM 2000.00
           OR v_existing_venue.is_active IS DISTINCT FROM TRUE
        THEN
            RAISE EXCEPTION 'Slug "courtly-test-arena" already exists with conflicting venue details. Aborting without changes.';
        END IF;

        v_venue_id := v_existing_venue.id;
    ELSE
        INSERT INTO public.venues (
            name,
            slug,
            district,
            city,
            address,
            phone,
            email,
            description,
            hero_image,
            gallery_images,
            sports_offered,
            opening_time,
            closing_time,
            opening_hours,
            opening_days,
            amenities,
            starting_price_per_hour,
            is_active
        )
        VALUES (
            'Courtly Test Arena',
            'courtly-test-arena',
            'Kandy',
            'Kandy',
            'Fictional test address, Kandy, Sri Lanka',
            '+94000000000',
            'courtly-test@example.invalid',
            'Fictional test venue for Courtly live catalogue and booking UI verification.',
            'https://images.unsplash.com/photo-1574629810360-7efbbe195018?auto=format&fit=crop&w=1200&q=80',
            ARRAY[
                'https://images.unsplash.com/photo-1574629810360-7efbbe195018?auto=format&fit=crop&w=800&q=80'
            ],
            ARRAY['Futsal']::TEXT[],
            '06:00:00'::TIME,
            '23:00:00'::TIME,
            '06:00 AM – 11:00 PM',
            'Monday to Sunday (All 7 Days)',
            ARRAY['Test Venue']::TEXT[],
            2000.00,
            TRUE
        )
        RETURNING id INTO v_venue_id;
    END IF;

    -- 2. Facility: Insert or verify exact match under v_venue_id
    SELECT *
    INTO v_existing_facility
    FROM public.facilities
    WHERE venue_id = v_venue_id
      AND name = 'Main Futsal Court'
    FOR UPDATE;

    IF FOUND THEN
        IF v_existing_facility.sports IS DISTINCT FROM ARRAY['Futsal']::TEXT[]
           OR v_existing_facility.slot_duration_minutes IS DISTINCT FROM 60
           OR v_existing_facility.buffer_minutes IS DISTINCT FROM 0
           OR v_existing_facility.is_active IS DISTINCT FROM TRUE
        THEN
            RAISE EXCEPTION 'Facility "Main Futsal Court" under venue % already exists with conflicting settings. Aborting without changes.', v_venue_id;
        END IF;

        v_facility_id := v_existing_facility.id;
    ELSE
        INSERT INTO public.facilities (
            venue_id,
            name,
            sports,
            slot_duration_minutes,
            buffer_minutes,
            surface_type,
            features,
            is_active
        )
        VALUES (
            v_venue_id,
            'Main Futsal Court',
            ARRAY['Futsal']::TEXT[],
            60,
            0,
            'Artificial Turf',
            ARRAY['Floodlights']::TEXT[],
            TRUE
        )
        RETURNING id INTO v_facility_id;
    END IF;

    -- 3. Pricing Rule: Insert or verify exact match (trigger auto-computes start_minutes / end_minutes; no midnight pricing)
    SELECT *
    INTO v_existing_rule
    FROM public.pricing_rules
    WHERE venue_id = v_venue_id
      AND facility_id = v_facility_id
      AND day_type = 'all'::day_type
      AND start_time = '06:00:00'::TIME
      AND end_time = '23:00:00'::TIME
    FOR UPDATE;

    IF FOUND THEN
        IF v_existing_rule.price_per_hour IS DISTINCT FROM 2000.00 THEN
            RAISE EXCEPTION 'Pricing rule for facility % (all, 06:00-23:00) already exists with conflicting price (%). Aborting without changes.',
                v_facility_id, v_existing_rule.price_per_hour;
        END IF;
    ELSE
        INSERT INTO public.pricing_rules (
            venue_id,
            facility_id,
            day_type,
            start_time,
            end_time,
            price_per_hour
        )
        VALUES (
            v_venue_id,
            v_facility_id,
            'all'::day_type,
            '06:00:00'::TIME,
            '23:00:00'::TIME,
            2000.00
        );
    END IF;
END $$;

COMMIT;

-- Final Verification SELECT
SELECT
    v.id AS venue_id,
    v.name AS venue_name,
    v.slug,
    v.district,
    v.city,
    v.opening_time,
    v.closing_time,
    v.starting_price_per_hour,
    v.is_active AS venue_active,
    f.id AS facility_id,
    f.name AS facility_name,
    f.sports,
    f.slot_duration_minutes,
    f.buffer_minutes,
    f.is_active AS facility_active,
    pr.id AS pricing_rule_id,
    pr.day_type,
    pr.start_time,
    pr.end_time,
    pr.start_minutes,
    pr.end_minutes,
    pr.price_per_hour
FROM public.venues v
JOIN public.facilities f ON f.venue_id = v.id
JOIN public.pricing_rules pr ON pr.facility_id = f.id AND pr.venue_id = v.id
WHERE v.slug = 'courtly-test-arena';

