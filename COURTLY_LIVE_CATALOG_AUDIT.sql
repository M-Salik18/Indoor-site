-- ============================================================================
-- COURTLY PLATFORM — COMPLETE READ-ONLY LIVE SUPABASE CATALOG AUDIT
-- Mode: STRICTLY READ-ONLY (SELECT statements only; zero mutations)
-- Target: Supabase SQL Editor (PostgreSQL 15+)
-- Expected Baseline:
--   - 20261120_000001_courtly_core_production_schema
--   - 20261205_000002_courtly_security_definer_auth_fix
--   - 20261205_000003_courtly_booking_volatility_fix
--   - 20261205_000004_courtly_booking_record_fix
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. EXTENSIONS & SCHEMAS (Expected: uuid-ossp, btree_gist, pgcrypto)
-- ----------------------------------------------------------------------------
SELECT
    e.extname AS extension_name,
    n.nspname AS installed_schema,
    e.extversion AS version
FROM pg_extension e
JOIN pg_namespace n ON n.oid = e.extnamespace
WHERE e.extname IN ('uuid-ossp', 'btree_gist', 'pgcrypto')
ORDER BY e.extname;

-- ----------------------------------------------------------------------------
-- 2. SCHEMA MIGRATIONS (Expected: 4 versions)
-- ----------------------------------------------------------------------------
SELECT
    version,
    applied_at
FROM public.schema_migrations
ORDER BY applied_at, version;

-- ----------------------------------------------------------------------------
-- 3. PUBLIC TABLES & RLS STATUS (Expected: 13 tables, 12 with RLS enabled)
-- ----------------------------------------------------------------------------
SELECT
    t.tablename AS table_name,
    c.relrowsecurity AS rls_enabled,
    c.relforcerowsecurity AS rls_forced,
    pg_get_userbyid(c.relowner) AS owner
FROM pg_tables t
JOIN pg_namespace n ON n.nspname = t.schemaname
JOIN pg_class c ON c.relname = t.tablename AND c.relnamespace = n.oid
WHERE t.schemaname = 'public'
ORDER BY t.tablename;

-- ----------------------------------------------------------------------------
-- 4. ROW LEVEL SECURITY POLICIES (Expected: 24 policies)
-- ----------------------------------------------------------------------------
SELECT
    tablename AS table_name,
    policyname AS policy_name,
    cmd AS command,
    roles,
    permissive,
    qual AS using_expression,
    with_check AS with_check_expression
FROM pg_policies
WHERE schemaname = 'public'
ORDER BY tablename, policyname;

-- ----------------------------------------------------------------------------
-- 5. ALL PUBLIC FUNCTIONS & RPCs (Expected: 29 functions)
--    Includes exact args, return type, security mode, volatility, owner,
--    search_path, and EXECUTE privileges for PUBLIC, anon, authenticated, service_role.
-- ----------------------------------------------------------------------------
SELECT
    p.proname AS function_name,
    pg_get_function_identity_arguments(p.oid) AS identity_args,
    pg_get_function_result(p.oid) AS return_type,
    CASE WHEN p.prosecdef THEN 'SECURITY DEFINER' ELSE 'SECURITY INVOKER' END AS security_mode,
    CASE p.provolatile
        WHEN 'i' THEN 'IMMUTABLE'
        WHEN 's' THEN 'STABLE'
        WHEN 'v' THEN 'VOLATILE'
    END AS volatility,
    pg_get_userbyid(p.proowner) AS owner,
    p.proconfig AS config_settings,
    CASE
        WHEN p.proacl IS NULL THEN TRUE -- PostgreSQL default grants EXECUTE to PUBLIC
        ELSE EXISTS (
            SELECT 1 FROM aclexplode(p.proacl) a
            WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE'
        )
    END AS exec_public,
    has_function_privilege('anon', p.oid, 'EXECUTE') AS exec_anon,
    has_function_privilege('authenticated', p.oid, 'EXECUTE') AS exec_authenticated,
    has_function_privilege('service_role', p.oid, 'EXECUTE') AS exec_service_role
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.prokind = 'f'
ORDER BY p.proname, identity_args;

