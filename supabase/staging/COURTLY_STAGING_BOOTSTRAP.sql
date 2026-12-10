-- ============================================================================
-- COURTLY STAGING BOOTSTRAP (CLEAN EMPTY SUPABASE PROJECT ONLY)
-- ============================================================================
-- Reproduces the pre-Batch-8A-2 Courtly database schema, security configuration,
-- triggers, RLS policies, RPCs, and grants from repository migrations, plus
-- minimal STAGING-ONLY synthetic fixtures.
--
-- EXCLUDED (by design):
--   - supabase/migrations/20261206152743_overnight_bookings_batch1_canonical_timestamps.sql (DEFERRED)
--   - supabase/migrations/20261207192000_harden_permanent_booking_creation.sql (PENDING TEST)
--   - supabase/migrations/20261207200000_corrective_harden_permanent_booking_symmetry.sql (PENDING TEST)
-- ============================================================================

BEGIN;


-- ----------------------------------------------------------------------------
-- SOURCE: COURTLY_FINAL_MIGRATION.sql
-- ----------------------------------------------------------------------------
-- ============================================================================
-- COURTLY PLATFORM PRODUCTION DATABASE MIGRATION SCRIPT
-- Migration Identifier: 20261120_000001_courtly_core_production_schema
-- Target Database: Supabase / PostgreSQL 15+
-- Authoritative Timezone: Asia/Colombo (UTC+05:30)
-- Purpose: Complete, self-contained, repeatable, production-hardened schema
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 0. SCHEMA MIGRATION TRACKING
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.schema_migrations (
    version TEXT PRIMARY KEY,
    applied_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- ----------------------------------------------------------------------------
-- 1. EXTENSIONS
-- ----------------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "btree_gist";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

SET timezone = 'Asia/Colombo';

-- ----------------------------------------------------------------------------
-- 2. ENUMS & CUSTOM TYPES
-- ----------------------------------------------------------------------------
DO $$ BEGIN
    CREATE TYPE user_role AS ENUM ('customer', 'venue_admin', 'super_admin');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE booking_status AS ENUM ('confirmed', 'completed', 'cancelled', 'no-show', 'released');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE payment_collection_status AS ENUM ('pending_at_venue', 'collected_at_venue');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE day_type AS ENUM ('weekday', 'weekend', 'all');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE permanent_booking_status AS ENUM ('active', 'paused', 'cancelled', 'completed');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE reservation_type_enum AS ENUM ('casual', 'permanent_instance');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE online_payment_status AS ENUM ('initiated', 'pending', 'successful', 'failed', 'refunded', 'partially_refunded');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE payment_gateway_provider AS ENUM ('venue_cash_desk', 'payhere', 'stripe', 'webxpay', 'direct_bank_transfer');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE customer_payment_method AS ENUM ('cash_at_venue', 'credit_card', 'debit_card', 'mobile_wallet', 'bank_transfer', 'qr_code');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE subscription_status AS ENUM ('trialing', 'active', 'past_due', 'suspended', 'cancelled');
EXCEPTION WHEN duplicate_object THEN null; END $$;

DO $$ BEGIN
    CREATE TYPE subscription_payment_status AS ENUM ('pending_verification', 'verified', 'rejected');
EXCEPTION WHEN duplicate_object THEN null; END $$;

-- ----------------------------------------------------------------------------
-- 3. CORE TABLES & COMPOSITE INTEGRITY CONSTRAINTS
-- ----------------------------------------------------------------------------

-- A. VENUES
CREATE TABLE IF NOT EXISTS public.venues (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    slug TEXT NOT NULL UNIQUE,
    district TEXT NOT NULL CHECK (district IN ('Kandy', 'Colombo', 'Gampaha', 'Kurunegala', 'Galle', 'Matara', 'Kalutara')),
    city TEXT NOT NULL,
    address TEXT NOT NULL,
    phone TEXT NOT NULL,
    email TEXT NOT NULL,
    description TEXT DEFAULT '',
    hero_image TEXT DEFAULT '',
    gallery_images TEXT[] DEFAULT '{}',
    sports_offered TEXT[] DEFAULT '{}',
    rating NUMERIC(3, 2) DEFAULT 5.00 CHECK (rating >= 0 AND rating <= 5),
    review_count INTEGER DEFAULT 0 CHECK (review_count >= 0),
    opening_time TIME NOT NULL DEFAULT '06:00:00',
    closing_time TIME NOT NULL DEFAULT '00:00:00', -- 00:00:00 represents midnight (24:00)
    opening_hours TEXT DEFAULT '06:00 AM – 12:00 AM',
    opening_days TEXT DEFAULT 'Monday to Sunday (All 7 Days)',
    amenities TEXT[] DEFAULT '{}',
    starting_price_per_hour NUMERIC(10, 2) NOT NULL DEFAULT 2000.00 CHECK (starting_price_per_hour >= 500),
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- B. PROFILES (Linked to Supabase Auth)
CREATE TABLE IF NOT EXISTS public.profiles (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    full_name TEXT NOT NULL,
    phone TEXT,
    role user_role DEFAULT 'customer' NOT NULL,
    venue_id UUID REFERENCES public.venues(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- C. FACILITIES (Pitches / Courts / Tables)
CREATE TABLE IF NOT EXISTS public.facilities (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    venue_id UUID NOT NULL REFERENCES public.venues(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    sports TEXT[] NOT NULL DEFAULT '{}',
    slot_duration_minutes INTEGER DEFAULT 60 NOT NULL CHECK (slot_duration_minutes IN (30, 60, 90, 120)),
    buffer_minutes INTEGER DEFAULT 0 NOT NULL CHECK (buffer_minutes >= 0 AND buffer_minutes <= 60),
    surface_type TEXT DEFAULT '',
    features TEXT[] DEFAULT '{}',
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    CONSTRAINT uq_facility_venue UNIQUE (id, venue_id) -- Enables composite foreign keys
);

-- D. PRICING RULES (Hourly Dynamic Engine)
CREATE TABLE IF NOT EXISTS public.pricing_rules (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    venue_id UUID NOT NULL,
    facility_id UUID NOT NULL,
    day_type day_type NOT NULL DEFAULT 'all',
    start_time TIME NOT NULL,
    end_time TIME NOT NULL,
    start_minutes INTEGER NOT NULL,
    end_minutes INTEGER NOT NULL,
    price_per_hour NUMERIC(10, 2) NOT NULL CHECK (price_per_hour >= 500),
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    CONSTRAINT fk_pricing_facility_venue FOREIGN KEY (facility_id, venue_id) 
        REFERENCES public.facilities(id, venue_id) ON DELETE CASCADE,
    CONSTRAINT check_pricing_time_order CHECK (
        end_time > start_time OR end_time = '00:00:00'
    ),
    CONSTRAINT no_overlapping_pricing_rules EXCLUDE USING gist (
        facility_id WITH =,
        day_type WITH =,
        int4range(start_minutes, end_minutes, '[)') WITH &&
    )
);

-- E. PERMANENT BOOKINGS (Recurring Weekly Series Template with Disjoint Date Range Support)
CREATE TABLE IF NOT EXISTS public.permanent_bookings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    series_ref TEXT NOT NULL UNIQUE,
    venue_id UUID NOT NULL,
    facility_id UUID NOT NULL,
    customer_name TEXT NOT NULL,
    customer_mobile TEXT NOT NULL,
    sport TEXT NOT NULL,
    day_of_week INTEGER NOT NULL CHECK (day_of_week BETWEEN 0 AND 6), -- 0=Sun, 1=Mon, ..., 6=Sat
    start_time TIME NOT NULL,
    end_time TIME NOT NULL,
    effective_from DATE NOT NULL,
    effective_until DATE,
    duration_hours NUMERIC(4, 2) NOT NULL CHECK (duration_hours > 0),
    hourly_rate NUMERIC(10, 2) NOT NULL CHECK (hourly_rate >= 0),
    price_per_occurrence NUMERIC(10, 2) NOT NULL CHECK (price_per_occurrence >= 0),
    status permanent_booking_status DEFAULT 'active' NOT NULL,
    notes TEXT,
    created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    CONSTRAINT fk_permanent_facility_venue FOREIGN KEY (facility_id, venue_id) 
        REFERENCES public.facilities(id, venue_id) ON DELETE RESTRICT,
    CONSTRAINT check_permanent_time_order CHECK (
        end_time > start_time OR end_time = '00:00:00'
    ),
    CONSTRAINT check_permanent_effective_dates CHECK (
        effective_until IS NULL OR effective_until >= effective_from
    ),
    -- GiST Exclusion: Checks facility, day of week, time range AND effective date range
    -- This correctly permits non-overlapping recurring series on the same day/time with disjoint effective dates
    CONSTRAINT no_overlapping_permanent_series EXCLUDE USING gist (
        facility_id WITH =,
        day_of_week WITH =,
        int4range(
            (EXTRACT(HOUR FROM start_time) * 60 + EXTRACT(MINUTE FROM start_time))::int,
            (CASE WHEN end_time = '00:00:00'::TIME THEN 1440 ELSE (EXTRACT(HOUR FROM end_time) * 60 + EXTRACT(MINUTE FROM end_time))::int END),
            '[)'
        ) WITH &&,
        daterange(effective_from, COALESCE(effective_until, 'infinity'::date), '[]') WITH &&
    ) WHERE (status = 'active')
);

-- F. PERMANENT BOOKING RELEASES
CREATE TABLE IF NOT EXISTS public.permanent_booking_releases (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    permanent_booking_id UUID NOT NULL REFERENCES public.permanent_bookings(id) ON DELETE CASCADE,
    venue_id UUID NOT NULL REFERENCES public.venues(id) ON DELETE CASCADE,
    release_date DATE NOT NULL,
    reason TEXT,
    released_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    CONSTRAINT unique_permanent_release UNIQUE (permanent_booking_id, release_date)
);

-- G. GUEST OTP SESSIONS (Server-Verified Single-Use Cryptographic Tokens)
CREATE TABLE IF NOT EXISTS public.guest_otp_sessions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    phone TEXT NOT NULL,
    otp_hash TEXT NOT NULL,
    verification_token UUID,
    attempts INTEGER DEFAULT 0 NOT NULL,
    is_verified BOOLEAN DEFAULT FALSE NOT NULL,
    is_used BOOLEAN DEFAULT FALSE NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- H. BOOKINGS (Unified Authoritative Physical Ledger)
CREATE TABLE IF NOT EXISTS public.bookings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    booking_ref TEXT NOT NULL UNIQUE,
    venue_id UUID NOT NULL,
    facility_id UUID NOT NULL,
    reservation_type reservation_type_enum DEFAULT 'casual' NOT NULL,
    permanent_booking_id UUID REFERENCES public.permanent_bookings(id) ON DELETE SET NULL,
    customer_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    customer_name TEXT NOT NULL,
    customer_mobile TEXT NOT NULL,
    sport TEXT NOT NULL,
    booking_date DATE NOT NULL,
    start_time TIME NOT NULL,
    end_time TIME NOT NULL,
    slot_range TSTZRANGE NOT NULL, -- Computed via trigger; includes buffer_minutes
    duration_hours NUMERIC(4, 2) NOT NULL CHECK (duration_hours > 0),
    hourly_rate NUMERIC(10, 2) NOT NULL CHECK (hourly_rate >= 0),
    total_price NUMERIC(10, 2) NOT NULL CHECK (total_price >= 0),
    status booking_status DEFAULT 'confirmed' NOT NULL,
    payment_status payment_collection_status DEFAULT 'pending_at_venue' NOT NULL,
    payment_collected_at TIMESTAMPTZ,
    notes TEXT,
    booking_source TEXT DEFAULT 'customer_web' NOT NULL CHECK (
        booking_source IN ('customer_web', 'venue_admin_walkin', 'venue_admin_phone', 'permanent_series')
    ),
    booked_by_profile_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    is_otp_verified BOOLEAN DEFAULT FALSE NOT NULL,
    cancellation_reason TEXT,
    cancelled_at TIMESTAMPTZ,
    cancelled_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    CONSTRAINT fk_booking_facility_venue FOREIGN KEY (facility_id, venue_id) 
        REFERENCES public.facilities(id, venue_id) ON DELETE RESTRICT,
    CONSTRAINT uq_booking_venue UNIQUE (id, venue_id), -- Enables composite foreign keys
    CONSTRAINT check_booking_time_order CHECK (
        end_time > start_time OR end_time = '00:00:00'
    )
);

-- Physical GiST Exclusion: Enforces Non-Overlapping Bookings + Buffer Times
ALTER TABLE public.bookings
DROP CONSTRAINT IF EXISTS no_overlapping_court_reservations;

ALTER TABLE public.bookings
ADD CONSTRAINT no_overlapping_court_reservations
EXCLUDE USING gist (
    facility_id WITH =,
    slot_range WITH &&
)
WHERE (status NOT IN ('cancelled', 'released'));

-- I. BOOKING PAYMENTS (Future Online Gateway Integration)
CREATE TABLE IF NOT EXISTS public.booking_payments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    booking_id UUID NOT NULL,
    venue_id UUID NOT NULL,
    payment_provider payment_gateway_provider DEFAULT 'venue_cash_desk' NOT NULL,
    idempotency_key TEXT UNIQUE,
    gateway_event_id TEXT UNIQUE,
    transaction_reference TEXT UNIQUE,
    payment_method customer_payment_method DEFAULT 'cash_at_venue' NOT NULL,
    amount NUMERIC(10, 2) NOT NULL CHECK (amount > 0),
    currency TEXT DEFAULT 'LKR' NOT NULL,
    status online_payment_status DEFAULT 'initiated' NOT NULL,
    provider_response JSONB DEFAULT '{}'::jsonb,
    refunded_amount NUMERIC(10, 2) DEFAULT 0.00 CHECK (refunded_amount >= 0),
    refund_reference TEXT,
    paid_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    CONSTRAINT fk_booking_payment_booking FOREIGN KEY (booking_id, venue_id) 
        REFERENCES public.bookings(id, venue_id) ON DELETE RESTRICT,
    CONSTRAINT check_refund_cap CHECK (refunded_amount <= amount)
);

-- J. VENUE SUBSCRIPTIONS (Fixed SaaS Model: LKR 10,000/mo)
CREATE TABLE IF NOT EXISTS public.venue_subscriptions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    venue_id UUID NOT NULL UNIQUE REFERENCES public.venues(id) ON DELETE CASCADE,
    plan_name TEXT DEFAULT 'Standard Venue Monthly' NOT NULL,
    monthly_price NUMERIC(10, 2) DEFAULT 10000.00 NOT NULL CHECK (monthly_price >= 0),
    currency TEXT DEFAULT 'LKR' NOT NULL,
    status subscription_status DEFAULT 'active' NOT NULL,
    current_period_start DATE NOT NULL,
    current_period_end DATE NOT NULL,
    next_billing_date DATE NOT NULL,
    grace_period_until DATE,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    CONSTRAINT check_subscription_period CHECK (current_period_end >= current_period_start)
);

-- K. SUBSCRIPTION PAYMENTS (Manual Platform SaaS Payments)
CREATE TABLE IF NOT EXISTS public.subscription_payments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    subscription_id UUID NOT NULL REFERENCES public.venue_subscriptions(id) ON DELETE RESTRICT,
    venue_id UUID NOT NULL REFERENCES public.venues(id) ON DELETE RESTRICT,
    payment_ref TEXT NOT NULL UNIQUE,
    amount NUMERIC(10, 2) DEFAULT 10000.00 NOT NULL CHECK (amount > 0),
    currency TEXT DEFAULT 'LKR' NOT NULL,
    billing_period_start DATE NOT NULL,
    billing_period_end DATE NOT NULL,
    payment_date DATE DEFAULT CURRENT_DATE NOT NULL,
    payment_method TEXT NOT NULL,
    payment_reference_number TEXT NOT NULL, -- Bank slip no / transaction ID
    verification_status subscription_payment_status DEFAULT 'pending_verification' NOT NULL,
    recorded_by TEXT NOT NULL,
    notes TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
    CONSTRAINT check_payment_period CHECK (billing_period_end >= billing_period_start)
);

