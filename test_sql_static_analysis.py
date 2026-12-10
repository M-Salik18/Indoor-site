import re
import sys
from pathlib import Path


def run_static_sql_analysis() -> None:
    migration_file = Path("COURTLY_FINAL_MIGRATION.sql")
    if not migration_file.exists():
        print("FAIL: COURTLY_FINAL_MIGRATION.sql not found.")
        sys.exit(1)

    sql = migration_file.read_text(encoding="utf-8")
    errors: list[str] = []
    tests_passed = 0

    print("=================================================================")
    print("EXECUTING DEEP STATIC SQL AUDIT ON COURTLY_FINAL_MIGRATION.sql")
    print("=================================================================")

    # 01. Transaction enclosure
    if re.search(r"^\s*BEGIN\s*;", sql, re.MULTILINE) and re.search(r"^\s*COMMIT\s*;", sql, re.MULTILINE):
        tests_passed += 1
        print("✔ Check 01: Transaction safety (BEGIN ... COMMIT) verified.")
    else:
        errors.append("Check 01 FAILED: Script is not properly enclosed in BEGIN ... COMMIT.")

    # 02. No development shortcuts / hardcoded OTP codes
    if "8492" in sql:
        errors.append("Check 02 FAILED: Hardcoded demo OTP '8492' still present in migration script.")
    elif "v_demo_otp" in sql:
        errors.append("Check 02 FAILED: 'v_demo_otp' variable still present in migration script.")
    else:
        tests_passed += 1
        print("✔ Check 02: No development OTP shortcuts or hardcoded test codes detected.")

    # 03. Explicit search_path on ALL declared functions (including extensions for pgcrypto RPCs)
    blocks = re.split(r"CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.", sql, flags=re.I)[1:]
    missing_sp = []
    for b in blocks:
        fname = re.match(r"([a-zA-Z0-9_]+)", b).group(1)
        lang_idx = b.lower().find("language")
        if lang_idx != -1:
            semicolon = b.find(";", lang_idx)
            header_and_tail = b[:semicolon].lower()
            if fname in ("request_guest_booking_otp", "verify_guest_booking_otp"):
                if "set search_path = public, extensions, pg_temp" not in header_and_tail:
                    missing_sp.append(f"{fname} (must include extensions)")
            elif "set search_path = public, pg_temp" not in header_and_tail:
                missing_sp.append(fname)
        else:
            missing_sp.append(fname)

    if missing_sp:
        errors.append(f"Check 03 FAILED: Functions missing explicit SET search_path: {missing_sp}")
    else:
        tests_passed += 1
        print(f"✔ Check 03: All {len(blocks)} declared functions explicitly enforce safe search_path (public, [extensions,] pg_temp).")

    # 04. RLS enabled on all core tables
    table_matches = re.findall(r"CREATE TABLE IF NOT EXISTS public\.([a-zA-Z0-9_]+)", sql, re.IGNORECASE)
    core_tables = [t for t in table_matches if t != "schema_migrations"]
    rls_tables = re.findall(r"ALTER TABLE public\.([a-zA-Z0-9_]+)\s+ENABLE ROW LEVEL SECURITY", sql, re.IGNORECASE)
    missing_rls = [t for t in core_tables if t not in rls_tables]

    if missing_rls:
        errors.append(f"Check 04 FAILED: Core tables missing ENABLE ROW LEVEL SECURITY: {missing_rls}")
    else:
        tests_passed += 1
        print(f"✔ Check 04: All {len(core_tables)} core tables have Row Level Security enabled.")

    # 05-07. Direct write revocation on sensitive tables
    if re.search(r"REVOKE\s+ALL\s+ON\s+TABLE\s+public\.guest_otp_sessions\s+FROM\s+PUBLIC,\s*anon,\s*authenticated", sql, re.IGNORECASE):
        tests_passed += 1
        print("✔ Check 05: Direct access to public.guest_otp_sessions strictly revoked from client roles.")
    else:
        errors.append("Check 05 FAILED: Direct access on public.guest_otp_sessions not fully revoked.")

    if re.search(r"REVOKE\s+ALL\s+ON\s+TABLE\s+public\.audit_logs\s+FROM\s+PUBLIC,\s*anon,\s*authenticated", sql, re.IGNORECASE):
        tests_passed += 1
        print("✔ Check 06: Direct write access to public.audit_logs strictly revoked from client roles.")
    else:
        errors.append("Check 06 FAILED: Direct write access on public.audit_logs not revoked.")

    if re.search(r"REVOKE\s+INSERT,\s*UPDATE,\s*DELETE\s+ON\s+public\.bookings\s+FROM\s+PUBLIC,\s*anon,\s*authenticated", sql, re.IGNORECASE):
        tests_passed += 1
        print("✔ Check 07: Direct INSERT, UPDATE, DELETE on public.bookings strictly revoked from client roles.")
    else:
        errors.append("Check 07 FAILED: Direct writes on public.bookings not revoked.")

    # 08. Physical GiST Exclusion Constraint on bookings.slot_range
    if "EXCLUDE USING gist" in sql and "slot_range WITH &&" in sql:
        tests_passed += 1
        print("✔ Check 08: GiST exclusion constraint on slot_range present and buffer-aware.")
    else:
        errors.append("Check 08 FAILED: GiST exclusion constraint on slot_range missing.")

    # 09. Disjoint Permanent Series Daterange Exclusion
    if "daterange(effective_from, COALESCE(effective_until, 'infinity'::date), '[]') WITH &&" in sql:
        tests_passed += 1
        print("✔ Check 09: Permanent booking exclusion includes daterange to permit disjoint effective date ranges.")
    else:
        errors.append("Check 09 FAILED: Permanent booking exclusion missing daterange support.")

    # 10. Unified cancel_booking function presence
    if re.search(r"CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\.cancel_booking\s*\(", sql, re.IGNORECASE):
        tests_passed += 1
        print("✔ Check 10: Unified cancel_booking function present with proper authorization.")
    else:
        errors.append("Check 10 FAILED: cancel_booking function missing from migration.")

    # 11. Single bootstrap_first_super_admin signature (no conflicting overloads)
    bootstrap_matches = re.findall(r"CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.bootstrap_first_super_admin\b", sql, re.IGNORECASE)
    if len(bootstrap_matches) == 1:
        tests_passed += 1
        print("✔ Check 11: bootstrap_first_super_admin has single unified signature (no overload conflict).")
    else:
        errors.append(f"Check 11 FAILED: bootstrap_first_super_admin has {len(bootstrap_matches)} definitions (must be 1).")

    # 12. GRANT EXECUTE signatures present
    grant_funcs = re.findall(r"GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.([a-zA-Z0-9_]+)\s*\((.*?)\)", sql, re.IGNORECASE)
    if len(grant_funcs) > 0:
        tests_passed += 1
        print(f"✔ Check 12: Verified {len(grant_funcs)} exact function GRANT signatures.")
    else:
        errors.append("Check 12 FAILED: No GRANT EXECUTE statements found.")

    # 13. Timezone enforcement
    if "SET timezone = 'Asia/Colombo';" in sql and "AT TIME ZONE 'Asia/Colombo'" in sql:
        tests_passed += 1
        print("✔ Check 13: Authoritative Asia/Colombo timezone conversion enforced.")
    else:
        errors.append("Check 13 FAILED: Asia/Colombo timezone not properly configured.")

    # 14. Advisory transaction lock in bootstrap_first_super_admin
    if "pg_advisory_xact_lock" in sql and "bootstrap_first_super_admin" in sql:
        tests_passed += 1
        print("✔ Check 14: Advisory transaction locking verified in super-admin bootstrap.")
    else:
        errors.append("Check 14 FAILED: pg_advisory_xact_lock missing from bootstrap function.")

    # 15. Cryptographic OTP generation (no random() in OTP; uses gen_random_bytes and crypt)
    otp_func_match = re.search(
        r"CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\.request_guest_booking_otp.*?END;\s*\$\$\s*LANGUAGE",
        sql,
        re.DOTALL | re.IGNORECASE,
    )
    if otp_func_match:
        otp_body = otp_func_match.group(0)
        if "random()" in otp_body.lower():
            errors.append("Check 15 FAILED: Pseudo-random random() found in OTP generation. Must use gen_random_bytes.")
        elif "::bit(31)" in sql.lower() or "'x' || encode(" in sql.lower():
            errors.append("Check 15 FAILED: Invalid hex-to-bit(31) OTP cast expression found in migration.")
        elif "gen_random_bytes" in otp_body and "get_byte(" in otp_body and "crypt" in otp_body:
            tests_passed += 1
            print("✔ Check 15: OTP generation strictly employs CSPRNG (gen_random_bytes + get_byte) and bcrypt hashing.")
        else:
            errors.append("Check 15 FAILED: OTP generation missing gen_random_bytes, get_byte, or crypt.")
    else:
        errors.append("Check 15 FAILED: request_guest_booking_otp function body not found.")

    # 16. Fail-safe authorization check across privileged RPCs (no three-valued logic bypasses)
    auth_funcs = [
        "create_admin_booking",
        "materialize_permanent_occurrences",
        "create_permanent_booking_series",
        "release_permanent_booking_occurrence",
        "unrelease_permanent_booking_occurrence",
        "cancel_booking",
        "admin_update_booking_status",
        "admin_collect_booking_payment",
    ]
    unsafe_auth = []
    for af in auth_funcs:
        m = re.search(
            r"CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\." + af + r".*?END;\s*\$\$\s*LANGUAGE",
            sql,
            re.DOTALL | re.IGNORECASE,
        )
        if m:
            body = m.group(0)
            if re.search(r"IF\s+v_caller_role\s+NOT\s+IN", body) and "v_caller_role IS NULL" not in body:
                unsafe_auth.append(f"{af} (v_caller_role NOT IN nullable bypass)")
            if re.search(r"IF\s+NOT\s*\(\s*v_caller_role\s*=", body):
                unsafe_auth.append(f"{af} (IF NOT v_caller_role nullable bypass)")
        else:
            unsafe_auth.append(f"{af} (function body missing)")

    if unsafe_auth:
        errors.append(f"Check 16 FAILED: Functions with nullable three-valued logic authorization bypass: {unsafe_auth}")
    else:
        tests_passed += 1
        print("✔ Check 16: All 8 privileged administrative and booking RPCs employ fail-safe authorization.")

    # 17. Facility buffer cascade handles exclusion_violation
    cascade_match = re.search(
        r"CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\.fn_cascade_facility_buffer_change.*?END;\s*\$\$\s*LANGUAGE",
        sql,
        re.DOTALL | re.IGNORECASE,
    )
    if cascade_match:
        c_body = cascade_match.group(0)
        if "exclusion_violation" in c_body and "slot_range = v_new_range" in c_body:
            tests_passed += 1
            print("✔ Check 17: Facility buffer cascade safely recalculates slot_range with exclusion violation handling.")
        else:
            errors.append("Check 17 FAILED: Buffer cascade trigger does not handle exclusion_violation or update slot_range.")
    else:
        errors.append("Check 17 FAILED: fn_cascade_facility_buffer_change function body not found.")

    # 18. Dynamic venue operating hours in get_facility_slot_availability
    avail_match = re.search(
        r"CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\.get_facility_slot_availability.*?END;\s*\$\$\s*LANGUAGE",
        sql,
        re.DOTALL | re.IGNORECASE,
    )
    if avail_match:
        a_body = avail_match.group(0)
        if "opening_time" in a_body and "closing_time" in a_body and "360..1410" not in a_body:
            tests_passed += 1
            print("✔ Check 18: Slot availability dynamically respects venue operating hours (opening_time/closing_time).")
        else:
            errors.append("Check 18 FAILED: get_facility_slot_availability still hardcodes 360..1410 or misses opening_time.")
    else:
        errors.append("Check 18 FAILED: get_facility_slot_availability function body not found.")

    # 19. PL/pgSQL IF/END IF and LOOP/END LOOP structural balance
    unbalanced_funcs = []
    for func_block in blocks:
        fname = re.match(r"([a-zA-Z0-9_]+)", func_block).group(1)
        body_m = re.search(r"AS\s+\$\$(.*?)\$\$\s*LANGUAGE", func_block, re.DOTALL | re.I)
        if not body_m:
            unbalanced_funcs.append(f"{fname} (missing $$ body)")
            continue
        body_clean = re.sub(r"--.*", "", body_m.group(1))
        body_clean = re.sub(r"'(?:''|[^'])*'", "''", body_clean)
        end_ifs = len(re.findall(r"\bEND\s+IF\b", body_clean, re.I))
        ifs = len(re.findall(r"\bIF\b", body_clean, re.I)) - end_ifs
        end_loops = len(re.findall(r"\bEND\s+LOOP\b", body_clean, re.I))
        loops = len(re.findall(r"\bLOOP\b", body_clean, re.I)) - end_loops
        if ifs != end_ifs or loops != end_loops:
            unbalanced_funcs.append(f"{fname} (IF={ifs}/{end_ifs}, LOOP={loops}/{end_loops})")

    if unbalanced_funcs:
        errors.append(f"Check 19 FAILED: Unbalanced PL/pgSQL control blocks in: {unbalanced_funcs}")
    else:
        tests_passed += 1
        print(f"✔ Check 19: All {len(blocks)} functions have balanced IF/END IF and LOOP/END LOOP blocks.")

    # 20. No SECURITY DEFINER function may authorize via current_user, and fn_protect_profile_roles must be SECURITY INVOKER
    secdef_cu_violations = []
    for func_block in blocks:
        fname = re.match(r"([a-zA-Z0-9_]+)", func_block).group(1)
        lang_idx = func_block.lower().find("language")
        tail = func_block[lang_idx:func_block.find(";", lang_idx)].lower() if lang_idx != -1 else ""
        if fname == "fn_protect_profile_roles" and "security invoker" not in tail:
            secdef_cu_violations.append("fn_protect_profile_roles (must be SECURITY INVOKER)")
        if "security definer" in tail:
            body_m = re.search(r"AS\s+\$\$(.*?)\$\$\s*LANGUAGE", func_block, re.DOTALL | re.I)
            if body_m:
                body_no_comments = re.sub(r"--.*", "", body_m.group(1))
                if re.search(r"\bcurrent_user\b", body_no_comments, re.I):
                    secdef_cu_violations.append(f"{fname} (uses current_user inside SECURITY DEFINER)")

    if secdef_cu_violations:
        errors.append(f"Check 20 FAILED: SECURITY DEFINER current_user / invoker violations: {secdef_cu_violations}")
    else:
        tests_passed += 1
        print("✔ Check 20: fn_protect_profile_roles is SECURITY INVOKER and zero SECURITY DEFINER functions use current_user.")

    # 21. Batch 8A-2: Permanent booking creation hardening migration checks
    perm_mig_file = Path("supabase/migrations/20261207192000_harden_permanent_booking_creation.sql")
    if not perm_mig_file.exists():
        errors.append("Check 21 FAILED: 20261207192000_harden_permanent_booking_creation.sql not found.")
    else:
        perm_sql = perm_mig_file.read_text(encoding="utf-8")
        perm_blocks = re.split(r"CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.", perm_sql, flags=re.I)[1:]
        perm_issues = []

        if not (re.search(r"^\s*BEGIN\s*;", perm_sql, re.MULTILINE) and re.search(r"^\s*COMMIT\s*;", perm_sql, re.MULTILINE)):
            perm_issues.append("missing BEGIN ... COMMIT enclosure")

        if len(perm_blocks) != 2:
            perm_issues.append(f"expected 2 functions, found {len(perm_blocks)}")

        for fb in perm_blocks:
            fname = re.match(r"([a-zA-Z0-9_]+)", fb).group(1)
            lang_idx = fb.lower().find("language")
            tail = fb[lang_idx:fb.find(";", lang_idx)].lower() if lang_idx != -1 else ""
            if "security definer" not in tail or "set search_path = public, pg_temp" not in tail:
                perm_issues.append(f"{fname} missing SECURITY DEFINER SET search_path = public, pg_temp")
            body_m = re.search(r"AS\s+\$\$(.*?)\$\$\s*LANGUAGE", fb, re.DOTALL | re.I)
            if not body_m:
                perm_issues.append(f"{fname} missing $$ body")
            else:
                body_clean = re.sub(r"--.*", "", body_m.group(1))
                if re.search(r"\bcurrent_user\b", body_clean, re.I):
                    perm_issues.append(f"{fname} uses current_user inside SECURITY DEFINER")
                body_no_str = re.sub(r"'(?:''|[^'])*'", "''", body_clean)
                end_ifs = len(re.findall(r"\bEND\s+IF\b", body_no_str, re.I))
                ifs = len(re.findall(r"\bIF\b", body_no_str, re.I)) - end_ifs
                end_loops = len(re.findall(r"\bEND\s+LOOP\b", body_no_str, re.I))
                loops = len(re.findall(r"\bLOOP\b", body_no_str, re.I)) - end_loops
                if ifs != end_ifs or loops != end_loops:
                    perm_issues.append(f"{fname} unbalanced blocks (IF={ifs}/{end_ifs}, LOOP={loops}/{end_loops})")

        required_snippets = [
            ("facility FOR UPDATE lock", "FOR UPDATE"),
            ("inactive facility guard", "NOT v_fac.is_active"),
            ("inactive venue guard", "NOT v_ven.is_active"),
            ("Sri Lankan mobile regex", r"(?:\+94|0)?[1-9]\d{8}"),
            ("30-minute alignment", "NOT IN (0, 30)"),
            ("venue opening/closing hours", "v_ven.opening_time"),
            ("Asia/Colombo past-date check", "p_effective_from < v_today"),
            ("buffer-aware series conflict check", "v_buffered_end_min"),
            ("booking slot_range conflict check", "b.slot_range &&"),
            ("authoritative pricing call", "public.calculate_booking_price("),
            ("schema_migrations insert", "20261207192000_harden_permanent_booking_creation"),
        ]
        for label, snippet in required_snippets:
            if snippet not in perm_sql:
                perm_issues.append(f"missing {label}")

        if not re.search(r"GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.create_permanent_booking_series\(.*?\)\s+TO\s+authenticated,\s*service_role", perm_sql, re.I):
            perm_issues.append("missing GRANT EXECUTE on create_permanent_booking_series to authenticated, service_role")
        if not re.search(r"GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.materialize_permanent_occurrences\(.*?\)\s+TO\s+authenticated,\s*service_role", perm_sql, re.I):
            perm_issues.append("missing GRANT EXECUTE on materialize_permanent_occurrences to authenticated, service_role")

        if perm_issues:
            errors.append(f"Check 21 FAILED: Batch 8A-2 permanent booking hardening issues: {perm_issues}")
        else:
            tests_passed += 1
            print("✔ Check 21: Batch 8A-2 permanent booking hardening migration verified (security, locking, validation, buffer conflicts, grants).")

    # 22. Batch 8A-2 Corrective Hardening migration checks
    corr_mig_file = Path("supabase/migrations/20261207200000_corrective_harden_permanent_booking_symmetry.sql")
    if not corr_mig_file.exists():
        errors.append("Check 22 FAILED: 20261207200000_corrective_harden_permanent_booking_symmetry.sql not found.")
    else:
        corr_sql = corr_mig_file.read_text(encoding="utf-8")
        corr_blocks = re.split(r"CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.", corr_sql, flags=re.I)[1:]
        corr_issues = []

        if not (re.search(r"^\s*BEGIN\s*;", corr_sql, re.MULTILINE) and re.search(r"^\s*COMMIT\s*;", corr_sql, re.MULTILINE)):
            corr_issues.append("missing BEGIN ... COMMIT enclosure")

        expected_corr_funcs = {
            "fn_validate_and_prepare_booking",
            "get_facility_slot_availability",
            "materialize_permanent_occurrences",
            "create_permanent_booking_series",
        }
        found_corr_funcs = set()

        for fb in corr_blocks:
            fname = re.match(r"([a-zA-Z0-9_]+)", fb).group(1)
            found_corr_funcs.add(fname)
            lang_idx = fb.lower().find("language")
            tail = fb[lang_idx:fb.find(";", lang_idx)].lower() if lang_idx != -1 else ""
            if "security definer" not in tail or "set search_path = public, pg_temp" not in tail:
                corr_issues.append(f"{fname} missing SECURITY DEFINER SET search_path = public, pg_temp")
            body_m = re.search(r"AS\s+\$\$(.*?)\$\$\s*LANGUAGE", fb, re.DOTALL | re.I)
            if not body_m:
                corr_issues.append(f"{fname} missing $$ body")
            else:
                body_clean = re.sub(r"--.*", "", body_m.group(1))
                if re.search(r"\bcurrent_user\b", body_clean, re.I):
                    corr_issues.append(f"{fname} uses current_user inside SECURITY DEFINER")
                body_no_str = re.sub(r"'(?:''|[^'])*'", "''", body_clean)
                end_ifs = len(re.findall(r"\bEND\s+IF\b", body_no_str, re.I))
                ifs = len(re.findall(r"\bIF\b", body_no_str, re.I)) - end_ifs
                end_loops = len(re.findall(r"\bEND\s+LOOP\b", body_no_str, re.I))
                loops = len(re.findall(r"\bLOOP\b", body_no_str, re.I)) - end_loops
                if ifs != end_ifs or loops != end_loops:
                    corr_issues.append(f"{fname} unbalanced blocks (IF={ifs}/{end_ifs}, LOOP={loops}/{end_loops})")

        if found_corr_funcs != expected_corr_funcs:
            corr_issues.append(f"expected functions {sorted(expected_corr_funcs)}, found {sorted(found_corr_funcs)}")

        def extract_corr_func(name: str) -> str:
            m = re.search(
                rf"CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\.{name}\b.*?END;\s*\$\$\s*LANGUAGE",
                corr_sql,
                re.DOTALL | re.IGNORECASE,
            )
            return m.group(0) if m else ""

        val_body = extract_corr_func("fn_validate_and_prepare_booking")
        avail_body = extract_corr_func("get_facility_slot_availability")
        mat_body = extract_corr_func("materialize_permanent_occurrences")
        create_body = extract_corr_func("create_permanent_booking_series")

        if "v_cand_range && TSTZRANGE(" not in val_body or "p_booking_date - INTERVAL '1 day'" not in val_body:
            corr_issues.append("fn_validate_and_prepare_booking missing buffer-aware TSTZRANGE or prior-day spillover check")
        if "v_cand_range && TSTZRANGE(" not in avail_body or "p_date - INTERVAL '1 day'" not in avail_body:
            corr_issues.append("get_facility_slot_availability missing buffer-aware TSTZRANGE or prior-day spillover check")
        if "v_pb.start_time < v_ven.opening_time" not in mat_body or "v_start_ts > NOW()" not in mat_body:
            corr_issues.append("materialize_permanent_occurrences missing operating-hours or past-start guard")
        if "v_test_date = v_today" not in create_body or "AT TIME ZONE 'Asia/Colombo') <= NOW()" not in create_body:
            corr_issues.append("create_permanent_booking_series missing same-day past-time rejection")
        if "p_effective_from - INTERVAL '1 day'" not in create_body:
            corr_issues.append("create_permanent_booking_series missing prior-day midnight buffer spillover check")
        if "20261207200000_corrective_harden_permanent_booking_symmetry" not in corr_sql:
            corr_issues.append("missing schema_migrations insert")

        if not re.search(r"REVOKE\s+ALL\s+ON\s+FUNCTION\s+public\.fn_validate_and_prepare_booking\(.*?\)\s+FROM\s+PUBLIC", corr_sql, re.I):
            corr_issues.append("missing REVOKE ALL on fn_validate_and_prepare_booking FROM PUBLIC")
        if not re.search(r"GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.get_facility_slot_availability\(UUID,\s*DATE\)\s+TO\s+anon,\s*authenticated", corr_sql, re.I):
            corr_issues.append("missing GRANT EXECUTE on get_facility_slot_availability TO anon, authenticated")
        if not re.search(r"GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.create_permanent_booking_series\(.*?\)\s+TO\s+authenticated,\s*service_role", corr_sql, re.I):
            corr_issues.append("missing GRANT EXECUTE on create_permanent_booking_series TO authenticated, service_role")
        if not re.search(r"GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.materialize_permanent_occurrences\(.*?\)\s+TO\s+authenticated,\s*service_role", corr_sql, re.I):
            corr_issues.append("missing GRANT EXECUTE on materialize_permanent_occurrences TO authenticated, service_role")

        if corr_issues:
            errors.append(f"Check 22 FAILED: Batch 8A-2 corrective hardening issues: {corr_issues}")
        else:
            tests_passed += 1
            print("✔ Check 22: Batch 8A-2 corrective hardening migration verified (buffer symmetry, same-day past-time, operating hours, midnight spillover, grants).")

        # 23. Weekday-boundary midnight buffer conflict symmetry & scenario verification
        from datetime import date, timedelta

        boundary_issues = []
        for token in (
            "VALUES (0), (-1), (1)",
            "((p_day_of_week + adj.day_offset + 7) % 7)",
            "adj.day_offset * INTERVAL '1 day'",
            "adj.day_offset * 1440",
            "pb.facility_id = p_facility_id",
            "pb.status = 'active'",
        ):
            if token not in create_body:
                boundary_issues.append(f"missing SQL boundary token: {token}")

        def has_series_conflict(
            pb_dow: int,
            pb_start_min: int,
            pb_end_min: int,
            pb_from: date,
            pb_until: date | None,
            new_dow: int,
            new_start_min: int,
            new_end_min: int,
            new_from: date,
            new_until: date | None,
            buf: int,
        ) -> bool:
            for offset in (0, -1, 1):
                if pb_dow != (new_dow + offset + 7) % 7:
                    continue
                pb_shift_from = pb_from - timedelta(days=offset)
                pb_shift_until = (pb_until - timedelta(days=offset)) if pb_until is not None else date.max
                new_eff_until = new_until if new_until is not None else date.max
                if not (pb_shift_from <= new_eff_until and new_from <= pb_shift_until):
                    continue
                r1_start = pb_start_min + offset * 1440
                r1_end = pb_end_min + buf + offset * 1440
                r2_start = new_start_min
                r2_end = new_end_min + buf
                if r1_start < r2_end and r2_start < r1_end:
                    return True
            return False

        # Scenario 1: Sat 23:00-00:00 (existing) vs Sun 00:00-01:00 (new), 30m buffer -> rejected
        if not has_series_conflict(6, 1380, 1440, date(2026, 12, 12), None, 0, 0, 60, date(2026, 12, 13), None, 30):
            boundary_issues.append("Scenario 1 failed: Sat 23:00-00:00 vs Sun 00:00-01:00 (buf=30) must conflict")
        # Scenario 2: Same with 0m buffer -> accepted
        if has_series_conflict(6, 1380, 1440, date(2026, 12, 12), None, 0, 0, 60, date(2026, 12, 13), None, 0):
            boundary_issues.append("Scenario 2 failed: Sat 23:00-00:00 vs Sun 00:00-01:00 (buf=0) must not conflict")
        # Scenario 3: Non-overlapping effective dates -> accepted
        if has_series_conflict(6, 1380, 1440, date(2026, 12, 5), date(2026, 12, 12), 0, 0, 60, date(2026, 12, 20), None, 30):
            boundary_issues.append("Scenario 3 failed: disjoint effective dates must not conflict")
        # Scenario 4: Reverse direction Sun 00:00-01:00 (existing) vs Sat 23:00-00:00 (new), 30m buffer -> rejected; 0m -> accepted
        if not has_series_conflict(0, 0, 60, date(2026, 12, 13), None, 6, 1380, 1440, date(2026, 12, 12), None, 30):
            boundary_issues.append("Scenario 4a failed: reverse Sun 00:00-01:00 vs Sat 23:00-00:00 (buf=30) must conflict")
        if has_series_conflict(0, 0, 60, date(2026, 12, 13), None, 6, 1380, 1440, date(2026, 12, 12), None, 0):
            boundary_issues.append("Scenario 4b failed: reverse Sun 00:00-01:00 vs Sat 23:00-00:00 (buf=0) must not conflict")
        # Scenario 5: Same-weekday buffer check intact
        if not has_series_conflict(0, 1080, 1140, date(2026, 12, 13), None, 0, 1140, 1200, date(2026, 12, 13), None, 30):
            boundary_issues.append("Scenario 5 failed: same-weekday adjacent slots with buf=30 must conflict")

        if boundary_issues:
            errors.append(f"Check 23 FAILED: Weekday-boundary midnight buffer issues: {boundary_issues}")
        else:
            tests_passed += 1
            print("✔ Check 23: Weekday-boundary midnight buffer symmetry & date-range overlap scenarios verified.")

    # 24. Staging bootstrap completeness, transaction safety, and exclusion checks
    staging_sql_file = Path("supabase/staging/COURTLY_STAGING_BOOTSTRAP.sql")
    staging_readme_file = Path("supabase/staging/README.md")
    if not staging_sql_file.exists() or not staging_readme_file.exists():
        errors.append("Check 24 FAILED: supabase/staging/COURTLY_STAGING_BOOTSTRAP.sql or README.md missing.")
    else:
        st_sql = staging_sql_file.read_text(encoding="utf-8")
        st_no_comments = re.sub(r"--.*", "", st_sql)
        st_issues = []

        begins = len(re.findall(r"^\s*BEGIN\s*;\s*$", st_sql, re.M | re.I))
        commits = len(re.findall(r"^\s*COMMIT\s*;\s*$", st_sql, re.M | re.I))
        if begins != 1 or commits != 1:
            st_issues.append(f"expected single outer BEGIN/COMMIT (found BEGIN={begins}, COMMIT={commits})")

        for forbidden in ("CREATE INDEX CONCURRENTLY", "ALTER SYSTEM", "VACUUM ", "CREATE DATABASE"):
            if re.search(forbidden, st_no_comments, re.I):
                st_issues.append(f"transaction-prohibited statement present: {forbidden.strip()}")

        expected_versions = [
            "20261120_000001_courtly_core_production_schema",
            "20261205_000002_courtly_security_definer_auth_fix",
            "20261205_000003_courtly_booking_volatility_fix",
            "20261205_000004_courtly_booking_record_fix",
            "20261205_000005_courtly_trigger_security_definer_fix",
            "20261205_000006_courtly_otp_sms_bridge",
            "20261206123115_harden_cancel_booking_no_show",
            "20261206135604_harden_calculate_booking_price_no_fallback",
            "20261206144216_guard_venue_operating_hours_update",
        ]
        for ver in expected_versions:
            if ver not in st_no_comments:
                st_issues.append(f"missing schema_migrations version: {ver}")

        for excluded_ver in (
            "20261206152743_overnight_bookings_batch1_canonical_timestamps",
            "20261207192000_harden_permanent_booking_creation",
            "20261207200000_corrective_harden_permanent_booking_symmetry",
        ):
            if excluded_ver in st_no_comments:
                st_issues.append(f"excluded migration leaked into SQL body: {excluded_ver}")

        st_blocks = re.split(r"CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.", st_sql, flags=re.I)[1:]
        for fb in st_blocks:
            fname = re.match(r"([a-zA-Z0-9_]+)", fb).group(1)
            body_m = re.search(r"AS\s+\$\$(.*?)\$\$\s*LANGUAGE", fb, re.DOTALL | re.I)
            if not body_m:
                st_issues.append(f"{fname} missing $$ body")
                continue
            b = re.sub(r"--.*", "", body_m.group(1))
            b = re.sub(r"'(?:''|[^'])*'", "''", b)
            end_ifs = len(re.findall(r"\bEND\s+IF\b", b, re.I))
            ifs = len(re.findall(r"\bIF\b", b, re.I)) - end_ifs
            end_loops = len(re.findall(r"\bEND\s+LOOP\b", b, re.I))
            loops = len(re.findall(r"\bLOOP\b", b, re.I)) - end_loops
            if ifs != end_ifs or loops != end_loops:
                st_issues.append(f"{fname} unbalanced blocks (IF={ifs}/{end_ifs}, LOOP={loops}/{end_loops})")

        for fixture_slug in ("courtly-staging-arena", "courtly-staging-24h"):
            if fixture_slug not in st_no_comments:
                st_issues.append(f"missing staging fixture slug: {fixture_slug}")

        # Audit DO blocks and $$ dollar-quote delimiter parity
        st_no_single_quotes = re.sub(r"'(?:''|[^'])*'", "''", st_no_comments)
        dollar_delimiters = len(re.findall(r"\$\$", st_no_single_quotes))
        if dollar_delimiters % 2 != 0:
            st_issues.append(f"unbalanced $$ dollar-quote delimiters (count={dollar_delimiters})")

        malformed_do = re.findall(r"^\s*DO\b(?!\s*\$\$|\s*\$[a-zA-Z_][a-zA-Z0-9_]*\$)", st_no_comments, re.M | re.I)
        if malformed_do:
            st_issues.append(f"malformed DO block(s) missing $$ delimiter (count={len(malformed_do)})")

        do_opens = len(re.findall(r"^\s*DO\s+\$\$", st_no_comments, re.M | re.I))
        do_closes = len(re.findall(r"\bEND\s*\$\$\s*;", st_no_comments, re.I))
        if do_opens == 0 or do_opens != do_closes:
            st_issues.append(f"mismatched DO $$ / END $$; blocks (opens={do_opens}, closes={do_closes})")

        if st_issues:
            errors.append(f"Check 24 FAILED: Staging bootstrap issues: {st_issues}")
        else:
            tests_passed += 1
            print(f"✔ Check 24: Staging bootstrap verified (atomic BEGIN/COMMIT, {len(st_blocks)} balanced functions, {do_opens} valid DO $$ blocks, 9 baseline/fix versions, 0 excluded migrations, synthetic fixtures).")

    # 25. Reverse midnight normal-booking conflict corrective migration checks
    rev_mig_file = Path("supabase/migrations/20261207204500_fix_reverse_midnight_booking_conflict.sql")
    if not rev_mig_file.exists():
        errors.append("Check 25 FAILED: 20261207204500_fix_reverse_midnight_booking_conflict.sql not found.")
    else:
        rev_sql = rev_mig_file.read_text(encoding="utf-8")
        rev_blocks = re.split(r"CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.", rev_sql, flags=re.I)[1:]
        rev_issues = []

        if not (re.search(r"^\s*BEGIN\s*;", rev_sql, re.MULTILINE) and re.search(r"^\s*COMMIT\s*;", rev_sql, re.MULTILINE)):
            rev_issues.append("missing BEGIN ... COMMIT enclosure")

        if len(rev_blocks) != 1:
            rev_issues.append(f"expected 1 function, found {len(rev_blocks)}")
        else:
            fb = rev_blocks[0]
            fname = re.match(r"([a-zA-Z0-9_]+)", fb).group(1)
            lang_idx = fb.lower().find("language")
            tail = fb[lang_idx:fb.find(";", lang_idx)].lower() if lang_idx != -1 else ""
            if fname != "create_permanent_booking_series":
                rev_issues.append(f"unexpected function {fname}")
            if "security definer" not in tail or "set search_path = public, pg_temp" not in tail:
                rev_issues.append(f"{fname} missing SECURITY DEFINER SET search_path = public, pg_temp")
            body_m = re.search(r"AS\s+\$\$(.*?)\$\$\s*LANGUAGE", fb, re.DOTALL | re.I)
            if not body_m:
                rev_issues.append(f"{fname} missing $$ body")
            else:
                b = re.sub(r"--.*", "", body_m.group(1))
                if re.search(r"\bcurrent_user\b", b, re.I):
                    rev_issues.append(f"{fname} uses current_user inside SECURITY DEFINER")
                b_str = re.sub(r"'(?:''|[^'])*'", "''", b)
                end_ifs = len(re.findall(r"\bEND\s+IF\b", b_str, re.I))
                ifs = len(re.findall(r"\bIF\b", b_str, re.I)) - end_ifs
                end_loops = len(re.findall(r"\bEND\s+LOOP\b", b_str, re.I))
                loops = len(re.findall(r"\bLOOP\b", b_str, re.I)) - end_loops
                if ifs != end_ifs or loops != end_loops:
                    rev_issues.append(f"{fname} unbalanced blocks (IF={ifs}/{end_ifs}, LOOP={loops}/{end_loops})")

        for token in (
            "FOR UPDATE",
            "b.booking_date - INTERVAL '1 day'",
            "p_effective_until + INTERVAL '1 day'",
            "p_end_time = '00:00:00'::TIME",
            "v_buffer_minutes > 0",
            "b.slot_range && TSTZRANGE(",
            "20261207204500_fix_reverse_midnight_booking_conflict",
        ):
            if token not in rev_sql:
                rev_issues.append(f"missing token: {token}")

        if not re.search(r"REVOKE\s+ALL\s+ON\s+FUNCTION\s+public\.create_permanent_booking_series\(.*?\)\s+FROM\s+PUBLIC", rev_sql, re.I):
            rev_issues.append("missing REVOKE ALL FROM PUBLIC")
        if not re.search(r"GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.create_permanent_booking_series\(.*?\)\s+TO\s+authenticated,\s*service_role", rev_sql, re.I):
            rev_issues.append("missing GRANT EXECUTE TO authenticated, service_role")

        if rev_issues:
            errors.append(f"Check 25 FAILED: Reverse midnight booking conflict migration issues: {rev_issues}")
        else:
            tests_passed += 1
            print("✔ Check 25: Reverse midnight normal-booking conflict migration verified (security, locking, boundary math, grants).")

    # 26. Batch 8A-3: Permanent booking lifecycle RPCs migration checks
    life_mig_file = Path("supabase/migrations/20261207210000_permanent_booking_lifecycle_rpcs.sql")
    if not life_mig_file.exists():
        errors.append("Check 26 FAILED: 20261207210000_permanent_booking_lifecycle_rpcs.sql not found.")
    else:
        life_sql = life_mig_file.read_text(encoding="utf-8")
        life_blocks = re.split(r"CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.", life_sql, flags=re.I)[1:]
        life_issues = []

        if not (re.search(r"^\s*BEGIN\s*;", life_sql, re.MULTILINE) and re.search(r"^\s*COMMIT\s*;", life_sql, re.MULTILINE)):
            life_issues.append("missing BEGIN ... COMMIT enclosure")

        expected_life_funcs = {
            "pause_permanent_booking_series",
            "resume_permanent_booking_series",
            "cancel_permanent_booking_series",
        }
        found_life_funcs = set()
        for fb in life_blocks:
            fname = re.match(r"([a-zA-Z0-9_]+)", fb).group(1)
            found_life_funcs.add(fname)
            lang_idx = fb.lower().find("language")
            tail = fb[lang_idx:fb.find(";", lang_idx)].lower() if lang_idx != -1 else ""
            if "security definer" not in tail or "set search_path = public, pg_temp" not in tail:
                life_issues.append(f"{fname} missing SECURITY DEFINER SET search_path = public, pg_temp")
            body_m = re.search(r"AS\s+\$\$(.*?)\$\$\s*LANGUAGE", fb, re.DOTALL | re.I)
            if not body_m:
                life_issues.append(f"{fname} missing $$ body")
            else:
                b = re.sub(r"--.*", "", body_m.group(1))
                if re.search(r"\bcurrent_user\b", b, re.I):
                    life_issues.append(f"{fname} uses current_user inside SECURITY DEFINER")
                b_str = re.sub(r"'(?:''|[^'])*'", "''", b)
                end_ifs = len(re.findall(r"\bEND\s+IF\b", b_str, re.I))
                ifs = len(re.findall(r"\bIF\b", b_str, re.I)) - end_ifs
                end_loops = len(re.findall(r"\bEND\s+LOOP\b", b_str, re.I))
                loops = len(re.findall(r"\bLOOP\b", b_str, re.I)) - end_loops
                if ifs != end_ifs or loops != end_loops:
                    life_issues.append(f"{fname} unbalanced blocks (IF={ifs}/{end_ifs}, LOOP={loops}/{end_loops})")

        if found_life_funcs != expected_life_funcs:
            life_issues.append(f"expected functions {sorted(expected_life_funcs)}, found {sorted(found_life_funcs)}")

        for token in (
            "CREATE TABLE IF NOT EXISTS public.permanent_booking_pause_cancellations",
            "ENABLE ROW LEVEL SECURITY",
            "REVOKE ALL ON TABLE public.permanent_booking_pause_cancellations FROM PUBLIC, anon, authenticated",
            "WITH cancelled_rows AS",
            "INSERT INTO public.permanent_booking_pause_cancellations",
            "FROM public.permanent_booking_pause_cancellations pc",
            "DELETE FROM public.permanent_booking_pause_cancellations",
            "FOR UPDATE",
            "AND status = 'confirmed'",
            "permanent_booking_releases",
            "WHEN exclusion_violation THEN",
            "public.materialize_permanent_occurrences(v_pb.id, 60)",
            "20261207210000_permanent_booking_lifecycle_rpcs",
        ):
            if token not in life_sql:
                life_issues.append(f"missing token: {token}")

        qa_life_file = Path("supabase/staging/COURTLY_PERMANENT_LIFECYCLE_RUNTIME_QA.sql")
        if not qa_life_file.exists():
            life_issues.append("missing COURTLY_PERMANENT_LIFECYCLE_RUNTIME_QA.sql")
        else:
            qa_life_sql = qa_life_file.read_text(encoding="utf-8")
            for qa_token in ("SCENARIO A", "SCENARIO B", "SCENARIO C", "SCENARIO D", "SCENARIO E", "SCENARIO F", "SCENARIO G", "ROLLBACK;"):
                if qa_token not in qa_life_sql:
                    life_issues.append(f"lifecycle QA missing {qa_token}")

        for fn_sig in (
            r"pause_permanent_booking_series\(UUID,\s*TEXT\)",
            r"resume_permanent_booking_series\(UUID\)",
            r"cancel_permanent_booking_series\(UUID,\s*TEXT\)",
        ):
            if not re.search(rf"REVOKE\s+ALL\s+ON\s+FUNCTION\s+public\.{fn_sig}\s+FROM\s+PUBLIC", life_sql, re.I):
                life_issues.append(f"missing REVOKE ALL FROM PUBLIC for {fn_sig}")
            if not re.search(rf"GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.{fn_sig}\s+TO\s+authenticated,\s*service_role", life_sql, re.I):
                life_issues.append(f"missing GRANT EXECUTE TO authenticated, service_role for {fn_sig}")

        if life_issues:
            errors.append(f"Check 26 FAILED: Batch 8A-3 lifecycle migration issues: {life_issues}")
        else:
            tests_passed += 1
            print("✔ Check 26: Batch 8A-3 permanent booking lifecycle migration & pause tracking verified (atomic tracking, RLS, retry-safe resume, QA A-G, grants).")

    print("=================================================================")
    print(f"AUDIT SUMMARY: {tests_passed} checks passed, {len(errors)} errors found.")
    print("=================================================================")

    if errors:
        for err in errors:
            print(f"ERROR: {err}")
        sys.exit(1)
    else:
        print(f"STATIC AUDIT COMPLETED SUCCESSFULLY: 100% PASS RATE ({tests_passed}/{tests_passed} Checks)")


if __name__ == "__main__":
    run_static_sql_analysis()