-- ----------------------------------------------------------------------------
-- 6. FOCUSED AUDIT: CRITICAL SECURITY & CORRECTIVE-MIGRATION FUNCTIONS
-- ----------------------------------------------------------------------------
SELECT
    p.proname AS function_name,
    pg_get_function_identity_arguments(p.oid) AS identity_args,
    CASE WHEN p.prosecdef THEN 'SECURITY DEFINER' ELSE 'SECURITY INVOKER' END AS security_mode,
    CASE p.provolatile WHEN 'i' THEN 'IMMUTABLE' WHEN 's' THEN 'STABLE' ELSE 'VOLATILE' END AS volatility,
    p.proconfig AS config_settings,
    CASE
        WHEN p.proacl IS NULL THEN TRUE
        ELSE EXISTS (
            SELECT 1 FROM aclexplode(p.proacl) a
            WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE'
        )
    END AS exec_public,
    has_function_privilege('anon', p.oid, 'EXECUTE') AS exec_anon,
    has_function_privilege('authenticated', p.oid, 'EXECUTE') AS exec_authenticated,
    has_function_privilege('service_role', p.oid, 'EXECUTE') AS exec_service_role,
    -- Strip SQL comments before checking for current_user; manual source review still recommended for edge cases
    (
        regexp_replace(
            regexp_replace(p.prosrc, '--[^\r\n]*', '', 'g'),
            '/\*[\s\S]*?\*/', '', 'g'
        ) ~* '\mcurrent_user\M'
    ) AS code_uses_current_user,
    (
        regexp_replace(
            regexp_replace(p.prosrc, '--[^\r\n]*', '', 'g'),
            '/\*[\s\S]*?\*/', '', 'g'
        ) ~* 'v_val\.o_ven\.id'
    ) AS has_unparenthesized_o_ven_id
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'fn_protect_profile_roles',
    'fn_cascade_facility_buffer_change',
    'fn_handle_new_auth_user',
    'fn_validate_and_prepare_booking',
    'create_guest_booking',
    'create_admin_booking',
    'request_guest_booking_otp',
    'verify_guest_booking_otp',
    'bootstrap_first_super_admin',
    'superadmin_record_subscription_payment',
    'materialize_permanent_occurrences',
    'create_permanent_booking_series',
    'release_permanent_booking_occurrence',
    'unrelease_permanent_booking_occurrence',
    'cancel_booking',
    'admin_update_booking_status',
    'admin_collect_booking_payment'
  )
ORDER BY p.proname;

-- ----------------------------------------------------------------------------
-- 7. TRIGGERS (public.* AND auth.users)
-- ----------------------------------------------------------------------------
SELECT
    n.nspname AS table_schema,
    c.relname AS table_name,
    t.tgname AS trigger_name,
    CASE
        WHEN (t.tgtype & 2) = 2 THEN 'BEFORE'
        WHEN (t.tgtype & 64) = 64 THEN 'INSTEAD OF'
        ELSE 'AFTER'
    END AS timing,
    CONCAT_WS(', ',
        CASE WHEN (t.tgtype & 4) = 4 THEN 'INSERT' END,
        CASE WHEN (t.tgtype & 8) = 8 THEN 'DELETE' END,
        CASE WHEN (t.tgtype & 16) = 16 THEN 'UPDATE' END
    ) AS events,
    t.tgenabled AS enabled_state,
    pn.nspname || '.' || p.proname AS trigger_function
FROM pg_trigger t
JOIN pg_class c ON c.oid = t.tgrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN pg_proc p ON p.oid = t.tgfoid
JOIN pg_namespace pn ON pn.oid = p.pronamespace
WHERE NOT t.tgisinternal
  AND (
    n.nspname = 'public'
    OR (n.nspname = 'auth' AND c.relname = 'users')
  )
ORDER BY n.nspname, c.relname, t.tgname;