-- L. AUDIT LOGS (Security & Administrative Event Ledger)
CREATE TABLE IF NOT EXISTS public.audit_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    actor_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    actor_role TEXT NOT NULL DEFAULT 'system',
    action TEXT NOT NULL,
    target_entity TEXT NOT NULL,
    target_id UUID,
    venue_id UUID REFERENCES public.venues(id) ON DELETE SET NULL,
    details JSONB DEFAULT '{}'::jsonb,
    ip_address TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);

-- ----------------------------------------------------------------------------
-- 4. PERFORMANCE & LOOKUP INDEXES
-- ----------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_venues_slug ON public.venues (slug);
CREATE INDEX IF NOT EXISTS idx_venues_district ON public.venues (district);
CREATE INDEX IF NOT EXISTS idx_venues_is_active ON public.venues (is_active);

CREATE INDEX IF NOT EXISTS idx_facilities_venue ON public.facilities (venue_id);
CREATE INDEX IF NOT EXISTS idx_facilities_is_active ON public.facilities (is_active);

CREATE INDEX IF NOT EXISTS idx_pricing_facility ON public.pricing_rules (facility_id);
CREATE INDEX IF NOT EXISTS idx_pricing_venue ON public.pricing_rules (venue_id);

CREATE INDEX IF NOT EXISTS idx_bookings_facility_date ON public.bookings (facility_id, booking_date);
CREATE INDEX IF NOT EXISTS idx_bookings_venue_date ON public.bookings (venue_id, booking_date);
CREATE INDEX IF NOT EXISTS idx_bookings_ref ON public.bookings (booking_ref);
CREATE INDEX IF NOT EXISTS idx_bookings_status ON public.bookings (status);
CREATE INDEX IF NOT EXISTS idx_bookings_customer_id ON public.bookings (customer_id);

CREATE INDEX IF NOT EXISTS idx_permanent_facility_dow ON public.permanent_bookings (facility_id, day_of_week);
CREATE INDEX IF NOT EXISTS idx_permanent_releases_lookup ON public.permanent_booking_releases (permanent_booking_id, release_date);

CREATE INDEX IF NOT EXISTS idx_guest_otp_lookup ON public.guest_otp_sessions (phone, verification_token);
CREATE INDEX IF NOT EXISTS idx_booking_payments_booking ON public.booking_payments (booking_id);
CREATE INDEX IF NOT EXISTS idx_sub_payments_venue ON public.subscription_payments (venue_id);

