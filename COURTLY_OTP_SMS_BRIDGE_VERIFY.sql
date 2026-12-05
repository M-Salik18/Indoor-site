-- ============================================================================
-- COURTLY PLATFORM — POST-DEPLOYMENT READ-ONLY VERIFICATION SCRIPT
-- Target Migration: 20261205_000006_courtly_otp_sms_bridge
-- Purpose:
--   Strictly read-only SELECT checks against PostgreSQL catalogs and
--   public.schema_migrations to verify the live Supabase state after executing
--   COURTLY_OTP_SMS_BRIDGE_MIGRATION.sql.
--   Does NOT modify objects, insert/update data, or execute any RPCs.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- CHECK A: Migration Version Record in public.schema_migrations
-- ----------------------------------------------------------------------------
SELECT
    'A1_SCHEMA_MIGRATION_RECORD' AS check_name,
    CASE
        WHEN COUNT(*) = 1 THEN 'PASS'
        ELSE 'FAIL'
    END AS status,
    COALESCE(MAX(version), 'MISSING') AS recorded_version,
    MAX(applied_at) AS applied_at
FROM public.schema_migrations
WHERE version = '20261205_000006_courtly_otp_sms_bridge';

-- ----------------------------------------------------------------------------
-- CHECK B & C: Function Existence, Signatures, Security Mode, search_path,
--              Explicit ACLs (aclexplode) & Effective Privileges
-- ----------------------------------------------------------------------------
WITH expected_functions (
    proname,
    expected_args,
    expected_return,
    expected_secdef,
    expected_search_path,
    expect_public_exec,
    expect_anon_exec,
    expect_auth_exec,
    expect_service_exec
) AS (
    VALUES
        (
            'fn_normalize_sl_phone',
            'p_phone text',
            'text',
            FALSE,
            'search_path=public, pg_temp',
            FALSE, TRUE, TRUE, TRUE
        ),
        (
            'fn_issue_guest_otp_internal',
            'p_phone text, OUT o_session_id uuid, OUT o_otp_code text, OUT o_expires_in_seconds integer',
            'record',
            TRUE,
            'search_path=public, extensions, pg_temp',
            FALSE, FALSE, FALSE, FALSE
        ),
        (
            'request_guest_booking_otp',
            'p_phone text',
            'jsonb',
            TRUE,
            'search_path=public, extensions, pg_temp',
            FALSE, TRUE, TRUE, FALSE
        ),
        (
            'verify_guest_booking_otp',
            'p_phone text, p_otp_code text',
            'jsonb',
            TRUE,
            'search_path=public, extensions, pg_temp',
            FALSE, TRUE, TRUE, FALSE
        ),
        (
            'fn_validate_and_prepare_booking',
            'p_facility_id uuid, p_customer_name text, p_customer_mobile text, p_sport text, p_booking_date date, p_start_time time without time zone, p_end_time time without time zone, p_custom_price numeric, OUT o_fac facilities, OUT o_ven venues, OUT o_clean_phone text, OUT o_calc_price numeric, OUT o_calc_rate numeric, OUT o_calc_hours numeric, OUT o_final_price numeric',
            'record',
            TRUE,
            'search_path=public, pg_temp',
            FALSE, FALSE, FALSE, FALSE
        ),
        (
            'issue_guest_booking_otp_for_sms',
            'p_phone text',
            'jsonb',
            TRUE,
            'search_path=public, extensions, pg_temp',
            FALSE, FALSE, FALSE, TRUE
        ),
        (
            'invalidate_guest_otp_session',
            'p_session_id uuid',
            'boolean',
            TRUE,
            'search_path=public, pg_temp',
            FALSE, FALSE, FALSE, TRUE
        )
),
live_procs AS (
    SELECT
        p.oid,
        p.proname,
        pg_get_function_identity_arguments(p.oid) AS actual_args,
        pg_get_function_result(p.oid) AS actual_return,
        p.prosecdef AS actual_secdef,
        p.proconfig AS actual_config,
        p.proacl,
        pg_get_userbyid(p.proowner) AS owner_role,
        CASE
            WHEN p.proacl IS NULL THEN TRUE
            ELSE EXISTS (
                SELECT 1
                FROM aclexplode(p.proacl) AS acl
                WHERE acl.grantee = 0
                  AND acl.privilege_type = 'EXECUTE'
            )
        END AS actual_public_exec,
        EXISTS (
            SELECT 1
            FROM aclexplode(COALESCE(p.proacl, ARRAY[]::aclitem[])) AS acl
            WHERE acl.grantee = 'anon'::regrole
              AND acl.privilege_type = 'EXECUTE'
        ) AS actual_anon_explicit,
        EXISTS (
            SELECT 1
            FROM aclexplode(COALESCE(p.proacl, ARRAY[]::aclitem[])) AS acl
            WHERE acl.grantee = 'authenticated'::regrole
              AND acl.privilege_type = 'EXECUTE'
        ) AS actual_auth_explicit,
        EXISTS (
            SELECT 1
            FROM aclexplode(COALESCE(p.proacl, ARRAY[]::aclitem[])) AS acl
            WHERE acl.grantee = 'service_role'::regrole
              AND acl.privilege_type = 'EXECUTE'
        ) AS actual_service_explicit,
        has_function_privilege('anon', p.oid, 'EXECUTE') AS effective_anon_exec,
        has_function_privilege('authenticated', p.oid, 'EXECUTE') AS effective_auth_exec,
        has_function_privilege('service_role', p.oid, 'EXECUTE') AS effective_service_exec
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
          'fn_normalize_sl_phone',
          'fn_issue_guest_otp_internal',
          'request_guest_booking_otp',
          'verify_guest_booking_otp',
          'fn_validate_and_prepare_booking',
          'issue_guest_booking_otp_for_sms',
          'invalidate_guest_otp_session'
      )
)
SELECT
    ef.proname AS function_name,
    CASE
        WHEN lp.oid IS NULL THEN 'FAIL (MISSING)'
        WHEN lp.actual_args IS DISTINCT FROM ef.expected_args THEN 'FAIL (SIGNATURE MISMATCH)'
        WHEN lp.actual_return IS DISTINCT FROM ef.expected_return THEN 'FAIL (RETURN TYPE MISMATCH)'
        WHEN lp.actual_secdef IS DISTINCT FROM ef.expected_secdef THEN 'FAIL (SECURITY DEFINER/INVOKER MISMATCH)'
        WHEN NOT (ef.expected_search_path = ANY(COALESCE(lp.actual_config, ARRAY[]::TEXT[]))) THEN 'FAIL (SEARCH_PATH MISMATCH)'
        WHEN lp.actual_public_exec IS DISTINCT FROM ef.expect_public_exec THEN 'FAIL (PUBLIC ACL MISMATCH)'
        WHEN lp.actual_anon_explicit IS DISTINCT FROM ef.expect_anon_exec THEN 'FAIL (EXPLICIT ANON ACL MISMATCH)'
        WHEN lp.actual_auth_explicit IS DISTINCT FROM ef.expect_auth_exec THEN 'FAIL (EXPLICIT AUTHENTICATED ACL MISMATCH)'
        WHEN lp.actual_service_explicit IS DISTINCT FROM ef.expect_service_exec THEN 'FAIL (EXPLICIT SERVICE_ROLE ACL MISMATCH)'
        WHEN NOT ef.expect_anon_exec AND lp.effective_anon_exec THEN 'FAIL (EFFECTIVE ANON PRIVILEGE LEAK)'
        WHEN NOT ef.expect_auth_exec AND lp.effective_auth_exec THEN 'FAIL (EFFECTIVE AUTHENTICATED PRIVILEGE LEAK)'
        WHEN NOT ef.expect_service_exec AND lp.effective_service_exec THEN 'FAIL (EFFECTIVE SERVICE_ROLE PRIVILEGE LEAK)'
        ELSE 'PASS'
    END AS status,
    lp.owner_role,
    lp.actual_args,
    lp.actual_return,
    lp.actual_secdef AS is_security_definer,
    lp.actual_config AS proconfig,
    lp.actual_public_exec AS public_exec,
    lp.actual_anon_explicit AS explicit_anon,
    lp.actual_auth_explicit AS explicit_authenticated,
    lp.actual_service_explicit AS explicit_service_role,
    lp.effective_anon_exec AS effective_anon,
    lp.effective_auth_exec AS effective_authenticated,
    lp.effective_service_exec AS effective_service_role,
    lp.proacl::TEXT AS raw_proacl