-- ----------------------------------------------------------------------------
-- 8. CONSTRAINTS (PK, UNIQUE, FK, CHECK, AND 3 GiST EXCLUSION CONSTRAINTS)
-- ----------------------------------------------------------------------------
SELECT
    c.relname AS table_name,
    con.conname AS constraint_name,
    CASE con.contype
        WHEN 'p' THEN 'PRIMARY KEY'
        WHEN 'u' THEN 'UNIQUE'
        WHEN 'f' THEN 'FOREIGN KEY'
        WHEN 'c' THEN 'CHECK'
        WHEN 'x' THEN 'EXCLUDE (GiST)'
        ELSE con.contype::text
    END AS constraint_type,
    con.convalidated AS is_validated,
    pg_get_constraintdef(con.oid, true) AS definition
FROM pg_constraint con
JOIN pg_class c ON c.oid = con.conrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
ORDER BY c.relname, con.contype, con.conname;

-- ----------------------------------------------------------------------------
-- 9. INDEXES ON PUBLIC TABLES
-- ----------------------------------------------------------------------------
SELECT
    tablename AS table_name,
    indexname AS index_name,
    indexdef AS index_definition
FROM pg_indexes
WHERE schemaname = 'public'
ORDER BY tablename, indexname;

-- ----------------------------------------------------------------------------
-- 10. AUTOMATED DISCREPANCY & ANOMALY CHECKS (0 rows = clean)
-- ----------------------------------------------------------------------------

-- 10a. Missing or Unexpected Public Tables (0 rows expected)
WITH expected_tables(table_name) AS (
    VALUES
        ('audit_logs'), ('booking_payments'), ('bookings'), ('facilities'),
        ('guest_otp_sessions'), ('permanent_booking_releases'), ('permanent_bookings'),
        ('pricing_rules'), ('profiles'), ('schema_migrations'),
        ('subscription_payments'), ('venue_subscriptions'), ('venues')
),
actual_tables AS (
    SELECT tablename AS table_name FROM pg_tables WHERE schemaname = 'public'
)
SELECT 'MISSING_TABLE' AS issue_type, e.table_name
FROM expected_tables e LEFT JOIN actual_tables a ON a.table_name = e.table_name
WHERE a.table_name IS NULL
UNION ALL
SELECT 'UNEXPECTED_TABLE' AS issue_type, a.table_name
FROM actual_tables a LEFT JOIN expected_tables e ON e.table_name = a.table_name
WHERE e.table_name IS NULL;

-- 10b. Missing Core Tables Without RLS Enabled (0 rows expected)
SELECT
    'RLS_DISABLED' AS issue_type,
    t.tablename AS table_name
FROM pg_tables t
JOIN pg_namespace n ON n.nspname = t.schemaname
JOIN pg_class c ON c.relname = t.tablename AND c.relnamespace = n.oid
WHERE t.schemaname = 'public'
  AND t.tablename != 'schema_migrations'
  AND NOT c.relrowsecurity;

-- 10c. Missing Expected schema_migrations Versions (0 rows expected)
WITH expected_versions(version) AS (
    VALUES
        ('20261120_000001_courtly_core_production_schema'),
        ('20261205_000002_courtly_security_definer_auth_fix'),
        ('20261205_000003_courtly_booking_volatility_fix'),
        ('20261205_000004_courtly_booking_record_fix')
)
SELECT 'MISSING_MIGRATION_VERSION' AS issue_type, ev.version
FROM expected_versions ev
LEFT JOIN public.schema_migrations sm ON sm.version = ev.version
WHERE sm.version IS NULL;

-- 10d. Function Security, Search Path, Volatility & Grant Anomalies (0 rows expected)
--      Uses LATERAL checks so multiple independent issues per function are all reported.
WITH fn_eval AS (
    SELECT
        p.oid,
        p.proname AS function_name,
        p.prosecdef,
        p.provolatile,
        p.proconfig,
        CASE
            WHEN p.proacl IS NULL THEN TRUE
            ELSE EXISTS (
                SELECT 1 FROM aclexplode(p.proacl) a
                WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE'
            )
        END AS exec_public,
        has_function_privilege('anon', p.oid, 'EXECUTE') AS exec_anon,
        has_function_privilege('authenticated', p.oid, 'EXECUTE') AS exec_authenticated,
        has_function_privilege('service_role', p.oid, 'EXECUTE') AS exec_service_role,
        regexp_replace(
            regexp_replace(p.prosrc, '--[^\r\n]*', '', 'g'),
            '/\*[\s\S]*?\*/', '', 'g'
        ) AS stripped_src
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prokind = 'f'
)
SELECT
    f.function_name,
    chk.issue_detected