CREATE INDEX IF NOT EXISTS idx_audit_logs_target ON public.audit_logs (target_entity, target_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_actor ON public.audit_logs (actor_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_venue ON public.audit_logs (venue_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_created_at ON public.audit_logs (created_at DESC);

-- ----------------------------------------------------------------------------
-- 5. TRIGGERS & AUTOMATION FUNCTIONS
-- ----------------------------------------------------------------------------

-- Trigger A: Update updated_at
CREATE OR REPLACE FUNCTION public.fn_handle_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp; -- SECURITY INVOKER so current_user reflects actual caller

DROP TRIGGER IF EXISTS trg_venues_updated_at ON public.venues;
CREATE TRIGGER trg_venues_updated_at BEFORE UPDATE ON public.venues FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

DROP TRIGGER IF EXISTS trg_facilities_updated_at ON public.facilities;
CREATE TRIGGER trg_facilities_updated_at BEFORE UPDATE ON public.facilities FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

DROP TRIGGER IF EXISTS trg_pricing_rules_updated_at ON public.pricing_rules;
CREATE TRIGGER trg_pricing_rules_updated_at BEFORE UPDATE ON public.pricing_rules FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

DROP TRIGGER IF EXISTS trg_bookings_updated_at ON public.bookings;
CREATE TRIGGER trg_bookings_updated_at BEFORE UPDATE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

DROP TRIGGER IF EXISTS trg_booking_payments_updated_at ON public.booking_payments;
CREATE TRIGGER trg_booking_payments_updated_at BEFORE UPDATE ON public.booking_payments FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

DROP TRIGGER IF EXISTS trg_permanent_bookings_updated_at ON public.permanent_bookings;
CREATE TRIGGER trg_permanent_bookings_updated_at BEFORE UPDATE ON public.permanent_bookings FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

DROP TRIGGER IF EXISTS trg_venue_subscriptions_updated_at ON public.venue_subscriptions;
CREATE TRIGGER trg_venue_subscriptions_updated_at BEFORE UPDATE ON public.venue_subscriptions FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

DROP TRIGGER IF EXISTS trg_subscription_payments_updated_at ON public.subscription_payments;
CREATE TRIGGER trg_subscription_payments_updated_at BEFORE UPDATE ON public.subscription_payments FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

DROP TRIGGER IF EXISTS trg_guest_otp_sessions_updated_at ON public.guest_otp_sessions;
CREATE TRIGGER trg_guest_otp_sessions_updated_at BEFORE UPDATE ON public.guest_otp_sessions FOR EACH ROW EXECUTE FUNCTION public.fn_handle_updated_at();

-- Trigger B: Compute start/end minutes for pricing rules
CREATE OR REPLACE FUNCTION public.fn_compute_pricing_minutes()
RETURNS TRIGGER AS $$
BEGIN
    NEW.start_minutes := EXTRACT(HOUR FROM NEW.start_time) * 60 + EXTRACT(MINUTE FROM NEW.start_time);
    IF NEW.end_time = '00:00:00'::TIME THEN
        NEW.end_minutes := 1440;
    ELSE
        NEW.end_minutes := EXTRACT(HOUR FROM NEW.end_time) * 60 + EXTRACT(MINUTE FROM NEW.end_time);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp; -- SECURITY INVOKER so current_user reflects actual caller

DROP TRIGGER IF EXISTS trg_compute_pricing_minutes ON public.pricing_rules;
CREATE TRIGGER trg_compute_pricing_minutes
BEFORE INSERT OR UPDATE OF start_time, end_time ON public.pricing_rules
FOR EACH ROW EXECUTE FUNCTION public.fn_compute_pricing_minutes();

-- Trigger C: Compute slot_range with buffer_minutes in Asia/Colombo
CREATE OR REPLACE FUNCTION public.fn_compute_booking_slot_range()
RETURNS TRIGGER AS $$
DECLARE
    v_buffer_minutes INTEGER := 0;
    v_start_ts TIMESTAMPTZ;
    v_end_ts TIMESTAMPTZ;
BEGIN
    SELECT buffer_minutes INTO v_buffer_minutes
    FROM public.facilities WHERE id = NEW.facility_id;

    v_start_ts := (NEW.booking_date + NEW.start_time) AT TIME ZONE 'Asia/Colombo';
    
    IF NEW.end_time = '00:00:00'::TIME THEN
        v_end_ts := ((NEW.booking_date + INTERVAL '1 day') + '00:00:00'::TIME) AT TIME ZONE 'Asia/Colombo';
    ELSE
        v_end_ts := (NEW.booking_date + NEW.end_time) AT TIME ZONE 'Asia/Colombo';
    END IF;

    -- Include physical buffer spacing into reservation boundary
    IF COALESCE(v_buffer_minutes, 0) > 0 THEN
        v_end_ts := v_end_ts + (v_buffer_minutes * INTERVAL '1 minute');
    END IF;

    NEW.slot_range := TSTZRANGE(v_start_ts, v_end_ts, '[)');
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp; -- SECURITY INVOKER so current_user reflects actual caller

DROP TRIGGER IF EXISTS trg_compute_booking_slot_range ON public.bookings;
CREATE TRIGGER trg_compute_booking_slot_range
BEFORE INSERT OR UPDATE OF booking_date, start_time, end_time, facility_id ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.fn_compute_booking_slot_range();

-- Trigger C2: Cascade Facility Buffer Changes to Future Confirmed Bookings
CREATE OR REPLACE FUNCTION public.fn_cascade_facility_buffer_change()
RETURNS TRIGGER AS $$
DECLARE
    v_today DATE;
    v_booking RECORD;
    v_start_ts TIMESTAMPTZ;
    v_end_ts TIMESTAMPTZ;
    v_new_range TSTZRANGE;
BEGIN
    IF OLD.buffer_minutes IS DISTINCT FROM NEW.buffer_minutes THEN
        v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
        -- Recompute slot_range for future confirmed bookings
        UPDATE public.bookings
        SET updated_at = NOW()
        WHERE facility_id = NEW.id
          AND booking_date >= v_today
          AND status = 'confirmed';

        -- Update future confirmed bookings' slot_range to incorporate the new buffer
        FOR v_booking IN 
            SELECT id, booking_date, start_time, end_time
            FROM public.bookings
            WHERE facility_id = NEW.id
              AND booking_date >= v_today
              AND status = 'confirmed'
            ORDER BY booking_date ASC, start_time ASC
        LOOP
            v_start_ts := (v_booking.booking_date + v_booking.start_time) AT TIME ZONE 'Asia/Colombo';
            IF v_booking.end_time = '00:00:00'::TIME THEN
                v_end_ts := ((v_booking.booking_date + INTERVAL '1 day') + '00:00:00'::TIME) AT TIME ZONE 'Asia/Colombo';
            ELSE
                v_end_ts := (v_booking.booking_date + v_booking.end_time) AT TIME ZONE 'Asia/Colombo';
            END IF;

            IF COALESCE(NEW.buffer_minutes, 0) > 0 THEN
                v_end_ts := v_end_ts + (NEW.buffer_minutes * INTERVAL '1 minute');
            END IF;

            v_new_range := TSTZRANGE(v_start_ts, v_end_ts, '[)');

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

-- Helper check for super admin
CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS BOOLEAN AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.profiles
        WHERE id = auth.uid() AND role = 'super_admin'
    );
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

-- Helper check for venue id
CREATE OR REPLACE FUNCTION public.get_auth_venue_id()
RETURNS UUID AS $$
    SELECT venue_id FROM public.profiles WHERE id = auth.uid();
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

-- Trigger D: Role & Tenant Security on profiles (Prevents self-escalation)
CREATE OR REPLACE FUNCTION public.fn_protect_profile_roles()
RETURNS TRIGGER AS $$
DECLARE
    v_is_elevated_context BOOLEAN;
BEGIN
    v_is_elevated_context := (
        current_user IN ('postgres', 'supabase_admin') 
        OR auth.role() = 'service_role' 
        OR public.is_super_admin()
    );

    IF TG_OP = 'INSERT' THEN
        IF (NEW.role != 'customer' OR NEW.venue_id IS NOT NULL) AND NOT v_is_elevated_context THEN
            NEW.role := 'customer';
            NEW.venue_id := NULL;
        END IF;
        RETURN NEW;
    END IF;

    IF OLD.id IS DISTINCT FROM NEW.id THEN
        RAISE EXCEPTION 'Changing profile user ID is not permitted.';
    END IF;

    IF (OLD.role IS DISTINCT FROM NEW.role) OR (OLD.venue_id IS DISTINCT FROM NEW.venue_id) THEN
        IF NOT v_is_elevated_context THEN
            RAISE EXCEPTION 'Access Denied: Only Super Administrators or trusted service role can alter roles or venue bindings.';
        END IF;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp; -- SECURITY INVOKER so current_user reflects actual caller

DROP TRIGGER IF EXISTS trg_protect_profile_roles ON public.profiles;
CREATE TRIGGER trg_protect_profile_roles
BEFORE INSERT OR UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_protect_profile_roles();

-- Trigger E: Automatically create customer profile on Supabase auth signup (Guarded for auth.users existence)
CREATE OR REPLACE FUNCTION public.fn_handle_new_auth_user()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO public.profiles (id, full_name, phone, role, venue_id)
    VALUES (
        NEW.id,
        COALESCE(NEW.raw_user_meta_data->>'full_name', 'Courtly Player'),
        NEW.phone,
        'customer',
        NULL
    )
    ON CONFLICT (id) DO NOTHING;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'auth' AND tablename = 'users') THEN
        DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
        CREATE TRIGGER on_auth_user_created
        AFTER INSERT ON auth.users
        FOR EACH ROW EXECUTE FUNCTION public.fn_handle_new_auth_user();
    END IF;
END $$;

-- Internal Helper: Record Audit Log Event
CREATE OR REPLACE FUNCTION public.fn_record_audit_log(
    p_action TEXT,
    p_target_entity TEXT,
    p_target_id UUID,
    p_venue_id UUID,
    p_details JSONB DEFAULT '{}'::jsonb
)
RETURNS VOID AS $$
DECLARE
    v_actor_id UUID;
    v_actor_role TEXT;
BEGIN
    v_actor_id := auth.uid();
    IF v_actor_id IS NOT NULL THEN
        SELECT role::text INTO v_actor_role FROM public.profiles WHERE id = v_actor_id;
    END IF;

    INSERT INTO public.audit_logs (
        actor_id,
        actor_role,
        action,
        target_entity,
        target_id,
        venue_id,
        details
    ) VALUES (
        v_actor_id,
        COALESCE(v_actor_role, 'system'),
        p_action,
        p_target_entity,
        p_target_id,
        p_venue_id,
        p_details
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ----------------------------------------------------------------------------
-- 6. BUSINESS LOGIC & ENFORCEMENT FUNCTIONS
-- ----------------------------------------------------------------------------

-- Function 1: Server-Side Dynamic Pricing Calculator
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
    v_venue_starting_price NUMERIC;
    v_is_weekend BOOLEAN;
    v_day_type day_type;
    v_start_min INTEGER;
    v_end_min INTEGER;
    v_curr_min INTEGER;
    v_slot_price NUMERIC := 0;
    v_step_rate NUMERIC;
    v_total_hours NUMERIC;
BEGIN
    SELECT f.venue_id, v.starting_price_per_hour 
    INTO v_venue_id, v_venue_starting_price 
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

        -- Fallback to the venue's registered starting price if no specific rule is entered
        IF v_step_rate IS NULL THEN
            v_step_rate := COALESCE(v_venue_starting_price, 2000.00);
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

-- Internal Function: Shared Validation Engine for Guest and Admin Bookings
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

    o_clean_phone := REGEXP_REPLACE(p_customer_mobile, '\s+', '', 'g');
    IF o_clean_phone !~ '^(?:\+94|0)?[1-9]\d{8}$' THEN
        RAISE EXCEPTION 'Valid Sri Lankan mobile number required (e.g., 0771234567 or +94771234567).';
    END IF;

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    IF p_booking_date < v_today THEN
        RAISE EXCEPTION 'Cannot book a date in the past.';
    END IF;

    IF (EXTRACT(MINUTE FROM p_start_time) NOT IN (0, 30)) OR (EXTRACT(MINUTE FROM p_end_time) NOT IN (0, 30)) THEN
        RAISE EXCEPTION 'Booking start and end times must be aligned to 30-minute intervals (:00 or :30).';
    END IF;

    -- Lock facility row to serialize concurrent booking checks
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

    -- Duration validation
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

    -- Operating hours validation
    IF p_start_time < o_ven.opening_time THEN
        RAISE EXCEPTION 'Booking start time (%) is earlier than venue opening time (%).', p_start_time, o_ven.opening_time;
    END IF;
    IF o_ven.closing_time != '00:00:00'::TIME AND p_end_time > o_ven.closing_time THEN
        RAISE EXCEPTION 'Booking end time (%) is later than venue closing time (%).', p_end_time, o_ven.closing_time;
    END IF;

    -- Sport check
    IF NOT (p_sport = ANY(o_fac.sports)) THEN
        RAISE EXCEPTION 'Sport "%" is not offered at facility "%". Offered sports: %',
            p_sport, o_fac.name, array_to_string(o_fac.sports, ', ');
    END IF;

    -- Active Permanent Booking Series Overlap Check (covers unmaterialized series)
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

    -- Server price calculation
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

-- Function 2: Request Guest Booking OTP (Cryptographic Random Generation, Zero Shortcuts)
CREATE OR REPLACE FUNCTION public.request_guest_booking_otp(
    p_phone TEXT
)
RETURNS JSONB AS $$
DECLARE
    v_clean_phone TEXT;
    v_recent_requests INTEGER;
    v_random_bytes BYTEA;
    v_random_int INTEGER;
    v_generated_otp TEXT;
    v_otp_hash TEXT;
BEGIN
    v_clean_phone := REGEXP_REPLACE(p_phone, '\s+', '', 'g');
    IF v_clean_phone !~ '^(?:\+94|0)?[1-9]\d{8}$' THEN
        RAISE EXCEPTION 'Invalid mobile phone number format.';
    END IF;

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

    -- Generate cryptographically random 6-digit numeric OTP (100000 - 999999) using pgcrypto CSPRNG
    v_random_bytes := gen_random_bytes(4);
    v_random_int := ((get_byte(v_random_bytes, 0) & 127) << 24)
                  | (get_byte(v_random_bytes, 1) << 16)
                  | (get_byte(v_random_bytes, 2) << 8)
                  | get_byte(v_random_bytes, 3);
    v_generated_otp := LPAD(((v_random_int % 900000) + 100000)::TEXT, 6, '0');
    v_otp_hash := crypt(v_generated_otp, gen_salt('bf', 8));

    INSERT INTO public.guest_otp_sessions (
        phone,
        otp_hash,
        expires_at
    ) VALUES (
        v_clean_phone,
        v_otp_hash,
        NOW() + INTERVAL '10 minutes'
    );

    -- Production response: never leaks the raw OTP
    RETURN jsonb_build_object(
        'success', TRUE,
        'message', 'Verification code dispatched to mobile phone.',
        'expires_in_seconds', 600
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions, pg_temp;

-- Function 3: Verify Guest Booking OTP (Safe Attempt Persistence & Lockout)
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
    v_clean_phone := REGEXP_REPLACE(p_phone, '\s+', '', 'g');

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
            expires_at = NOW() + INTERVAL '15 minutes', -- 15-minute window to finalize booking
            updated_at = NOW()
        WHERE id = v_session.id;

        RETURN jsonb_build_object(
            'success', TRUE,
            'verification_token', v_token,
            'message', 'Mobile number verified successfully.'
        );
    ELSE
        -- Persistently record failed attempt
        UPDATE public.guest_otp_sessions
        SET attempts = attempts + 1,
            updated_at = NOW()
        WHERE id = v_session.id;

        IF (v_session.attempts + 1) >= 5 THEN
            -- Invalidate session on 5th failure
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

-- Function 4: Clean Expired OTP Sessions
CREATE OR REPLACE FUNCTION public.cleanup_expired_otp_sessions()
RETURNS INTEGER AS $$
DECLARE
    v_deleted INTEGER;
BEGIN
    DELETE FROM public.guest_otp_sessions
    WHERE expires_at < (NOW() - INTERVAL '1 day');
    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 5: Secure Guest Booking Creation
CREATE OR REPLACE FUNCTION public.create_guest_booking(
    p_facility_id UUID,
    p_verification_token UUID,
    p_customer_name TEXT,
    p_customer_mobile TEXT,
    p_sport TEXT,
    p_booking_date DATE,
    p_start_time TIME,
    p_end_time TIME,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_verified_phone TEXT;
    v_val RECORD;
    v_ref TEXT;
    v_random_suffix TEXT;
    v_new_booking public.bookings%ROWTYPE;
BEGIN
    -- ATOMIC SINGLE-USE TOKEN CONSUMPTION
    UPDATE public.guest_otp_sessions
    SET is_used = TRUE,
        updated_at = NOW()
    WHERE verification_token = p_verification_token
      AND is_verified = TRUE
      AND is_used = FALSE
      AND expires_at > NOW()
    RETURNING phone INTO v_verified_phone;

    IF v_verified_phone IS NULL THEN
        RAISE EXCEPTION 'Invalid, expired, or already consumed OTP verification token.';
    END IF;

    -- Parity Validation
    SELECT * INTO v_val FROM public.fn_validate_and_prepare_booking(
        p_facility_id, p_customer_name, p_customer_mobile, p_sport,
        p_booking_date, p_start_time, p_end_time, NULL
    );

    IF v_val.o_clean_phone != v_verified_phone THEN
        RAISE EXCEPTION 'Customer phone number (%) does not match the verified OTP session phone (%).',
            v_val.o_clean_phone, v_verified_phone;
    END IF;

    -- Reference Generation
    LOOP
        v_random_suffix := LPAD(FLOOR(RANDOM() * 90000 + 10000)::TEXT, 5, '0');
        v_ref := 'CRTL-' || v_random_suffix;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.bookings WHERE booking_ref = v_ref);
    END LOOP;

    INSERT INTO public.bookings (
        booking_ref,
        venue_id,
        facility_id,
        reservation_type,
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
        notes,
        booking_source,
        is_otp_verified,
        customer_id
    ) VALUES (
        v_ref,
        (v_val.o_ven).id,
        p_facility_id,
        'casual',
        TRIM(p_customer_name),
        v_val.o_clean_phone,
        p_sport,
        p_booking_date,
        p_start_time,
        p_end_time,
        v_val.o_calc_hours,
        v_val.o_calc_rate,
        v_val.o_final_price,
        'confirmed',
        'pending_at_venue',
        p_notes,
        'customer_web',
        TRUE,
        auth.uid()
    ) RETURNING * INTO v_new_booking;

    PERFORM public.fn_record_audit_log('CREATE_GUEST_BOOKING', 'bookings', v_new_booking.id, (v_val.o_ven).id, jsonb_build_object('booking_ref', v_ref));

    RETURN to_jsonb(v_new_booking);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 6: Secure Admin Booking Creation (Bypasses OTP, Enforces Business Rules & Tenant Boundary)
CREATE OR REPLACE FUNCTION public.create_admin_booking(
    p_facility_id UUID,
    p_customer_name TEXT,
    p_customer_mobile TEXT,
    p_sport TEXT,
    p_booking_date DATE,
    p_start_time TIME,
    p_end_time TIME,
    p_booking_source TEXT DEFAULT 'venue_admin_walkin',
    p_custom_price NUMERIC DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_caller_role user_role;
    v_caller_venue UUID;
    v_val RECORD;
    v_ref TEXT;
    v_random_suffix TEXT;
    v_new_booking public.bookings%ROWTYPE;
BEGIN
    SELECT role, venue_id INTO v_caller_role, v_caller_venue
    FROM public.profiles WHERE id = auth.uid();

    IF v_caller_role IS NULL OR v_caller_role NOT IN ('venue_admin', 'super_admin') THEN
        RAISE EXCEPTION 'Access Denied: Only venue administrators or super admins can create admin bookings.';
    END IF;

    -- Parity Validation
    SELECT * INTO v_val FROM public.fn_validate_and_prepare_booking(
        p_facility_id, p_customer_name, p_customer_mobile, p_sport,
        p_booking_date, p_start_time, p_end_time, p_custom_price
    );

    IF v_caller_role = 'venue_admin' AND (v_caller_venue IS NULL OR v_caller_venue != (v_val.o_ven).id) THEN
        RAISE EXCEPTION 'Tenant Violation: Venue Admins can only create reservations within their own venue.';
    END IF;

    IF p_booking_source NOT IN ('venue_admin_walkin', 'venue_admin_phone') THEN
        p_booking_source := 'venue_admin_walkin';
    END IF;

    LOOP
        v_random_suffix := LPAD(FLOOR(RANDOM() * 90000 + 10000)::TEXT, 5, '0');
        v_ref := 'CRTL-' || v_random_suffix;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.bookings WHERE booking_ref = v_ref);
    END LOOP;

    INSERT INTO public.bookings (
        booking_ref,
        venue_id,
        facility_id,
        reservation_type,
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
        notes,
        booking_source,
        is_otp_verified,
        booked_by_profile_id
    ) VALUES (
        v_ref,
        (v_val.o_ven).id,
        p_facility_id,
        'casual',
        TRIM(p_customer_name),
        v_val.o_clean_phone,
        p_sport,
        p_booking_date,
        p_start_time,
        p_end_time,
        v_val.o_calc_hours,
        v_val.o_calc_rate,
        v_val.o_final_price,
        'confirmed',
        'pending_at_venue',
        p_notes,
        p_booking_source,
        FALSE,
        auth.uid()
    ) RETURNING * INTO v_new_booking;

    PERFORM public.fn_record_audit_log('CREATE_ADMIN_BOOKING', 'bookings', v_new_booking.id, (v_val.o_ven).id, jsonb_build_object('booking_ref', v_ref, 'booking_source', p_booking_source));

    RETURN to_jsonb(v_new_booking);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 7: Materialize Occurrences for a Permanent Booking (Safe Skip of Pre-occupied Slots)
CREATE OR REPLACE FUNCTION public.materialize_permanent_occurrences(
    p_permanent_booking_id UUID,
    p_horizon_days INTEGER DEFAULT 60
)
RETURNS INTEGER AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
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
        RAISE EXCEPTION 'Permanent booking series not found';
    END IF;

    IF v_pb.status != 'active' THEN
        RAISE EXCEPTION 'Cannot materialize occurrences for a % series.', v_pb.status;
    END IF;

    IF p_horizon_days < 7 OR p_horizon_days > 90 THEN
        RAISE EXCEPTION 'Materialization horizon must be between 7 and 90 days.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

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

    SELECT buffer_minutes INTO v_buffer_minutes 
    FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    v_target_date := GREATEST(v_today, v_pb.effective_from);
    v_end_date := LEAST(v_today + p_horizon_days, COALESCE(v_pb.effective_until, v_today + p_horizon_days));

    WHILE v_target_date <= v_end_date LOOP
        IF EXTRACT(DOW FROM v_target_date) = v_pb.day_of_week THEN
            IF NOT EXISTS (
                SELECT 1 FROM public.bookings
                WHERE permanent_booking_id = v_pb.id AND booking_date = v_target_date
            ) AND NOT EXISTS (
                SELECT 1 FROM public.permanent_booking_releases
                WHERE permanent_booking_id = v_pb.id AND release_date = v_target_date
            ) THEN
                v_start_ts := (v_target_date + v_pb.start_time) AT TIME ZONE 'Asia/Colombo';
                IF v_pb.end_time = '00:00:00'::TIME THEN
                    v_end_ts := ((v_target_date + INTERVAL '1 day') + '00:00:00'::TIME) AT TIME ZONE 'Asia/Colombo';
                ELSE
                    v_end_ts := (v_target_date + v_pb.end_time) AT TIME ZONE 'Asia/Colombo';
                END IF;
                IF COALESCE(v_buffer_minutes, 0) > 0 THEN
                    v_end_ts := v_end_ts + (v_buffer_minutes * INTERVAL '1 minute');
                END IF;
                v_slot_range := TSTZRANGE(v_start_ts, v_end_ts, '[)');

                -- Skip if a casual booking has already occupied this date/slot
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
                    EXCEPTION WHEN exclusion_violation THEN
                        -- Safely skip if a concurrent transaction claimed this slot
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

-- Function 8: Create Permanent Booking Series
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
    v_caller_role user_role;
    v_caller_venue UUID;
    v_calc_price NUMERIC;
    v_calc_rate NUMERIC;
    v_calc_hours NUMERIC;
    v_series_ref TEXT;
    v_random_suffix TEXT;
    v_pb public.permanent_bookings%ROWTYPE;
    v_test_date DATE;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_fac FROM public.facilities WHERE id = p_facility_id FOR UPDATE;
    IF v_fac.id IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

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

    IF NOT (p_sport = ANY(v_fac.sports)) THEN
        RAISE EXCEPTION 'Sport "%" is not offered at facility "%".', p_sport, v_fac.name;
    END IF;

    IF p_day_of_week NOT BETWEEN 0 AND 6 THEN
        RAISE EXCEPTION 'Day of week must be between 0 (Sunday) and 6 (Saturday).';
    END IF;

    IF p_effective_until IS NOT NULL AND p_effective_until < p_effective_from THEN
        RAISE EXCEPTION 'Effective end date cannot be earlier than start date.';
    END IF;

    v_test_date := p_effective_from + ((p_day_of_week - EXTRACT(DOW FROM p_effective_from)::int + 7) % 7);

    SELECT total_price, effective_hourly_rate, duration_hours
    INTO v_calc_price, v_calc_rate, v_calc_hours
    FROM public.calculate_booking_price(p_facility_id, v_test_date, p_start_time, p_end_time);

    v_random_suffix := LPAD(FLOOR(RANDOM() * 9000 + 1000)::TEXT, 4, '0');
    v_series_ref := 'PERM-' || v_random_suffix;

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
        REGEXP_REPLACE(p_customer_mobile, '\s+', '', 'g'),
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
        p_notes,
        auth.uid()
    ) RETURNING * INTO v_pb;

    PERFORM public.fn_record_audit_log('CREATE_PERMANENT_SERIES', 'permanent_bookings', v_pb.id, v_fac.venue_id, jsonb_build_object('series_ref', v_series_ref));

    PERFORM public.materialize_permanent_occurrences(v_pb.id, 60);

    RETURN to_jsonb(v_pb);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 9: Release Permanent Booking Occurrence
CREATE OR REPLACE FUNCTION public.release_permanent_booking_occurrence(
    p_permanent_booking_id UUID,
    p_release_date DATE,
    p_reason TEXT DEFAULT 'Released by admin for customer bookings'
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_today DATE;
    v_updated_rows INTEGER;
    v_release public.permanent_booking_releases%ROWTYPE;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_pb FROM public.permanent_bookings WHERE id = p_permanent_booking_id;
    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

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

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    IF p_release_date < v_today THEN
        RAISE EXCEPTION 'Cannot release a past occurrence.';
    END IF;

    IF EXTRACT(DOW FROM p_release_date) != v_pb.day_of_week THEN
        RAISE EXCEPTION 'Release date does not match the recurring day of week for this series.';
    END IF;

    IF p_release_date < v_pb.effective_from OR (v_pb.effective_until IS NOT NULL AND p_release_date > v_pb.effective_until) THEN
        RAISE EXCEPTION 'Release date is outside the active effective range of this permanent series.';
    END IF;

    PERFORM id FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    UPDATE public.bookings
    SET status = 'released',
        updated_at = NOW()
    WHERE permanent_booking_id = v_pb.id
      AND booking_date = p_release_date
      AND status = 'confirmed';
    
    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows = 0 THEN
        RAISE EXCEPTION 'No confirmed occurrence found on % to release (may already be released or unmaterialized).', p_release_date;
    END IF;

    INSERT INTO public.permanent_booking_releases (
        permanent_booking_id,
        venue_id,
        release_date,
        reason,
        released_by
    ) VALUES (
        v_pb.id,
        v_pb.venue_id,
        p_release_date,
        p_reason,
        auth.uid()
    )
    ON CONFLICT (permanent_booking_id, release_date) DO UPDATE
    SET reason = EXCLUDED.reason, created_at = NOW()
    RETURNING * INTO v_release;

    PERFORM public.fn_record_audit_log('RELEASE_PERMANENT_OCCURRENCE', 'permanent_booking_releases', v_release.id, v_pb.venue_id, jsonb_build_object('release_date', p_release_date));

    RETURN to_jsonb(v_release);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 10: Un-Release (Reclaim) Permanent Occurrence
CREATE OR REPLACE FUNCTION public.unrelease_permanent_booking_occurrence(
    p_permanent_booking_id UUID,
    p_release_date DATE
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_updated_rows INTEGER;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_pb FROM public.permanent_bookings WHERE id = p_permanent_booking_id;
    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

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

    IF p_release_date < (NOW() AT TIME ZONE 'Asia/Colombo')::DATE THEN
        RAISE EXCEPTION 'Cannot reclaim a past occurrence.';
    END IF;

    PERFORM id FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    BEGIN
        -- Re-activate booking row (Physical GiST exclusion constraint blocks this if a replacement booking took the slot)
        UPDATE public.bookings
        SET status = 'confirmed',
            updated_at = NOW()
        WHERE permanent_booking_id = p_permanent_booking_id
          AND booking_date = p_release_date
          AND status = 'released';
    EXCEPTION WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Cannot reclaim this slot: An active customer booking has already claimed this released slot.';
    END;

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows = 0 THEN
        RAISE EXCEPTION 'No released occurrence found on % to reclaim.', p_release_date;
    END IF;

    DELETE FROM public.permanent_booking_releases
    WHERE permanent_booking_id = p_permanent_booking_id AND release_date = p_release_date;

    PERFORM public.fn_record_audit_log('RECLAIM_PERMANENT_OCCURRENCE', 'permanent_bookings', p_permanent_booking_id, v_pb.venue_id, jsonb_build_object('date', p_release_date));

    RETURN jsonb_build_object('success', TRUE, 'message', 'Permanent occurrence reclaimed successfully.');
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 11: Cancel Booking (Unified Authorization for Customers and Admins)
CREATE OR REPLACE FUNCTION public.cancel_booking(
    p_booking_id UUID,
    p_reason TEXT DEFAULT 'Cancelled by user'
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_id UUID;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_now TIMESTAMPTZ;
    v_booking_start TIMESTAMPTZ;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id FOR UPDATE;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    IF v_b.status = 'cancelled' THEN
        RETURN to_jsonb(v_b);
    END IF;

    IF v_b.status IN ('completed', 'released') THEN
        RAISE EXCEPTION 'Cannot cancel a booking that is %.', v_b.status;
    END IF;

    v_caller_id := auth.uid();
    IF v_caller_id IS NOT NULL THEN
        SELECT role, venue_id INTO v_caller_role, v_caller_venue 
        FROM public.profiles WHERE id = v_caller_id;
    END IF;

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_id IS NOT NULL AND v_b.customer_id IS NOT NULL AND v_b.customer_id = v_caller_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access Denied: You do not have permission to cancel this booking.';
    END IF;

    v_now := NOW() AT TIME ZONE 'Asia/Colombo';
    v_booking_start := (v_b.booking_date + v_b.start_time) AT TIME ZONE 'Asia/Colombo';

    IF v_caller_role = 'customer' AND v_booking_start <= v_now THEN
        RAISE EXCEPTION 'Cannot cancel a booking that has already started or elapsed.';
    END IF;

    UPDATE public.bookings
    SET status = 'cancelled',
        cancellation_reason = p_reason,
        cancelled_at = NOW(),
        cancelled_by = v_caller_id,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('CANCEL_BOOKING', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('reason', p_reason));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 12: Controlled Status Transitions & Audit (Admin Portal)
CREATE OR REPLACE FUNCTION public.admin_update_booking_status(
    p_booking_id UUID,
    p_new_status booking_status,
    p_cancellation_reason TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Cannot update booking of another venue.';
    END IF;

    IF v_b.status = 'confirmed' AND p_new_status NOT IN ('completed', 'cancelled', 'no-show') THEN
        RAISE EXCEPTION 'Invalid status transition from confirmed to %.', p_new_status;
    END IF;
    IF v_b.status IN ('completed', 'cancelled', 'no-show', 'released') THEN
        RAISE EXCEPTION 'Cannot change status of a % booking.', v_b.status;
    END IF;

    UPDATE public.bookings
    SET status = p_new_status,
        cancellation_reason = CASE WHEN p_new_status = 'cancelled' THEN p_cancellation_reason ELSE cancellation_reason END,
        cancelled_at = CASE WHEN p_new_status = 'cancelled' THEN NOW() ELSE cancelled_at END,
        cancelled_by = CASE WHEN p_new_status = 'cancelled' THEN auth.uid() ELSE cancelled_by END,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('UPDATE_BOOKING_STATUS', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('new_status', p_new_status));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 13: Controlled Payment Collection at Venue
CREATE OR REPLACE FUNCTION public.admin_collect_booking_payment(
    p_booking_id UUID,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Cannot collect payment for another venue.';
    END IF;

    IF v_b.status = 'cancelled' THEN
        RAISE EXCEPTION 'Cannot collect payment for a cancelled booking.';
    END IF;

    IF v_b.payment_status = 'collected_at_venue' THEN
        RETURN to_jsonb(v_b); -- Idempotent return
    END IF;

    UPDATE public.bookings
    SET payment_status = 'collected_at_venue',
        payment_collected_at = NOW(),
        notes = CASE WHEN p_notes IS NOT NULL THEN COALESCE(notes, '') || ' | ' || p_notes ELSE notes END,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('COLLECT_VENUE_PAYMENT', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('amount', v_b.total_price));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 14: Accurate Public Slot Availability Engine
CREATE OR REPLACE FUNCTION public.get_facility_slot_availability(
    p_facility_id UUID,
    p_date DATE
)
RETURNS TABLE (
    slot_time TEXT,
    end_time TEXT,
    is_available BOOLEAN,
    session_price NUMERIC
) AS $$
DECLARE
    v_venue_id UUID;
    v_buffer_minutes INTEGER;
    v_open_time TIME;
    v_close_time TIME;
    v_open_min INTEGER;
    v_close_min INTEGER;
    v_slot_min INTEGER;
    v_t_start TIME;
    v_t_end TIME;
    v_cand_start TIMESTAMPTZ;
    v_cand_end TIMESTAMPTZ;
    v_cand_range TSTZRANGE;
    v_is_occupied BOOLEAN;
    v_calc_price NUMERIC;
BEGIN
    SELECT f.venue_id, f.buffer_minutes, v.opening_time, v.closing_time
    INTO v_venue_id, v_buffer_minutes, v_open_time, v_close_time
    FROM public.facilities f
    JOIN public.venues v ON v.id = f.venue_id
    WHERE f.id = p_facility_id AND f.is_active = TRUE AND v.is_active = TRUE;

    IF v_venue_id IS NULL THEN
        RETURN;
    END IF;

    v_open_min := (EXTRACT(HOUR FROM v_open_time) * 60 + EXTRACT(MINUTE FROM v_open_time))::int;
    v_close_min := CASE 
        WHEN v_close_time = '00:00:00'::TIME THEN 1440 
        ELSE (EXTRACT(HOUR FROM v_close_time) * 60 + EXTRACT(MINUTE FROM v_close_time))::int 
    END;

    FOR v_slot_min IN v_open_min..(v_close_min - 30) BY 30 LOOP
        v_t_start := (INTERVAL '1 minute' * v_slot_min)::TIME;
        IF v_slot_min + 30 >= 1440 THEN
            v_t_end := '00:00:00'::TIME;
        ELSE
            v_t_end := (INTERVAL '1 minute' * (v_slot_min + 30))::TIME;
        END IF;

        v_cand_start := (p_date + v_t_start) AT TIME ZONE 'Asia/Colombo';
        IF v_t_end = '00:00:00'::TIME THEN
            v_cand_end := ((p_date + INTERVAL '1 day') + '00:00:00'::TIME) AT TIME ZONE 'Asia/Colombo';
        ELSE
            v_cand_end := (p_date + v_t_end) AT TIME ZONE 'Asia/Colombo';
        END IF;

        IF COALESCE(v_buffer_minutes, 0) > 0 THEN
            v_cand_end := v_cand_end + (v_buffer_minutes * INTERVAL '1 minute');
        END IF;

        v_cand_range := TSTZRANGE(v_cand_start, v_cand_end, '[)');

        -- 1. Check against physical bookings ledger
        SELECT EXISTS (
            SELECT 1 FROM public.bookings b
            WHERE b.facility_id = p_facility_id
              AND b.status NOT IN ('cancelled', 'released')
              AND b.slot_range && v_cand_range
        ) INTO v_is_occupied;

        -- 2. If not booked, check against unmaterialized active permanent templates
        IF NOT v_is_occupied THEN
            SELECT EXISTS (
                SELECT 1 FROM public.permanent_bookings pb
                WHERE pb.facility_id = p_facility_id
                  AND pb.status = 'active'
                  AND pb.day_of_week = EXTRACT(DOW FROM p_date)
                  AND p_date >= pb.effective_from
                  AND (pb.effective_until IS NULL OR p_date <= pb.effective_until)
                  AND NOT EXISTS (
                      SELECT 1 FROM public.permanent_booking_releases pbr
                      WHERE pbr.permanent_booking_id = pb.id
                        AND pbr.release_date = p_date
                  )
                  AND int4range(v_slot_min, v_slot_min + 30, '[)') && int4range(
                      (EXTRACT(HOUR FROM pb.start_time) * 60 + EXTRACT(MINUTE FROM pb.start_time))::int,
                      (CASE WHEN pb.end_time = '00:00:00'::TIME THEN 1440 ELSE (EXTRACT(HOUR FROM pb.end_time) * 60 + EXTRACT(MINUTE FROM pb.end_time))::int END),
                      '[)'
                  )
            ) INTO v_is_occupied;
        END IF;

        BEGIN
            SELECT total_price INTO v_calc_price
            FROM public.calculate_booking_price(p_facility_id, p_date, v_t_start, v_t_end);
        EXCEPTION WHEN OTHERS THEN
            v_calc_price := NULL;
        END;

        slot_time := TO_CHAR(v_t_start, 'HH24:MI');
        end_time := TO_CHAR(v_t_end, 'HH24:MI');
        is_available := (NOT v_is_occupied) AND (v_calc_price IS NOT NULL);
        session_price := COALESCE(v_calc_price, 0);
        RETURN NEXT;
    END LOOP;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 15: Concurrency-Safe First Super-Admin Bootstrap (Accepts either Email or UUID)
CREATE OR REPLACE FUNCTION public.bootstrap_first_super_admin(
    p_identifier TEXT
)
RETURNS JSONB AS $$
DECLARE
    v_user_id UUID;
    v_profile public.profiles%ROWTYPE;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('courtly_super_admin_bootstrap_lock'));

    IF EXISTS (SELECT 1 FROM public.profiles WHERE role = 'super_admin') THEN
        RAISE EXCEPTION 'A Super Administrator already exists. Bootstrapping is permanently disabled.';
    END IF;

    -- Handle UUID vs Email identifier
    IF p_identifier ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_user_id := p_identifier::UUID;
    ELSE
        BEGIN
            SELECT id INTO v_user_id FROM auth.users WHERE LOWER(email) = LOWER(TRIM(p_identifier));
        EXCEPTION WHEN undefined_table THEN
            v_user_id := NULL;
        END;
    END IF;

    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'No auth user found matching identifier: %', p_identifier;
    END IF;

    UPDATE public.profiles
    SET role = 'super_admin',
        full_name = COALESCE(NULLIF(full_name, 'Courtly Player'), 'Courtly Super Administrator'),
        venue_id = NULL,
        updated_at = NOW()
    WHERE id = v_user_id
    RETURNING * INTO v_profile;

    IF v_profile.id IS NULL THEN
        INSERT INTO public.profiles (id, full_name, phone, role, venue_id)
        VALUES (v_user_id, 'Courtly Super Administrator', NULL, 'super_admin', NULL)
        RETURNING * INTO v_profile;
    END IF;

    PERFORM public.fn_record_audit_log('SUPER_ADMIN_BOOTSTRAP', 'profiles', v_profile.id, NULL, jsonb_build_object('identifier', p_identifier));

    RETURN jsonb_build_object(
        'success', TRUE,
        'message', 'First Super Administrator bootstrapped successfully.',
        'user_id', v_profile.id,
        'role', v_profile.role
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 16: Provision Venue Admin Account
CREATE OR REPLACE FUNCTION public.provision_venue_admin_account(
    p_user_id UUID,
    p_venue_id UUID,
    p_full_name TEXT,
    p_phone TEXT
)
RETURNS VOID AS $$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Access Denied: Only platform Super Administrators can provision venue administrators.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.venues WHERE id = p_venue_id) THEN
        RAISE EXCEPTION 'Target venue does not exist.';
    END IF;

    INSERT INTO public.profiles (id, full_name, phone, role, venue_id)
    VALUES (p_user_id, p_full_name, p_phone, 'venue_admin', p_venue_id)
    ON CONFLICT (id) DO UPDATE
    SET role = 'venue_admin',
        venue_id = p_venue_id,
        full_name = p_full_name,
        phone = p_phone,
        updated_at = NOW();

    PERFORM public.fn_record_audit_log('PROVISION_VENUE_ADMIN', 'profiles', p_user_id, p_venue_id, jsonb_build_object('full_name', p_full_name));
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 17: Super-Admin Record Subscription Payment
CREATE OR REPLACE FUNCTION public.superadmin_record_subscription_payment(
    p_venue_id UUID,
    p_amount NUMERIC,
    p_payment_method TEXT,
    p_payment_reference_number TEXT,
    p_billing_period_start DATE,
    p_billing_period_end DATE,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_sub public.venue_subscriptions%ROWTYPE;
    v_payment public.subscription_payments%ROWTYPE;
    v_ref TEXT;
    v_random_suffix TEXT;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Access Denied: Only Super Administrators can record subscription payments.';
    END IF;

    SELECT * INTO v_sub FROM public.venue_subscriptions WHERE venue_id = p_venue_id FOR UPDATE;
    IF v_sub.id IS NULL THEN
        RAISE EXCEPTION 'Venue subscription record not found for venue %', p_venue_id;
    END IF;

    IF p_amount <= 0 THEN
        RAISE EXCEPTION 'Payment amount must be greater than zero.';
    END IF;

    IF p_billing_period_end < p_billing_period_start THEN
        RAISE EXCEPTION 'Billing period end date cannot be earlier than start date.';
    END IF;

    LOOP
        v_random_suffix := LPAD(FLOOR(RANDOM() * 900000 + 100000)::TEXT, 6, '0');
        v_ref := 'SUB-PAY-' || v_random_suffix;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.subscription_payments WHERE payment_ref = v_ref);
    END LOOP;

    INSERT INTO public.subscription_payments (
        subscription_id,
        venue_id,
        payment_ref,
        amount,
        currency,
        billing_period_start,
        billing_period_end,
        payment_date,
        payment_method,
        payment_reference_number,
        verification_status,
        recorded_by,
        notes
    ) VALUES (
        v_sub.id,
        p_venue_id,
        v_ref,
        p_amount,
        'LKR',
        p_billing_period_start,
        p_billing_period_end,
        CURRENT_DATE,
        p_payment_method,
        p_payment_reference_number,
        'verified',
        'super_admin',
        p_notes
    ) RETURNING * INTO v_payment;

    UPDATE public.venue_subscriptions
    SET status = 'active',
        current_period_start = p_billing_period_start,
        current_period_end = p_billing_period_end,
        next_billing_date = p_billing_period_end + INTERVAL '1 day',
        grace_period_until = NULL,
        updated_at = NOW()
    WHERE id = v_sub.id;

    PERFORM public.fn_record_audit_log('RECORD_SUBSCRIPTION_PAYMENT', 'subscription_payments', v_payment.id, p_venue_id, jsonb_build_object('payment_ref', v_ref, 'amount', p_amount));

    RETURN to_jsonb(v_payment);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 18: Super-Admin Verify Subscription Payment
CREATE OR REPLACE FUNCTION public.superadmin_verify_subscription_payment(
    p_payment_id UUID,
    p_status subscription_payment_status,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_payment public.subscription_payments%ROWTYPE;
    v_sub public.venue_subscriptions%ROWTYPE;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Access Denied: Only Super Administrators can verify subscription payments.';
    END IF;

    SELECT * INTO v_payment FROM public.subscription_payments WHERE id = p_payment_id FOR UPDATE;
    IF v_payment.id IS NULL THEN
        RAISE EXCEPTION 'Subscription payment record not found.';
    END IF;

    SELECT * INTO v_sub FROM public.venue_subscriptions WHERE id = v_payment.subscription_id FOR UPDATE;
    IF v_sub.id IS NULL THEN
        RAISE EXCEPTION 'Subscription record not found.';
    END IF;

    UPDATE public.subscription_payments
    SET verification_status = p_status,
        notes = CASE WHEN p_notes IS NOT NULL THEN COALESCE(notes, '') || ' | ' || p_notes ELSE notes END,
        updated_at = NOW()
    WHERE id = p_payment_id
    RETURNING * INTO v_payment;

    IF p_status = 'verified' THEN
        UPDATE public.venue_subscriptions
        SET status = 'active',
            current_period_start = v_payment.billing_period_start,
            current_period_end = v_payment.billing_period_end,
            next_billing_date = v_payment.billing_period_end + INTERVAL '1 day',
            grace_period_until = NULL,
            updated_at = NOW()
        WHERE id = v_sub.id;
    END IF;

    PERFORM public.fn_record_audit_log('VERIFY_SUBSCRIPTION_PAYMENT', 'subscription_payments', p_payment_id, v_payment.venue_id, jsonb_build_object('status', p_status));

    RETURN to_jsonb(v_payment);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 19: Super-Admin Update Venue Subscription Status
CREATE OR REPLACE FUNCTION public.superadmin_update_subscription_status(
    p_subscription_id UUID,
    p_new_status subscription_status
)
RETURNS JSONB AS $$
DECLARE
    v_sub public.venue_subscriptions%ROWTYPE;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Access Denied: Only Super Administrators can modify subscription statuses.';
    END IF;

    UPDATE public.venue_subscriptions
    SET status = p_new_status,
        updated_at = NOW()
    WHERE id = p_subscription_id
    RETURNING * INTO v_sub;

    IF v_sub.id IS NULL THEN
        RAISE EXCEPTION 'Subscription record not found.';
    END IF;

    PERFORM public.fn_record_audit_log('UPDATE_SUBSCRIPTION_STATUS', 'venue_subscriptions', p_subscription_id, v_sub.venue_id, jsonb_build_object('status', p_new_status));

    RETURN to_jsonb(v_sub);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ----------------------------------------------------------------------------
-- 7. REFINED POSTGRESQL PERMISSIONS & GRANTS
-- ----------------------------------------------------------------------------

-- A. Revoke all direct writes on core transactional ledgers
REVOKE ALL ON TABLE public.guest_otp_sessions FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.audit_logs FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.bookings FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.permanent_bookings FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.permanent_booking_releases FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.venue_subscriptions FROM PUBLIC, anon, authenticated;

-- B. Table-Level Grants (Reads filtered by RLS policies)
GRANT SELECT ON public.venues TO anon, authenticated;
GRANT SELECT ON public.facilities TO anon, authenticated;
GRANT SELECT ON public.pricing_rules TO anon, authenticated;

GRANT SELECT ON public.bookings TO authenticated;
GRANT SELECT ON public.booking_payments TO authenticated;
GRANT SELECT ON public.profiles TO authenticated;
GRANT UPDATE (full_name, phone) ON public.profiles TO authenticated;
GRANT SELECT ON public.permanent_bookings TO authenticated;
GRANT SELECT ON public.permanent_booking_releases TO authenticated;
GRANT SELECT ON public.venue_subscriptions TO authenticated;
GRANT SELECT, INSERT ON public.subscription_payments TO authenticated;
GRANT SELECT ON public.audit_logs TO authenticated;

-- Admin direct configuration grants (governed by RLS)
GRANT INSERT, UPDATE, DELETE ON public.venues TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.facilities TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.pricing_rules TO authenticated;

-- C. Revoke execution from PUBLIC for all custom procedures
REVOKE ALL ON FUNCTION public.calculate_booking_price(UUID, DATE, TIME, TIME) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.request_guest_booking_otp(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.verify_guest_booking_otp(TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.cleanup_expired_otp_sessions() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.fn_validate_and_prepare_booking(UUID, TEXT, TEXT, TEXT, DATE, TIME, TIME, NUMERIC) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_guest_booking(UUID, UUID, TEXT, TEXT, TEXT, DATE, TIME, TIME, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_admin_booking(UUID, TEXT, TEXT, TEXT, DATE, TIME, TIME, TEXT, NUMERIC, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.materialize_permanent_occurrences(UUID, INTEGER) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.release_permanent_booking_occurrence(UUID, DATE, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.unrelease_permanent_booking_occurrence(UUID, DATE) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.cancel_booking(UUID, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_update_booking_status(UUID, booking_status, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_collect_booking_payment(UUID, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_facility_slot_availability(UUID, DATE) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.bootstrap_first_super_admin(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.provision_venue_admin_account(UUID, UUID, TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.superadmin_record_subscription_payment(UUID, NUMERIC, TEXT, TEXT, DATE, DATE, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.superadmin_verify_subscription_payment(UUID, subscription_payment_status, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.superadmin_update_subscription_status(UUID, subscription_status) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.fn_record_audit_log(TEXT, TEXT, UUID, UUID, JSONB) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.is_super_admin() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_auth_venue_id() FROM PUBLIC;

-- D. Public / Guest Execution Grants
GRANT EXECUTE ON FUNCTION public.request_guest_booking_otp(TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_guest_booking_otp(TEXT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_guest_booking(UUID, UUID, TEXT, TEXT, TEXT, DATE, TIME, TIME, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.calculate_booking_price(UUID, DATE, TIME, TIME) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_facility_slot_availability(UUID, DATE) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_super_admin() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_auth_venue_id() TO anon, authenticated;

-- E. Authenticated User & Admin Grants
GRANT EXECUTE ON FUNCTION public.cancel_booking(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_admin_booking(UUID, TEXT, TEXT, TEXT, DATE, TIME, TIME, TEXT, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.materialize_permanent_occurrences(UUID, INTEGER) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.release_permanent_booking_occurrence(UUID, DATE, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.unrelease_permanent_booking_occurrence(UUID, DATE) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_update_booking_status(UUID, booking_status, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_collect_booking_payment(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.provision_venue_admin_account(UUID, UUID, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.superadmin_record_subscription_payment(UUID, NUMERIC, TEXT, TEXT, DATE, DATE, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.superadmin_verify_subscription_payment(UUID, subscription_payment_status, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.superadmin_update_subscription_status(UUID, subscription_status) TO authenticated;

-- F. Service Role Only Grants
GRANT EXECUTE ON FUNCTION public.bootstrap_first_super_admin(TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.cleanup_expired_otp_sessions() TO service_role;

-- ----------------------------------------------------------------------------
-- 8. ROW LEVEL SECURITY (RLS) POLICIES
-- ----------------------------------------------------------------------------
ALTER TABLE public.venues ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.facilities ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pricing_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bookings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.booking_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.guest_otp_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.permanent_bookings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.permanent_booking_releases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.venue_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

-- Venues Policies
DROP POLICY IF EXISTS "Public read active venues" ON public.venues;
CREATE POLICY "Public read active venues" ON public.venues FOR SELECT
USING (is_active = TRUE OR public.is_super_admin() OR id = public.get_auth_venue_id());

DROP POLICY IF EXISTS "Venue admins update own venue" ON public.venues;
CREATE POLICY "Venue admins update own venue" ON public.venues FOR UPDATE
TO authenticated
USING (id = public.get_auth_venue_id() OR public.is_super_admin());

DROP POLICY IF EXISTS "Super admins full venue control" ON public.venues;
CREATE POLICY "Super admins full venue control" ON public.venues FOR ALL
TO authenticated
USING (public.is_super_admin());

-- Facilities Policies
DROP POLICY IF EXISTS "Public read active facilities" ON public.facilities;
CREATE POLICY "Public read active facilities" ON public.facilities FOR SELECT
USING (is_active = TRUE OR public.is_super_admin() OR venue_id = public.get_auth_venue_id());

DROP POLICY IF EXISTS "Venue admins manage own facilities" ON public.facilities;
CREATE POLICY "Venue admins manage own facilities" ON public.facilities FOR ALL
TO authenticated
USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

-- Pricing Rules Policies
DROP POLICY IF EXISTS "Public read pricing rules" ON public.pricing_rules;
CREATE POLICY "Public read pricing rules" ON public.pricing_rules FOR SELECT
USING (TRUE);

DROP POLICY IF EXISTS "Venue admins manage own pricing rules" ON public.pricing_rules;
CREATE POLICY "Venue admins manage own pricing rules" ON public.pricing_rules FOR ALL
TO authenticated
USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

-- Bookings (Read-only via RLS; modifications strictly via RPCs)
DROP POLICY IF EXISTS "Customers view own bookings" ON public.bookings;
CREATE POLICY "Customers view own bookings" ON public.bookings FOR SELECT
TO authenticated
USING (customer_id = auth.uid());

DROP POLICY IF EXISTS "Venue admins view own venue bookings" ON public.bookings;
CREATE POLICY "Venue admins view own venue bookings" ON public.bookings FOR SELECT
TO authenticated
USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

DROP POLICY IF EXISTS "Super admins full control on bookings" ON public.bookings;
CREATE POLICY "Super admins full control on bookings" ON public.bookings FOR ALL
TO authenticated
USING (public.is_super_admin());

-- Booking Payments
DROP POLICY IF EXISTS "Customers view own payment records" ON public.booking_payments;
CREATE POLICY "Customers view own payment records" ON public.booking_payments FOR SELECT
TO authenticated
USING (
    EXISTS (
        SELECT 1 FROM public.bookings b 
        WHERE b.id = booking_id AND b.customer_id = auth.uid()
    )
);

DROP POLICY IF EXISTS "Venue admins view own venue payment records" ON public.booking_payments;
CREATE POLICY "Venue admins view own venue payment records" ON public.booking_payments FOR SELECT
TO authenticated
USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

DROP POLICY IF EXISTS "Super admins full control on booking payments" ON public.booking_payments;
CREATE POLICY "Super admins full control on booking payments" ON public.booking_payments FOR ALL
TO authenticated
USING (public.is_super_admin());

-- Permanent Bookings
DROP POLICY IF EXISTS "Venue admins manage own permanent bookings" ON public.permanent_bookings;
CREATE POLICY "Venue admins manage own permanent bookings" ON public.permanent_bookings FOR ALL
TO authenticated
USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

-- Permanent Booking Releases
DROP POLICY IF EXISTS "Venue admins manage releases" ON public.permanent_booking_releases;
CREATE POLICY "Venue admins manage releases" ON public.permanent_booking_releases FOR ALL
TO authenticated
USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

-- Subscriptions & Payments
DROP POLICY IF EXISTS "Venue admins view own subscription" ON public.venue_subscriptions;
CREATE POLICY "Venue admins view own subscription" ON public.venue_subscriptions FOR SELECT
TO authenticated
USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

DROP POLICY IF EXISTS "Super admins manage subscriptions" ON public.venue_subscriptions;
CREATE POLICY "Super admins manage subscriptions" ON public.venue_subscriptions FOR ALL
TO authenticated
USING (public.is_super_admin());

DROP POLICY IF EXISTS "Venue admins view own subscription payments" ON public.subscription_payments;
CREATE POLICY "Venue admins view own subscription payments" ON public.subscription_payments FOR SELECT
TO authenticated
USING (venue_id = public.get_auth_venue_id() OR public.is_super_admin());

DROP POLICY IF EXISTS "Venue admins submit subscription payment slip" ON public.subscription_payments;
CREATE POLICY "Venue admins submit subscription payment slip" ON public.subscription_payments FOR INSERT
TO authenticated
WITH CHECK (venue_id = public.get_auth_venue_id() AND verification_status = 'pending_verification');

DROP POLICY IF EXISTS "Super admins manage all subscription payments" ON public.subscription_payments;
CREATE POLICY "Super admins manage all subscription payments" ON public.subscription_payments FOR ALL
TO authenticated
USING (public.is_super_admin());

-- Profiles
DROP POLICY IF EXISTS "Users read own profile" ON public.profiles;
CREATE POLICY "Users read own profile" ON public.profiles FOR SELECT
TO authenticated
USING (id = auth.uid() OR public.is_super_admin());

DROP POLICY IF EXISTS "Users update own non-privileged profile info" ON public.profiles;
CREATE POLICY "Users update own non-privileged profile info" ON public.profiles FOR UPDATE
TO authenticated
USING (id = auth.uid() OR public.is_super_admin());

DROP POLICY IF EXISTS "Super admins manage profiles" ON public.profiles;
CREATE POLICY "Super admins manage profiles" ON public.profiles FOR ALL
TO authenticated
USING (public.is_super_admin());

-- Audit Logs (Only Super Admins can view audit logs; writes only through security-definer helper)
DROP POLICY IF EXISTS "Super admins read audit logs" ON public.audit_logs;
CREATE POLICY "Super admins read audit logs" ON public.audit_logs FOR SELECT
TO authenticated
USING (public.is_super_admin());

-- Record migration version
INSERT INTO public.schema_migrations (version) 
VALUES ('20261120_000001_courtly_core_production_schema')
ON CONFLICT (version) DO NOTHING;



-- ----------------------------------------------------------------------------
-- SOURCE: COURTLY_SECURITY_FIX_MIGRATION.sql
-- ----------------------------------------------------------------------------
-- ============================================================================
-- COURTLY PLATFORM — CORRECTIVE SECURITY MIGRATION
-- Migration Identifier: 20261205_000002_courtly_security_definer_auth_fix
-- Target Database: Supabase / PostgreSQL 15+ (already running 20261120_000001)
-- Purpose: Remediate SECURITY DEFINER + current_user authorization bypass
--          in fn_protect_profile_roles() and 7 privileged RPCs.
-- ============================================================================


SET timezone = 'Asia/Colombo';

-- ----------------------------------------------------------------------------
-- 1. TRIGGER FIX: fn_protect_profile_roles() -> SECURITY INVOKER
-- ----------------------------------------------------------------------------
-- SECURITY INVOKER ensures current_user inside the trigger reflects the actual
-- invoking PostgreSQL role (e.g. 'authenticated', 'service_role', 'postgres')
-- rather than the function owner ('postgres'). It performs no direct table
-- queries and relies only on TG_OP, NEW/OLD, auth.role(), and is_super_admin()
-- (which is SECURITY DEFINER and granted to anon, authenticated).
ALTER FUNCTION public.fn_protect_profile_roles() SECURITY INVOKER;

-- ----------------------------------------------------------------------------
-- 2. PRIVILEGED RPCs: Remove current_user IN ('postgres', 'supabase_admin')
-- ----------------------------------------------------------------------------
-- Why current_user MUST NOT be used for authorization inside SECURITY DEFINER:
-- In PostgreSQL, entering a SECURITY DEFINER function switches current_user to
-- the function's owner (typically 'postgres'). Checking
-- `current_user IN ('postgres', 'supabase_admin')` inside a SECURITY DEFINER
-- function owned by 'postgres' therefore ALWAYS evaluates to TRUE, even when
-- invoked by an ordinary 'authenticated' customer via PostgREST.
-- Trusted server-side callers authenticate via auth.role() = 'service_role',
-- while interactive admins authenticate via auth.uid() -> public.profiles.

-- Function 7: Materialize Occurrences for a Permanent Booking (Safe Skip of Pre-occupied Slots)
CREATE OR REPLACE FUNCTION public.materialize_permanent_occurrences(
    p_permanent_booking_id UUID,
    p_horizon_days INTEGER DEFAULT 60
)
RETURNS INTEGER AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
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
        RAISE EXCEPTION 'Permanent booking series not found';
    END IF;

    IF v_pb.status != 'active' THEN
        RAISE EXCEPTION 'Cannot materialize occurrences for a % series.', v_pb.status;
    END IF;

    IF p_horizon_days < 7 OR p_horizon_days > 90 THEN
        RAISE EXCEPTION 'Materialization horizon must be between 7 and 90 days.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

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

    SELECT buffer_minutes INTO v_buffer_minutes 
    FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    v_target_date := GREATEST(v_today, v_pb.effective_from);
    v_end_date := LEAST(v_today + p_horizon_days, COALESCE(v_pb.effective_until, v_today + p_horizon_days));

    WHILE v_target_date <= v_end_date LOOP
        IF EXTRACT(DOW FROM v_target_date) = v_pb.day_of_week THEN
            IF NOT EXISTS (
                SELECT 1 FROM public.bookings
                WHERE permanent_booking_id = v_pb.id AND booking_date = v_target_date
            ) AND NOT EXISTS (
                SELECT 1 FROM public.permanent_booking_releases
                WHERE permanent_booking_id = v_pb.id AND release_date = v_target_date
            ) THEN
                v_start_ts := (v_target_date + v_pb.start_time) AT TIME ZONE 'Asia/Colombo';
                IF v_pb.end_time = '00:00:00'::TIME THEN
                    v_end_ts := ((v_target_date + INTERVAL '1 day') + '00:00:00'::TIME) AT TIME ZONE 'Asia/Colombo';
                ELSE
                    v_end_ts := (v_target_date + v_pb.end_time) AT TIME ZONE 'Asia/Colombo';
                END IF;
                IF COALESCE(v_buffer_minutes, 0) > 0 THEN
                    v_end_ts := v_end_ts + (v_buffer_minutes * INTERVAL '1 minute');
                END IF;
                v_slot_range := TSTZRANGE(v_start_ts, v_end_ts, '[)');

                -- Skip if a casual booking has already occupied this date/slot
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
                    EXCEPTION WHEN exclusion_violation THEN
                        -- Safely skip if a concurrent transaction claimed this slot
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

-- Function 8: Create Permanent Booking Series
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
    v_caller_role user_role;
    v_caller_venue UUID;
    v_calc_price NUMERIC;
    v_calc_rate NUMERIC;
    v_calc_hours NUMERIC;
    v_series_ref TEXT;
    v_random_suffix TEXT;
    v_pb public.permanent_bookings%ROWTYPE;
    v_test_date DATE;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_fac FROM public.facilities WHERE id = p_facility_id FOR UPDATE;
    IF v_fac.id IS NULL THEN
        RAISE EXCEPTION 'Facility not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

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

    IF NOT (p_sport = ANY(v_fac.sports)) THEN
        RAISE EXCEPTION 'Sport "%" is not offered at facility "%".', p_sport, v_fac.name;
    END IF;

    IF p_day_of_week NOT BETWEEN 0 AND 6 THEN
        RAISE EXCEPTION 'Day of week must be between 0 (Sunday) and 6 (Saturday).';
    END IF;

    IF p_effective_until IS NOT NULL AND p_effective_until < p_effective_from THEN
        RAISE EXCEPTION 'Effective end date cannot be earlier than start date.';
    END IF;

    v_test_date := p_effective_from + ((p_day_of_week - EXTRACT(DOW FROM p_effective_from)::int + 7) % 7);

    SELECT total_price, effective_hourly_rate, duration_hours
    INTO v_calc_price, v_calc_rate, v_calc_hours
    FROM public.calculate_booking_price(p_facility_id, v_test_date, p_start_time, p_end_time);

    v_random_suffix := LPAD(FLOOR(RANDOM() * 9000 + 1000)::TEXT, 4, '0');
    v_series_ref := 'PERM-' || v_random_suffix;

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
        REGEXP_REPLACE(p_customer_mobile, '\s+', '', 'g'),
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
        p_notes,
        auth.uid()
    ) RETURNING * INTO v_pb;

    PERFORM public.fn_record_audit_log('CREATE_PERMANENT_SERIES', 'permanent_bookings', v_pb.id, v_fac.venue_id, jsonb_build_object('series_ref', v_series_ref));

    PERFORM public.materialize_permanent_occurrences(v_pb.id, 60);

    RETURN to_jsonb(v_pb);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 9: Release Permanent Booking Occurrence
CREATE OR REPLACE FUNCTION public.release_permanent_booking_occurrence(
    p_permanent_booking_id UUID,
    p_release_date DATE,
    p_reason TEXT DEFAULT 'Released by admin for customer bookings'
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_today DATE;
    v_updated_rows INTEGER;
    v_release public.permanent_booking_releases%ROWTYPE;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_pb FROM public.permanent_bookings WHERE id = p_permanent_booking_id;
    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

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

    v_today := (NOW() AT TIME ZONE 'Asia/Colombo')::DATE;
    IF p_release_date < v_today THEN
        RAISE EXCEPTION 'Cannot release a past occurrence.';
    END IF;

    IF EXTRACT(DOW FROM p_release_date) != v_pb.day_of_week THEN
        RAISE EXCEPTION 'Release date does not match the recurring day of week for this series.';
    END IF;

    IF p_release_date < v_pb.effective_from OR (v_pb.effective_until IS NOT NULL AND p_release_date > v_pb.effective_until) THEN
        RAISE EXCEPTION 'Release date is outside the active effective range of this permanent series.';
    END IF;

    PERFORM id FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    UPDATE public.bookings
    SET status = 'released',
        updated_at = NOW()
    WHERE permanent_booking_id = v_pb.id
      AND booking_date = p_release_date
      AND status = 'confirmed';
    
    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows = 0 THEN
        RAISE EXCEPTION 'No confirmed occurrence found on % to release (may already be released or unmaterialized).', p_release_date;
    END IF;

    INSERT INTO public.permanent_booking_releases (
        permanent_booking_id,
        venue_id,
        release_date,
        reason,
        released_by
    ) VALUES (
        v_pb.id,
        v_pb.venue_id,
        p_release_date,
        p_reason,
        auth.uid()
    )
    ON CONFLICT (permanent_booking_id, release_date) DO UPDATE
    SET reason = EXCLUDED.reason, created_at = NOW()
    RETURNING * INTO v_release;

    PERFORM public.fn_record_audit_log('RELEASE_PERMANENT_OCCURRENCE', 'permanent_booking_releases', v_release.id, v_pb.venue_id, jsonb_build_object('release_date', p_release_date));

    RETURN to_jsonb(v_release);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 10: Un-Release (Reclaim) Permanent Occurrence
CREATE OR REPLACE FUNCTION public.unrelease_permanent_booking_occurrence(
    p_permanent_booking_id UUID,
    p_release_date DATE
)
RETURNS JSONB AS $$
DECLARE
    v_pb public.permanent_bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_updated_rows INTEGER;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_pb FROM public.permanent_bookings WHERE id = p_permanent_booking_id;
    IF v_pb.id IS NULL THEN
        RAISE EXCEPTION 'Permanent booking series not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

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

    IF p_release_date < (NOW() AT TIME ZONE 'Asia/Colombo')::DATE THEN
        RAISE EXCEPTION 'Cannot reclaim a past occurrence.';
    END IF;

    PERFORM id FROM public.facilities WHERE id = v_pb.facility_id FOR UPDATE;

    BEGIN
        -- Re-activate booking row (Physical GiST exclusion constraint blocks this if a replacement booking took the slot)
        UPDATE public.bookings
        SET status = 'confirmed',
            updated_at = NOW()
        WHERE permanent_booking_id = p_permanent_booking_id
          AND booking_date = p_release_date
          AND status = 'released';
    EXCEPTION WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Cannot reclaim this slot: An active customer booking has already claimed this released slot.';
    END;

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows = 0 THEN
        RAISE EXCEPTION 'No released occurrence found on % to reclaim.', p_release_date;
    END IF;

    DELETE FROM public.permanent_booking_releases
    WHERE permanent_booking_id = p_permanent_booking_id AND release_date = p_release_date;

    PERFORM public.fn_record_audit_log('RECLAIM_PERMANENT_OCCURRENCE', 'permanent_bookings', p_permanent_booking_id, v_pb.venue_id, jsonb_build_object('date', p_release_date));

    RETURN jsonb_build_object('success', TRUE, 'message', 'Permanent occurrence reclaimed successfully.');
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 11: Cancel Booking (Unified Authorization for Customers and Admins)
CREATE OR REPLACE FUNCTION public.cancel_booking(
    p_booking_id UUID,
    p_reason TEXT DEFAULT 'Cancelled by user'
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_id UUID;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_now TIMESTAMPTZ;
    v_booking_start TIMESTAMPTZ;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id FOR UPDATE;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    IF v_b.status = 'cancelled' THEN
        RETURN to_jsonb(v_b);
    END IF;

    IF v_b.status IN ('completed', 'released') THEN
        RAISE EXCEPTION 'Cannot cancel a booking that is %.', v_b.status;
    END IF;

    v_caller_id := auth.uid();
    IF v_caller_id IS NOT NULL THEN
        SELECT role, venue_id INTO v_caller_role, v_caller_venue 
        FROM public.profiles WHERE id = v_caller_id;
    END IF;

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_id IS NOT NULL AND v_b.customer_id IS NOT NULL AND v_b.customer_id = v_caller_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access Denied: You do not have permission to cancel this booking.';
    END IF;

    v_now := NOW() AT TIME ZONE 'Asia/Colombo';
    v_booking_start := (v_b.booking_date + v_b.start_time) AT TIME ZONE 'Asia/Colombo';

    IF v_caller_role = 'customer' AND v_booking_start <= v_now THEN
        RAISE EXCEPTION 'Cannot cancel a booking that has already started or elapsed.';
    END IF;

    UPDATE public.bookings
    SET status = 'cancelled',
        cancellation_reason = p_reason,
        cancelled_at = NOW(),
        cancelled_by = v_caller_id,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('CANCEL_BOOKING', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('reason', p_reason));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 12: Controlled Status Transitions & Audit (Admin Portal)
CREATE OR REPLACE FUNCTION public.admin_update_booking_status(
    p_booking_id UUID,
    p_new_status booking_status,
    p_cancellation_reason TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Cannot update booking of another venue.';
    END IF;

    IF v_b.status = 'confirmed' AND p_new_status NOT IN ('completed', 'cancelled', 'no-show') THEN
        RAISE EXCEPTION 'Invalid status transition from confirmed to %.', p_new_status;
    END IF;
    IF v_b.status IN ('completed', 'cancelled', 'no-show', 'released') THEN
        RAISE EXCEPTION 'Cannot change status of a % booking.', v_b.status;
    END IF;

    UPDATE public.bookings
    SET status = p_new_status,
        cancellation_reason = CASE WHEN p_new_status = 'cancelled' THEN p_cancellation_reason ELSE cancellation_reason END,
        cancelled_at = CASE WHEN p_new_status = 'cancelled' THEN NOW() ELSE cancelled_at END,
        cancelled_by = CASE WHEN p_new_status = 'cancelled' THEN auth.uid() ELSE cancelled_by END,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('UPDATE_BOOKING_STATUS', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('new_status', p_new_status));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 13: Controlled Payment Collection at Venue
CREATE OR REPLACE FUNCTION public.admin_collect_booking_payment(
    p_booking_id UUID,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    SELECT role, venue_id INTO v_caller_role, v_caller_venue FROM public.profiles WHERE id = auth.uid();

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Tenant Violation: Cannot collect payment for another venue.';
    END IF;

    IF v_b.status = 'cancelled' THEN
        RAISE EXCEPTION 'Cannot collect payment for a cancelled booking.';
    END IF;

    IF v_b.payment_status = 'collected_at_venue' THEN
        RETURN to_jsonb(v_b); -- Idempotent return
    END IF;

    UPDATE public.bookings
    SET payment_status = 'collected_at_venue',
        payment_collected_at = NOW(),
        notes = CASE WHEN p_notes IS NOT NULL THEN COALESCE(notes, '') || ' | ' || p_notes ELSE notes END,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('COLLECT_VENUE_PAYMENT', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('amount', v_b.total_price));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- ----------------------------------------------------------------------------
-- 3. SERVICE ROLE EXECUTE GRANTS (Preserves REVOKE ALL FROM PUBLIC & authenticated grants)
-- ----------------------------------------------------------------------------
GRANT EXECUTE ON FUNCTION public.materialize_permanent_occurrences(UUID, INTEGER) TO service_role;
GRANT EXECUTE ON FUNCTION public.create_permanent_booking_series(UUID, TEXT, TEXT, TEXT, INTEGER, TIME, TIME, DATE, DATE, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.release_permanent_booking_occurrence(UUID, DATE, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.unrelease_permanent_booking_occurrence(UUID, DATE) TO service_role;
GRANT EXECUTE ON FUNCTION public.cancel_booking(UUID, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.admin_update_booking_status(UUID, booking_status, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.admin_collect_booking_payment(UUID, TEXT) TO service_role;

-- Record corrective migration version
INSERT INTO public.schema_migrations (version)
VALUES ('20261205_000002_courtly_security_definer_auth_fix')
ON CONFLICT (version) DO NOTHING;




-- ----------------------------------------------------------------------------
-- SOURCE: COURTLY_BOOKING_VOLATILITY_FIX_MIGRATION.sql
-- ----------------------------------------------------------------------------
-- ============================================================================
-- COURTLY PLATFORM — BOOKING VALIDATION VOLATILITY FIX MIGRATION
-- Migration Identifier: 20261205_000003_courtly_booking_volatility_fix
-- Target Database: Supabase / PostgreSQL 15+ (already running 20261120_000001
--                  and 20261205_000002)
-- Purpose: Change public.fn_validate_and_prepare_booking() from STABLE to
--          VOLATILE because it acquires a row lock via SELECT ... FOR UPDATE.
-- ============================================================================


ALTER FUNCTION public.fn_validate_and_prepare_booking(
    UUID,
    TEXT,
    TEXT,
    TEXT,
    DATE,
    TIME,
    TIME,
    NUMERIC
) VOLATILE;

INSERT INTO public.schema_migrations (version)
VALUES ('20261205_000003_courtly_booking_volatility_fix')
ON CONFLICT (version) DO NOTHING;




-- ----------------------------------------------------------------------------
-- SOURCE: COURTLY_GUEST_BOOKING_RECORD_FIX_MIGRATION.sql
-- ----------------------------------------------------------------------------
-- ============================================================================
-- COURTLY PLATFORM — NESTED RECORD COMPOSITE FIELD FIX MIGRATION
-- Migration Identifier: 20261205_000004_courtly_booking_record_fix
-- Target Database: Supabase / PostgreSQL 15+ (already running 20261120_000001
--                  through 20261205_000003)
-- Purpose: Replace invalid 3-part identifier v_val.o_ven.id with
--          parenthesized composite field access (v_val.o_ven).id in
--          create_guest_booking() and create_admin_booking().
-- ============================================================================


-- Function 5: Secure Guest Booking Creation
CREATE OR REPLACE FUNCTION public.create_guest_booking(
    p_facility_id UUID,
    p_verification_token UUID,
    p_customer_name TEXT,
    p_customer_mobile TEXT,
    p_sport TEXT,
    p_booking_date DATE,
    p_start_time TIME,
    p_end_time TIME,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_verified_phone TEXT;
    v_val RECORD;
    v_ref TEXT;
    v_random_suffix TEXT;
    v_new_booking public.bookings%ROWTYPE;
BEGIN
    -- ATOMIC SINGLE-USE TOKEN CONSUMPTION
    UPDATE public.guest_otp_sessions
    SET is_used = TRUE,
        updated_at = NOW()
    WHERE verification_token = p_verification_token
      AND is_verified = TRUE
      AND is_used = FALSE
      AND expires_at > NOW()
    RETURNING phone INTO v_verified_phone;

    IF v_verified_phone IS NULL THEN
        RAISE EXCEPTION 'Invalid, expired, or already consumed OTP verification token.';
    END IF;

    -- Parity Validation
    SELECT * INTO v_val FROM public.fn_validate_and_prepare_booking(
        p_facility_id, p_customer_name, p_customer_mobile, p_sport,
        p_booking_date, p_start_time, p_end_time, NULL
    );

    IF v_val.o_clean_phone != v_verified_phone THEN
        RAISE EXCEPTION 'Customer phone number (%) does not match the verified OTP session phone (%).',
            v_val.o_clean_phone, v_verified_phone;
    END IF;

    -- Reference Generation
    LOOP
        v_random_suffix := LPAD(FLOOR(RANDOM() * 90000 + 10000)::TEXT, 5, '0');
        v_ref := 'CRTL-' || v_random_suffix;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.bookings WHERE booking_ref = v_ref);
    END LOOP;

    INSERT INTO public.bookings (
        booking_ref,
        venue_id,
        facility_id,
        reservation_type,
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
        notes,
        booking_source,
        is_otp_verified,
        customer_id
    ) VALUES (
        v_ref,
        (v_val.o_ven).id,
        p_facility_id,
        'casual',
        TRIM(p_customer_name),
        v_val.o_clean_phone,
        p_sport,
        p_booking_date,
        p_start_time,
        p_end_time,
        v_val.o_calc_hours,
        v_val.o_calc_rate,
        v_val.o_final_price,
        'confirmed',
        'pending_at_venue',
        p_notes,
        'customer_web',
        TRUE,
        auth.uid()
    ) RETURNING * INTO v_new_booking;

    PERFORM public.fn_record_audit_log('CREATE_GUEST_BOOKING', 'bookings', v_new_booking.id, (v_val.o_ven).id, jsonb_build_object('booking_ref', v_ref));

    RETURN to_jsonb(v_new_booking);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- Function 6: Secure Admin Booking Creation (Bypasses OTP, Enforces Business Rules & Tenant Boundary)
CREATE OR REPLACE FUNCTION public.create_admin_booking(
    p_facility_id UUID,
    p_customer_name TEXT,
    p_customer_mobile TEXT,
    p_sport TEXT,
    p_booking_date DATE,
    p_start_time TIME,
    p_end_time TIME,
    p_booking_source TEXT DEFAULT 'venue_admin_walkin',
    p_custom_price NUMERIC DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_caller_role user_role;
    v_caller_venue UUID;
    v_val RECORD;
    v_ref TEXT;
    v_random_suffix TEXT;
    v_new_booking public.bookings%ROWTYPE;
BEGIN
    SELECT role, venue_id INTO v_caller_role, v_caller_venue
    FROM public.profiles WHERE id = auth.uid();

    IF v_caller_role IS NULL OR v_caller_role NOT IN ('venue_admin', 'super_admin') THEN
        RAISE EXCEPTION 'Access Denied: Only venue administrators or super admins can create admin bookings.';
    END IF;

    -- Parity Validation
    SELECT * INTO v_val FROM public.fn_validate_and_prepare_booking(
        p_facility_id, p_customer_name, p_customer_mobile, p_sport,
        p_booking_date, p_start_time, p_end_time, p_custom_price
    );

    IF v_caller_role = 'venue_admin' AND (v_caller_venue IS NULL OR v_caller_venue != (v_val.o_ven).id) THEN
        RAISE EXCEPTION 'Tenant Violation: Venue Admins can only create reservations within their own venue.';
    END IF;

    IF p_booking_source NOT IN ('venue_admin_walkin', 'venue_admin_phone') THEN
        p_booking_source := 'venue_admin_walkin';
    END IF;

    LOOP
        v_random_suffix := LPAD(FLOOR(RANDOM() * 90000 + 10000)::TEXT, 5, '0');
        v_ref := 'CRTL-' || v_random_suffix;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.bookings WHERE booking_ref = v_ref);
    END LOOP;

    INSERT INTO public.bookings (
        booking_ref,
        venue_id,
        facility_id,
        reservation_type,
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
        notes,
        booking_source,
        is_otp_verified,
        booked_by_profile_id
    ) VALUES (
        v_ref,
        (v_val.o_ven).id,
        p_facility_id,
        'casual',
        TRIM(p_customer_name),
        v_val.o_clean_phone,
        p_sport,
        p_booking_date,
        p_start_time,
        p_end_time,
        v_val.o_calc_hours,
        v_val.o_calc_rate,
        v_val.o_final_price,
        'confirmed',
        'pending_at_venue',
        p_notes,
        p_booking_source,
        FALSE,
        auth.uid()
    ) RETURNING * INTO v_new_booking;

    PERFORM public.fn_record_audit_log('CREATE_ADMIN_BOOKING', 'bookings', v_new_booking.id, (v_val.o_ven).id, jsonb_build_object('booking_ref', v_ref, 'booking_source', p_booking_source));

    RETURN to_jsonb(v_new_booking);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

INSERT INTO public.schema_migrations (version)
VALUES ('20261205_000004_courtly_booking_record_fix')
ON CONFLICT (version) DO NOTHING;




-- ----------------------------------------------------------------------------
-- SOURCE: COURTLY_TRIGGER_SECURITY_FIX_MIGRATION.sql
-- ----------------------------------------------------------------------------

ALTER FUNCTION public.fn_cascade_facility_buffer_change() SECURITY DEFINER;
ALTER FUNCTION public.fn_handle_new_auth_user() SECURITY DEFINER;

INSERT INTO public.schema_migrations (version)
VALUES ('20261205_000005_courtly_trigger_security_definer_fix')
ON CONFLICT (version) DO NOTHING;




-- ----------------------------------------------------------------------------
-- SOURCE: COURTLY_OTP_SMS_BRIDGE_MIGRATION.sql
-- ----------------------------------------------------------------------------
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



-- ----------------------------------------------------------------------------
-- SOURCE: supabase/migrations/20261206123115_harden_cancel_booking_no_show.sql
-- ----------------------------------------------------------------------------
-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Harden public.cancel_booking against no-show
-- ============================================================================
-- Rejects cancellation of 'no-show' bookings alongside 'completed' and
-- 'released', while preserving 'confirmed' cancellation, 'cancelled'
-- idempotency, row locking (FOR UPDATE), tenant isolation, audit logging,
-- SECURITY DEFINER / search_path, and existing EXECUTE grants.
-- ============================================================================


CREATE OR REPLACE FUNCTION public.cancel_booking(
    p_booking_id UUID,
    p_reason TEXT DEFAULT 'Cancelled by user'
)
RETURNS JSONB AS $$
DECLARE
    v_b public.bookings%ROWTYPE;
    v_caller_id UUID;
    v_caller_role user_role;
    v_caller_venue UUID;
    v_now TIMESTAMPTZ;
    v_booking_start TIMESTAMPTZ;
    v_is_authorized BOOLEAN := FALSE;
BEGIN
    SELECT * INTO v_b FROM public.bookings WHERE id = p_booking_id FOR UPDATE;
    IF v_b.id IS NULL THEN
        RAISE EXCEPTION 'Booking not found.';
    END IF;

    v_caller_id := auth.uid();
    IF v_caller_id IS NOT NULL THEN
        SELECT role, venue_id INTO v_caller_role, v_caller_venue 
        FROM public.profiles WHERE id = v_caller_id;
    END IF;

    -- Do not check current_user here: inside SECURITY DEFINER, current_user is the function owner ('postgres').
    IF auth.role() = 'service_role' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'super_admin' THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_role = 'venue_admin' AND v_caller_venue IS NOT NULL AND v_caller_venue = v_b.venue_id THEN
        v_is_authorized := TRUE;
    ELSIF v_caller_id IS NOT NULL AND v_b.customer_id IS NOT NULL AND v_b.customer_id = v_caller_id THEN
        v_is_authorized := TRUE;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access Denied: You do not have permission to cancel this booking.';
    END IF;

    IF v_b.status = 'cancelled' THEN
        RETURN to_jsonb(v_b);
    END IF;

    IF v_b.status IN ('completed', 'no-show', 'released') THEN
        RAISE EXCEPTION 'Cannot cancel a booking that is %.', v_b.status;
    END IF;

    v_now := NOW() AT TIME ZONE 'Asia/Colombo';
    v_booking_start := (v_b.booking_date + v_b.start_time) AT TIME ZONE 'Asia/Colombo';

    IF v_caller_role = 'customer' AND v_booking_start <= v_now THEN
        RAISE EXCEPTION 'Cannot cancel a booking that has already started or elapsed.';
    END IF;

    UPDATE public.bookings
    SET status = 'cancelled',
        cancellation_reason = p_reason,
        cancelled_at = NOW(),
        cancelled_by = v_caller_id,
        updated_at = NOW()
    WHERE id = p_booking_id
    RETURNING * INTO v_b;

    PERFORM public.fn_record_audit_log('CANCEL_BOOKING', 'bookings', p_booking_id, v_b.venue_id, jsonb_build_object('reason', p_reason));

    RETURN to_jsonb(v_b);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.cancel_booking(UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cancel_booking(UUID, TEXT) TO authenticated, service_role;

INSERT INTO public.schema_migrations (version)
VALUES ('20261206123115_harden_cancel_booking_no_show')
ON CONFLICT (version) DO NOTHING;




-- ----------------------------------------------------------------------------
-- SOURCE: supabase/migrations/20261206135604_harden_calculate_booking_price_no_fallback.sql
-- ----------------------------------------------------------------------------
-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Enforce Explicit Pricing Rules in DB
-- ============================================================================
-- Removes the silent fallback to venues.starting_price_per_hour / 2000.00 in
-- public.calculate_booking_price(UUID, DATE, TIME, TIME) so any booking or
-- price quote for an unconfigured facility or uncovered time window raises
-- an exception at the database layer.
-- ============================================================================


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




-- ----------------------------------------------------------------------------
-- SOURCE: supabase/migrations/20261206144216_guard_venue_operating_hours_update.sql
-- ----------------------------------------------------------------------------
-- ============================================================================
-- COURTLY ADDITIVE MIGRATION: Guard Venue Operating Hours Updates
-- ============================================================================
-- Prevents venue operating-hour updates (opening_time / closing_time) from
-- invalidating existing future confirmed bookings or active recurring series,
-- while serializing against concurrent booking creation by locking the
-- venue's facility rows FOR UPDATE.
-- ============================================================================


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




-- ============================================================================
-- STAGING-ONLY SYNTHETIC TEST FIXTURES (DO NOT RUN IN PRODUCTION)
-- ============================================================================
-- Minimal fictional venues, facilities, and pricing rules for testing:
--   - recurring booking creation & materialization
--   - normal booking conflicts & slot availability
--   - release/unrelease handling & buffer protection (including 00:00 boundary)
-- Contains ZERO real customer, booking, or personal data.
-- ============================================================================

DO $$
DECLARE
    v_venue1_id UUID;
    v_fac1_id UUID;
    v_venue2_id UUID;
    v_fac2_id UUID;
BEGIN
    -- 1. Staging Venue 1 (06:00 - 23:00, 30-min buffer court)
    SELECT id INTO v_venue1_id FROM public.venues WHERE slug = 'courtly-staging-arena';
    IF v_venue1_id IS NULL THEN
        INSERT INTO public.venues (
            name, slug, district, city, address, phone, email, description,
            sports_offered, opening_time, closing_time, opening_hours, opening_days,
            amenities, starting_price_per_hour, is_active
        ) VALUES (
            'Courtly Staging Arena',
            'courtly-staging-arena',
            'Kandy',
            'Kandy',
            'Staging Fixture Address 1 (Synthetic)',
            '+94000000001',
            'staging-arena@example.invalid',
            'STAGING-ONLY synthetic venue for recurring booking and buffer verification.',
            ARRAY['Futsal']::TEXT[],
            '06:00:00'::TIME,
            '23:00:00'::TIME,
            '06:00 AM - 11:00 PM',
            'Monday to Sunday',
            ARRAY['Staging Fixture']::TEXT[],
            3000.00,
            TRUE
        ) RETURNING id INTO v_venue1_id;
    END IF;

    SELECT id INTO v_fac1_id FROM public.facilities
    WHERE venue_id = v_venue1_id AND name = 'Staging Futsal Court A';
    IF v_fac1_id IS NULL THEN
        INSERT INTO public.facilities (
            venue_id, name, sports, slot_duration_minutes, buffer_minutes,
            surface_type, features, is_active
        ) VALUES (
            v_venue1_id,
            'Staging Futsal Court A',
            ARRAY['Futsal']::TEXT[],
            60,
            30,
            'Synthetic Turf',
            ARRAY['Staging Fixture']::TEXT[],
            TRUE
        ) RETURNING id INTO v_fac1_id;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.pricing_rules WHERE facility_id = v_fac1_id) THEN
        INSERT INTO public.pricing_rules (
            venue_id, facility_id, day_type, start_time, end_time, start_minutes, end_minutes, price_per_hour
        ) VALUES (
            v_venue1_id, v_fac1_id, 'all', '06:00:00'::TIME, '23:00:00'::TIME, 360, 1380, 3000.00
        );
    END IF;

    -- 2. Staging Venue 2 (00:00 - 00:00 full-day schedule for midnight buffer boundary tests)
    SELECT id INTO v_venue2_id FROM public.venues WHERE slug = 'courtly-staging-24h';
    IF v_venue2_id IS NULL THEN
        INSERT INTO public.venues (
            name, slug, district, city, address, phone, email, description,
            sports_offered, opening_time, closing_time, opening_hours, opening_days,
            amenities, starting_price_per_hour, is_active
        ) VALUES (
            'Courtly Staging 24h Arena',
            'courtly-staging-24h',
            'Colombo',
            'Colombo',
            'Staging Fixture Address 2 (Synthetic)',
            '+94000000002',
            'staging-24h@example.invalid',
            'STAGING-ONLY synthetic 00:00-00:00 venue for midnight boundary buffer verification.',
            ARRAY['Badminton']::TEXT[],
            '00:00:00'::TIME,
            '00:00:00'::TIME,
            '12:00 AM - 12:00 AM',
            'Monday to Sunday',
            ARRAY['Staging Fixture']::TEXT[],
            2500.00,
            TRUE
        ) RETURNING id INTO v_venue2_id;
    END IF;

    SELECT id INTO v_fac2_id FROM public.facilities
    WHERE venue_id = v_venue2_id AND name = 'Staging Midnight Court';
    IF v_fac2_id IS NULL THEN
        INSERT INTO public.facilities (
            venue_id, name, sports, slot_duration_minutes, buffer_minutes,
            surface_type, features, is_active
        ) VALUES (
            v_venue2_id,
            'Staging Midnight Court',
            ARRAY['Badminton']::TEXT[],
            60,
            30,
            'Wooden Court',
            ARRAY['Staging Fixture']::TEXT[],
            TRUE
        ) RETURNING id INTO v_fac2_id;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.pricing_rules WHERE facility_id = v_fac2_id) THEN
        INSERT INTO public.pricing_rules (
            venue_id, facility_id, day_type, start_time, end_time, start_minutes, end_minutes, price_per_hour
        ) VALUES (
            v_venue2_id, v_fac2_id, 'all', '00:00:00'::TIME, '00:00:00'::TIME, 0, 1440, 2500.00
        );
    END IF;
END $$;

COMMIT;
