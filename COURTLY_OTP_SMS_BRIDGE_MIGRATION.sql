-- ============================================================================
-- COURTLY PLATFORM — SERVICE-ROLE OTP SMS BRIDGE MIGRATION
-- Migration Identifier: 20261205_000006_courtly_otp_sms_bridge
-- Target Database: Supabase / PostgreSQL 15+ (already running 20261120_000001
--                  through 20261205_000005)
-- Purpose:
--   1. Add canonical Sri Lankan phone normalization helper fn_normalize_sl_phone()
--      so equivalent formats (077..., 9477..., 77..., +9477...) resolve to
--      +94XXXXXXXXX consistently across OTP issuance, OTP verification, and
--      booking phone-parity validation.
--   2. Extract shared internal OTP issuance helper fn_issue_guest_otp_internal()
--      with per-phone transaction-scoped advisory locking, rejection-sampled
--      CSPRNG 6-digit OTP generation, bcrypt hashing, 60s cooldown, 5/15m
--      rate limiting, and 10-minute expiry.
--   3. Preserve public.request_guest_booking_otp(TEXT) for anon/authenticated
--      without ever returning plaintext OTP or session_id.
--   4. Add public.issue_guest_booking_otp_for_sms(TEXT) restricted strictly to
--      service_role so the trusted Next.js server can dispatch the OTP via
--      Notify.lk without exposing the OTP to browser clients.
--   5. Add public.invalidate_guest_otp_session(UUID) restricted strictly to
--      service_role for targeted cleanup when Notify.lk definitively rejects
--      or fails to accept an SMS request.
-- ============================================================================

BEGIN;

-- 1. Canonical Sri Lankan Phone Normalization Helper (+94XXXXXXXXX)
CREATE OR REPLACE FUNCTION public.fn_normalize_sl_phone(
    p_phone TEXT
)
RETURNS TEXT AS $$
DECLARE
    v_digits TEXT;