FROM fn_eval f
CROSS JOIN LATERAL (
    VALUES
        ('SHOULD_BE_SECURITY_INVOKER',
            f.function_name = 'fn_protect_profile_roles' AND f.prosecdef),
        ('SHOULD_BE_SECURITY_DEFINER',
            f.function_name IN ('fn_cascade_facility_buffer_change', 'fn_handle_new_auth_user', 'fn_validate_and_prepare_booking') AND NOT f.prosecdef),
        ('SHOULD_BE_VOLATILE',
            f.function_name = 'fn_validate_and_prepare_booking' AND f.provolatile != 'v'),
        ('MISSING_SEARCH_PATH',
            f.prosecdef AND (f.proconfig IS NULL OR NOT EXISTS (SELECT 1 FROM unnest(f.proconfig) cfg WHERE cfg LIKE 'search_path=%'))),
        ('UNSAFE_CURRENT_USER_IN_SEC_DEF',
            f.prosecdef AND f.stripped_src ~* '\mcurrent_user\M'),
        ('BOOTSTRAP_OVER_GRANTED',
            f.function_name = 'bootstrap_first_super_admin' AND (f.exec_public OR f.exec_anon OR f.exec_authenticated)),
        ('BOOTSTRAP_MISSING_SERVICE_ROLE_GRANT',
            f.function_name = 'bootstrap_first_super_admin' AND NOT f.exec_service_role),
        ('RPC_GRANTED_TO_PUBLIC_OR_ANON',
            f.function_name IN (
                'materialize_permanent_occurrences', 'create_permanent_booking_series',
                'release_permanent_booking_occurrence', 'unrelease_permanent_booking_occurrence',
                'cancel_booking', 'admin_update_booking_status', 'admin_collect_booking_payment'
            ) AND (f.exec_public OR f.exec_anon)),
        ('RPC_MISSING_AUTH_OR_SERVICE_ROLE_GRANT',
            f.function_name IN (
                'materialize_permanent_occurrences', 'create_permanent_booking_series',
                'release_permanent_booking_occurrence', 'unrelease_permanent_booking_occurrence',
                'cancel_booking', 'admin_update_booking_status', 'admin_collect_booking_payment'
            ) AND (NOT f.exec_authenticated OR NOT f.exec_service_role))
) AS chk(issue_detected, is_violated)
WHERE chk.is_violated
ORDER BY f.function_name, chk.issue_detected;

-- 10e. Missing Critical GiST Exclusion Constraints or Critical Triggers (0 rows expected)
WITH expected_checks(kind, name) AS (
    VALUES
        ('EXCLUDE_CONSTRAINT', 'no_overlapping_pricing_rules'),
        ('EXCLUDE_CONSTRAINT', 'no_overlapping_permanent_series'),
        ('EXCLUDE_CONSTRAINT', 'no_overlapping_court_reservations'),
        ('TRIGGER', 'on_auth_user_created'),
        ('TRIGGER', 'trg_protect_profile_roles'),
        ('TRIGGER', 'trg_compute_booking_slot_range'),
        ('TRIGGER', 'trg_cascade_facility_buffer_change')
)
SELECT ec.kind, ec.name AS missing_object
FROM expected_checks ec
WHERE (
    ec.kind = 'EXCLUDE_CONSTRAINT' AND NOT EXISTS (
        SELECT 1 FROM pg_constraint con
        JOIN pg_class c ON c.oid = con.conrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND con.contype = 'x' AND con.conname = ec.name
    )
) OR (
    ec.kind = 'TRIGGER' AND NOT EXISTS (
        SELECT 1 FROM pg_trigger t
        JOIN pg_class c ON c.oid = t.tgrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('public', 'auth') AND t.tgname = ec.name AND NOT t.tgisinternal
    )
);

