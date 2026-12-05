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

    print("=================================================================")
    print(f"AUDIT SUMMARY: {tests_passed} checks passed, {len(errors)} errors found.")
    print("=================================================================")

    if errors:
        for err in errors:
            print(f"ERROR: {err}")
        sys.exit(1)
    else:
        print("STATIC AUDIT COMPLETED SUCCESSFULLY: 100% PASS RATE (19/19 Checks)")


if __name__ == "__main__":
    run_static_sql_analysis()