BEGIN
    v_digits := REGEXP_REPLACE(COALESCE(p_phone, ''), '\D', '', 'g');

    IF v_digits ~ '^94[1-9]\d{8}$' THEN
        RETURN '+' || v_digits;
    ELSIF v_digits ~ '^0[1-9]\d{8}$' THEN
        RETURN '+94' || SUBSTRING(v_digits FROM 2);
    ELSIF v_digits ~ '^[1-9]\d{8}$' THEN
        RETURN '+94' || v_digits;
    END IF;

    RETURN TRIM(COALESCE(p_phone, ''));
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.fn_normalize_sl_phone(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_normalize_sl_phone(TEXT) TO anon, authenticated, service_role;

-- 2. Shared Internal OTP Issuance Helper (Not directly callable by API roles)
CREATE OR REPLACE FUNCTION public.fn_issue_guest_otp_internal(
    p_phone TEXT,
    OUT o_session_id UUID,
    OUT o_otp_code TEXT,
    OUT o_expires_in_seconds INTEGER
) AS $$
DECLARE
    v_clean_phone TEXT;
    v_recent_requests INTEGER;
    v_random_bytes BYTEA;
    v_random_int INTEGER;
    v_otp_hash TEXT;
BEGIN
    v_clean_phone := public.fn_normalize_sl_phone(p_phone);
    IF v_clean_phone !~ '^\+94[1-9]\d{8}$' THEN
        RAISE EXCEPTION 'Invalid mobile phone number format.';
    END IF;

    -- Serialize concurrent OTP issuance for the same canonical phone number
    PERFORM pg_advisory_xact_lock(hashtext('courtly_guest_otp:' || v_clean_phone));

    -- Minimum resend cooldown: 60 seconds
    IF EXISTS (
        SELECT 1 FROM public.guest_otp_sessions
        WHERE phone = v_clean_phone AND created_at > (NOW() - INTERVAL '60 seconds')
    ) THEN
        RAISE EXCEPTION 'Please wait at least 60 seconds before requesting another verification code.';
    END IF;

    -- Rate limiting: Max 5 requests per 15 minutes per phone
    SELECT COUNT(*) INTO v_recent_requests
    FROM public.guest_otp_sessions
    WHERE phone = v_clean_phone AND created_at > (NOW() - INTERVAL '15 minutes');

    IF v_recent_requests >= 5 THEN
        RAISE EXCEPTION 'Too many OTP requests. Please wait 15 minutes before requesting another code.';
    END IF;

    -- Invalidate any prior unverified sessions for this phone
    UPDATE public.guest_otp_sessions
    SET expires_at = NOW(),
        updated_at = NOW()
    WHERE phone = v_clean_phone AND is_verified = FALSE AND expires_at > NOW();

    -- Generate uniform 6-digit numeric OTP (100000 - 999999) via rejection sampling
    LOOP
        v_random_bytes := gen_random_bytes(4);
        v_random_int := ((get_byte(v_random_bytes, 0) & 127) << 24)
                      | (get_byte(v_random_bytes, 1) << 16)
                      | (get_byte(v_random_bytes, 2) << 8)
                      | get_byte(v_random_bytes, 3);
        EXIT WHEN v_random_int < 2147400000;
    END LOOP;

    o_otp_code := LPAD(((v_random_int % 900000) + 100000)::TEXT, 6, '0');
    v_otp_hash := crypt(o_otp_code, gen_salt('bf', 8));
    o_expires_in_seconds := 600;

    INSERT INTO public.guest_otp_sessions (
        phone,
        otp_hash,
        expires_at
    ) VALUES (
        v_clean_phone,
        v_otp_hash,
        NOW() + INTERVAL '10 minutes'
    )
    RETURNING id INTO o_session_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions, pg_temp;

REVOKE ALL ON FUNCTION public.fn_issue_guest_otp_internal(TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- 3. Preserve Public OTP Request RPC (Never returns plaintext OTP or session_id)
CREATE OR REPLACE FUNCTION public.request_guest_booking_otp(
    p_phone TEXT
)
RETURNS JSONB AS $$
DECLARE
    v_issued RECORD;
BEGIN
    SELECT * INTO v_issued FROM public.fn_issue_guest_otp_internal(p_phone);

    RETURN jsonb_build_object(
        'success', TRUE,
        'message', 'Verification code dispatched to mobile phone.',
        'expires_in_seconds', v_issued.o_expires_in_seconds
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions, pg_temp;

REVOKE ALL ON FUNCTION public.request_guest_booking_otp(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.request_guest_booking_otp(TEXT) TO anon, authenticated;

-- 4. Update OTP Verification to match canonical phone format
CREATE OR REPLACE FUNCTION public.verify_guest_booking_otp(
    p_phone TEXT,
    p_otp_code TEXT
)
RETURNS JSONB AS $$
DECLARE
    v_clean_phone TEXT;
    v_session public.guest_otp_sessions%ROWTYPE;
    v_token UUID;
BEGIN
    v_clean_phone := public.fn_normalize_sl_phone(p_phone);

    SELECT * INTO v_session
    FROM public.guest_otp_sessions
    WHERE phone = v_clean_phone
      AND expires_at > NOW()
      AND is_verified = FALSE
    ORDER BY created_at DESC
    LIMIT 1 FOR UPDATE;

    IF v_session.id IS NULL THEN
        RETURN jsonb_build_object(
            'success', FALSE,
            'error', 'No active verification session found or code has expired.'
        );
    END IF;

    IF v_session.attempts >= 5 THEN
        RETURN jsonb_build_object(
            'success', FALSE,
            'error', 'Maximum verification attempts exceeded. Please request a new code.'
        );
    END IF;

    IF v_session.otp_hash = crypt(p_otp_code, v_session.otp_hash) THEN
        v_token := gen_random_uuid();

        UPDATE public.guest_otp_sessions
        SET is_verified = TRUE,
            verification_token = v_token,
            expires_at = NOW() + INTERVAL '15 minutes',
            updated_at = NOW()
        WHERE id = v_session.id;

        RETURN jsonb_build_object(
            'success', TRUE,
            'verification_token', v_token,
            'message', 'Mobile number verified successfully.'
        );
    ELSE
        UPDATE public.guest_otp_sessions
        SET attempts = attempts + 1,
            updated_at = NOW()
        WHERE id = v_session.id;

        IF (v_session.attempts + 1) >= 5 THEN
            UPDATE public.guest_otp_sessions
            SET expires_at = NOW(),
                updated_at = NOW()
            WHERE id = v_session.id;

            RETURN jsonb_build_object(
                'success', FALSE,
                'error', 'Maximum verification attempts exceeded. This code is now invalidated. Please request a new code.',
                'attempts_remaining', 0
            );
        END IF;

        RETURN jsonb_build_object(
            'success', FALSE,
            'error', 'Invalid verification code. Please try again.',
            'attempts_remaining', 5 - (v_session.attempts + 1)
        );
    END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions, pg_temp;

REVOKE ALL ON FUNCTION public.verify_guest_booking_otp(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verify_guest_booking_otp(TEXT, TEXT) TO anon, authenticated;

-- 5. Align fn_validate_and_prepare_booking phone normalization with canonical format
CREATE OR REPLACE FUNCTION public.fn_validate_and_prepare_booking(
    p_facility_id UUID,
    p_customer_name TEXT,
    p_customer_mobile TEXT,
    p_sport TEXT,
    p_booking_date DATE,
    p_start_time TIME,
    p_end_time TIME,
    p_custom_price NUMERIC,
    OUT o_fac public.facilities,
    OUT o_ven public.venues,
    OUT o_clean_phone TEXT,
    OUT o_calc_price NUMERIC,
    OUT o_calc_rate NUMERIC,
    OUT o_calc_hours NUMERIC,
    OUT o_final_price NUMERIC
) AS $$
DECLARE
    v_today DATE;
    v_min_duration_minutes INTEGER;
    v_req_duration_minutes INTEGER;
    v_start_min INTEGER;
    v_end_min INTEGER;
BEGIN
    IF TRIM(p_customer_name) = '' THEN
        RAISE EXCEPTION 'Customer full name is required.';
    END IF;

    o_clean_phone := public.fn_normalize_sl_phone(p_customer_mobile);
    IF o_clean_phone !~ '^\+94[1-9]\d{8}$' THEN
        RAISE EXCEPTION 'Valid Sri Lankan mobile number required (e.g., 0771234567 or +94771234567).';
    END IF;

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    IF p_booking_date < v_today THEN
        RAISE EXCEPTION 'Cannot book a date in the past.';
    END IF;

    IF (EXTRACT(MINUTE FROM p_start_time) NOT IN (0, 30)) OR (EXTRACT(MINUTE FROM p_end_time) NOT IN (0, 30)) THEN
        RAISE EXCEPTION 'Booking start and end times must be aligned to 30-minute intervals (:00 or :30).';
    END IF;

    SELECT * INTO o_fac FROM public.facilities WHERE id = p_facility_id FOR UPDATE;
    IF o_fac.id IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;
    IF NOT o_fac.is_active THEN
        RAISE EXCEPTION 'Facility is currently inactive and not accepting reservations.';
    END IF;

    SELECT * INTO o_ven FROM public.venues WHERE id = o_fac.venue_id;
    IF NOT o_ven.is_active THEN
        RAISE EXCEPTION 'Venue is currently inactive and not accepting reservations.';
    END IF;

    v_min_duration_minutes := COALESCE(o_fac.slot_duration_minutes, 30);
    v_start_min := (EXTRACT(HOUR FROM p_start_time)*60 + EXTRACT(MINUTE FROM p_start_time))::int;
    v_end_min := (CASE WHEN p_end_time = '00:00:00'::TIME THEN 1440
                       ELSE (EXTRACT(HOUR FROM p_end_time)*60 + EXTRACT(MINUTE FROM p_end_time))::int END);
    v_req_duration_minutes := v_end_min - v_start_min;

    IF v_req_duration_minutes < v_min_duration_minutes THEN
        RAISE EXCEPTION 'Booking duration (% min) must be at least the facility minimum (% min).',
            v_req_duration_minutes, v_min_duration_minutes;
    END IF;

    IF (v_req_duration_minutes % 30) != 0 THEN
        RAISE EXCEPTION 'Booking duration must be an exact multiple of 30 minutes.';
    END IF;

    IF p_start_time < o_ven.opening_time THEN
        RAISE EXCEPTION 'Booking start time (%) is earlier than venue opening time (%).', p_start_time, o_ven.opening_time;
    END IF;
    IF o_ven.closing_time != '00:00:00'::TIME AND p_end_time > o_ven.closing_time THEN
        RAISE EXCEPTION 'Booking end time (%) is later than venue closing time (%).', p_end_time, o_ven.closing_time;
    END IF;

    IF NOT (p_sport = ANY(o_fac.sports)) THEN
        RAISE EXCEPTION 'Sport "%" is not offered at facility "%". Offered sports: %',
            p_sport, o_fac.name, array_to_string(o_fac.sports, ', ');
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.permanent_bookings pb
        WHERE pb.facility_id = p_facility_id
          AND pb.status = 'active'
          AND pb.day_of_week = EXTRACT(DOW FROM p_booking_date)
          AND p_booking_date >= pb.effective_from
          AND (pb.effective_until IS NULL OR p_booking_date <= pb.effective_until)
          AND NOT EXISTS (
              SELECT 1 FROM public.permanent_booking_releases pbr
              WHERE pbr.permanent_booking_id = pb.id
                AND pbr.release_date = p_booking_date
          )
          AND int4range(v_start_min, v_end_min, '[)') && int4range(
              (EXTRACT(HOUR FROM pb.start_time) * 60 + EXTRACT(MINUTE FROM pb.start_time))::int,
              (CASE WHEN pb.end_time = '00:00:00'::TIME THEN 1440 ELSE (EXTRACT(HOUR FROM pb.end_time) * 60 + EXTRACT(MINUTE FROM pb.end_time))::int END),
              '[)'
          )
    ) THEN
        RAISE EXCEPTION 'This time slot is reserved by a recurring permanent booking.';
    END IF;

    SELECT total_price, effective_hourly_rate, duration_hours
    INTO o_calc_price, o_calc_rate, o_calc_hours
    FROM public.calculate_booking_price(p_facility_id, p_booking_date, p_start_time, p_end_time);

    IF p_custom_price IS NOT NULL THEN
        IF p_custom_price < 0 THEN
            RAISE EXCEPTION 'Custom price cannot be negative.';
        END IF;
        o_final_price := p_custom_price;
    ELSE
        o_final_price := o_calc_price;
    END IF;
END;
$$ LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.fn_validate_and_prepare_booking(UUID, TEXT, TEXT, TEXT, DATE, TIME, TIME, NUMERIC) FROM PUBLIC;

-- 6. Service-Role-Only SMS Bridge RPC
CREATE OR REPLACE FUNCTION public.issue_guest_booking_otp_for_sms(
    p_phone TEXT
)
RETURNS JSONB AS $$
DECLARE
    v_issued RECORD;
BEGIN
    IF COALESCE(auth.role(), '') != 'service_role' THEN
        RAISE EXCEPTION 'Unauthorized: service_role required.';
    END IF;

    SELECT * INTO v_issued FROM public.fn_issue_guest_otp_internal(p_phone);

    RETURN jsonb_build_object(
        'success', TRUE,
        'session_id', v_issued.o_session_id,
        'otp_code', v_issued.o_otp_code,
        'expires_in_seconds', v_issued.o_expires_in_seconds
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions, pg_temp;

REVOKE ALL ON FUNCTION public.issue_guest_booking_otp_for_sms(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.issue_guest_booking_otp_for_sms(TEXT) TO service_role;

-- 7. Service-Role-Only Targeted OTP Session Invalidation
CREATE OR REPLACE FUNCTION public.invalidate_guest_otp_session(
    p_session_id UUID
)
RETURNS BOOLEAN AS $$
DECLARE
    v_updated INTEGER;
BEGIN
    IF COALESCE(auth.role(), '') != 'service_role' THEN
        RAISE EXCEPTION 'Unauthorized: service_role required.';
    END IF;

    UPDATE public.guest_otp_sessions
    SET expires_at = NOW(),
        updated_at = NOW()
    WHERE id = p_session_id
      AND is_verified = FALSE
      AND is_used = FALSE
      AND expires_at > NOW();

    GET DIAGNOSTICS v_updated = ROW_COUNT;
    RETURN v_updated > 0;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.invalidate_guest_otp_session(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.invalidate_guest_otp_session(UUID) TO service_role;

INSERT INTO public.schema_migrations (version)
VALUES ('20261205_000006_courtly_otp_sms_bridge')
ON CONFLICT (version) DO NOTHING;

COMMIT;
