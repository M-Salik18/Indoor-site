-- ============================================================================
-- COURTLY PLATFORM — BOOKING VALIDATION VOLATILITY FIX MIGRATION
-- Migration Identifier: 20261205_000003_courtly_booking_volatility_fix
-- Target Database: Supabase / PostgreSQL 15+ (already running 20261120_000001
--                  and 20261205_000002)
-- Purpose: Change public.fn_validate_and_prepare_booking() from STABLE to
--          VOLATILE because it acquires a row lock via SELECT ... FOR UPDATE.
-- ============================================================================

BEGIN;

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

COMMIT;