FROM expected_functions ef
LEFT JOIN live_procs lp
    ON lp.proname = ef.proname
ORDER BY ef.proname;

-- ----------------------------------------------------------------------------
-- CHECK D & E: Comment-Stripped Source Ordering & Structure Inspection
-- ----------------------------------------------------------------------------
WITH target_sources AS (
    SELECT
        p.proname,
        REGEXP_REPLACE(
            REGEXP_REPLACE(p.prosrc, '/\*[\s\S]*?\*/', '', 'g'),
            '--[^\n]*',
            '',
            'g'
        ) AS clean_src
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
          'fn_normalize_sl_phone',
          'fn_issue_guest_otp_internal',
          'request_guest_booking_otp',
          'verify_guest_booking_otp',
          'fn_validate_and_prepare_booking',
          'issue_guest_booking_otp_for_sms',
          'invalidate_guest_otp_session'
      )
)
SELECT
    check_name,
    status,
    details
FROM (
    SELECT
        'D1_CANONICAL_PHONE_NORMALIZATION_LOGIC' AS check_name,
        CASE
            WHEN EXISTS (
                SELECT 1 FROM target_sources
                WHERE proname = 'fn_normalize_sl_phone'
                  AND POSITION(chr(92) || 'D' IN clean_src) > 0
                  AND POSITION('^94[1-9]' || chr(92) || 'd{8}$' IN clean_src) > 0
                  AND POSITION('^0[1-9]' || chr(92) || 'd{8}$' IN clean_src) > 0
                  AND POSITION('^[1-9]' || chr(92) || 'd{8}$' IN clean_src) > 0
            ) THEN 'PASS'
            ELSE 'FAIL'
        END AS status,
        'Verifies 94/0/9-digit Sri Lankan mobile formats normalize to +94XXXXXXXXX' AS details

    UNION ALL

    SELECT
        'D2_CALLERS_USE_CANONICAL_PHONE_HELPER' AS check_name,
        CASE
            WHEN (
                SELECT COUNT(DISTINCT proname) FROM target_sources
                WHERE proname IN ('fn_issue_guest_otp_internal', 'verify_guest_booking_otp', 'fn_validate_and_prepare_booking')
                  AND clean_src LIKE '%public.fn_normalize_sl_phone(%'
            ) = 3 THEN 'PASS'
            ELSE 'FAIL'
        END AS status,
        'Verifies OTP issuance, verification, and booking validation all call public.fn_normalize_sl_phone()' AS details

    UNION ALL

    SELECT
        'E1_OTP_LOCK_ORDERING_CSPRNG_AND_BCRYPT' AS check_name,
        CASE
            WHEN EXISTS (
                SELECT 1 FROM target_sources
                WHERE proname = 'fn_issue_guest_otp_internal'
                  AND STRPOS(clean_src, 'public.fn_normalize_sl_phone') > 0
                  AND STRPOS(clean_src, 'pg_advisory_xact_lock') > STRPOS(clean_src, 'public.fn_normalize_sl_phone')
                  AND STRPOS(clean_src, 'INTERVAL ''60 seconds''') > STRPOS(clean_src, 'pg_advisory_xact_lock')
                  AND STRPOS(clean_src, 'INTERVAL ''15 minutes''') > STRPOS(clean_src, 'pg_advisory_xact_lock')
                  AND clean_src LIKE '%gen_random_bytes(4)%'
                  AND clean_src LIKE '%2147400000%'
                  AND clean_src LIKE '%crypt(o_otp_code, gen_salt(''bf'', 8))%'
                  AND clean_src LIKE '%INSERT INTO public.guest_otp_sessions%'
            ) THEN 'PASS'
            ELSE 'FAIL'
        END AS status,
        'Verifies phone normalization precedes advisory lock, lock precedes 60s/15m checks, rejection sampling, and bcrypt hash insert' AS details

    UNION ALL

    SELECT
        'E2_PUBLIC_OTP_RPC_NO_PLAINTEXT_OR_SESSION_LEAK' AS check_name,
        CASE
            WHEN EXISTS (
                SELECT 1 FROM target_sources
                WHERE proname = 'request_guest_booking_otp'
                  AND clean_src LIKE '%public.fn_issue_guest_otp_internal(%'
                  AND clean_src NOT LIKE '%''otp_code''%'
                  AND clean_src NOT LIKE '%''session_id''%'
            ) THEN 'PASS'
            ELSE 'FAIL'
        END AS status,
        'Verifies request_guest_booking_otp never returns otp_code or session_id in its JSONB payload' AS details

    UNION ALL

    SELECT
        'E3_PRIVILEGED_SMS_BRIDGE_GUARD_PRECEDES_ISSUANCE' AS check_name,
        CASE
            WHEN EXISTS (
                SELECT 1 FROM target_sources
                WHERE proname = 'issue_guest_booking_otp_for_sms'
                  AND STRPOS(clean_src, 'auth.role()') > 0
                  AND STRPOS(clean_src, '''service_role''') > STRPOS(clean_src, 'auth.role()')
                  AND STRPOS(clean_src, 'public.fn_issue_guest_otp_internal') > STRPOS(clean_src, 'auth.role()')
                  AND clean_src LIKE '%''otp_code''%'
                  AND clean_src LIKE '%''session_id''%'
            ) THEN 'PASS'
            ELSE 'FAIL'
        END AS status,
        'Verifies issue_guest_booking_otp_for_sms checks auth.role() = service_role before issuing OTP' AS details

    UNION ALL

    SELECT
        'E4_TARGETED_SESSION_INVALIDATION_GUARD_AND_WHERE' AS check_name,
        CASE
            WHEN EXISTS (
                SELECT 1 FROM target_sources
                WHERE proname = 'invalidate_guest_otp_session'
                  AND STRPOS(clean_src, 'auth.role()') > 0
                  AND STRPOS(clean_src, '''service_role''') > STRPOS(clean_src, 'auth.role()')
                  AND STRPOS(clean_src, 'UPDATE public.guest_otp_sessions') > STRPOS(clean_src, 'auth.role()')
                  AND clean_src LIKE '%WHERE id = p_session_id%'
                  AND clean_src LIKE '%is_verified = FALSE%'
                  AND clean_src LIKE '%is_used = FALSE%'
            ) THEN 'PASS'
            ELSE 'FAIL'
        END AS status,
        'Verifies invalidate_guest_otp_session checks service_role before updating and targets exact unverified/unused id' AS details
) checks;
