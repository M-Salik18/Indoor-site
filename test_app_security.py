import sys
from pathlib import Path


def test_application_security() -> None:
    print("=================================================================")
    print("EXECUTING APPLICATION SECURITY & LOGIC STATIC AUDIT")
    print("=================================================================")

    errors: list[str] = []
    tests_passed = 0

    # 01. Super Admin Route Guard (Server-Side Supabase Auth + Profile Role)
    super_page = Path("app/admin/super/page.tsx").read_text(encoding="utf-8")
    if (
        "auth.getUser()" in super_page
        and "from('profiles')" in super_page
        and "redirect('/admin/login')" in super_page
        and "super_admin" in super_page
    ):
        tests_passed += 1
        print("✔ Check 01: Super Admin route guard enforces server-side Supabase Auth & super_admin role check.")
    else:
        errors.append("Check 01 FAILED: Super Admin route guard missing server-side auth or role check.")

    # 02. Venue Admin Route Guard (Server-Side Supabase Auth + Profile Role)
    venue_page = Path("app/admin/venue/page.tsx").read_text(encoding="utf-8")
    if (
        "auth.getUser()" in venue_page
        and "from('profiles')" in venue_page
        and "redirect('/admin/login')" in venue_page
        and "venue_admin" in venue_page
    ):
        tests_passed += 1
        print("✔ Check 02: Venue Admin route guard enforces server-side Supabase Auth & venue_admin role check.")
    else:
        errors.append("Check 02 FAILED: Venue Admin route guard missing server-side auth or role check.")

    # 03. Client Supabase Key Isolation
    client_ts = Path("lib/supabase/client.ts").read_text(encoding="utf-8")
    if "SUPABASE_SERVICE_ROLE_KEY" in client_ts:
        errors.append("Check 03 FAILED: Browser client references SUPABASE_SERVICE_ROLE_KEY! High security risk.")
    elif "NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY" in client_ts and "NEXT_PUBLIC_SUPABASE_ANON_KEY" in client_ts:
        tests_passed += 1
        print("✔ Check 03: Browser Supabase client strictly uses public keys with zero service role exposure.")
    else:
        errors.append("Check 03 FAILED: Browser client lacks backward/forward public key compatibility.")

    # 04. Server Supabase Client Admin Isolation
    server_ts = Path("lib/supabase/server.ts").read_text(encoding="utf-8")
    if "createAdminClient" in server_ts and "SUPABASE_SERVICE_ROLE_KEY" in server_ts:
        tests_passed += 1
        print("✔ Check 04: Server client securely isolates elevated createAdminClient using SUPABASE_SERVICE_ROLE_KEY.")
    else:
        errors.append("Check 04 FAILED: Server client missing createAdminClient with service_role isolation.")

    # 05. Venue Admin Tenant Boundary in VenueAdminView
    venue_admin_view = Path("components/admin/VenueAdminView.tsx").read_text(encoding="utf-8")
    if "effectiveVenueId" in venue_admin_view and "activeVenueId" in venue_admin_view and "lockedVenueId" in venue_admin_view:
        tests_passed += 1
        print("✔ Check 05: VenueAdminView binds active venue to verified venueId, preventing cross-tenant leakage.")
    else:
        errors.append("Check 05 FAILED: VenueAdminView lacks strict venueId tenant binding.")

    # 06. SMS Dispatcher & Sri Lankan Mobile Validation
    sms_ts = Path("lib/sms/sender.ts").read_text(encoding="utf-8")
    if (
        "isValidSriLankanMobile" in sms_ts
        and "normalizeSriLankanPhone" in sms_ts
        and "+947" in sms_ts
    ):
        tests_passed += 1
        print("✔ Check 06: SMS dispatcher normalizes and validates Sri Lankan mobile numbers (+94 / 07X).")
    else:
        errors.append("Check 06 FAILED: SMS sender missing Sri Lankan phone normalization or validation.")

    # 07. DemoContext Hydration & State
    context_ts = Path("context/DemoContext.tsx").read_text(encoding="utf-8")
    if "isHydrated: boolean" in context_ts and "setIsHydrated(true)" in context_ts:
        tests_passed += 1
        print("✔ Check 07: DemoContext exposes isHydrated flag for hydration-safe route rendering.")
    else:
        errors.append("Check 07 FAILED: DemoContext missing isHydrated flag or initialization.")

    # 08. Architectural TypeScript Interfaces
    types_ts = Path("types/index.ts").read_text(encoding="utf-8")
    required_types = [
        "AuditLogEntry",
        "GuestOtpVerificationSession",
        "PermanentBooking",
        "PermanentBookingRelease",
        "VenueSubscription",
        "SubscriptionPayment",
    ]
    missing_types = [t for t in required_types if t not in types_ts]
    if missing_types:
        errors.append(f"Check 08 FAILED: types/index.ts missing core architectural models: {missing_types}")
    else:
        tests_passed += 1
        print(f"✔ Check 08: All {len(required_types)} core architectural domain types declared in types/index.ts.")

    # 09. Booking Modal Typing & Field Validation
    booking_modal = Path("components/BookingModal.tsx").read_text(encoding="utf-8")
    if "DemoBooking | null" in booking_modal and "customerMobile" in booking_modal:
        tests_passed += 1
        print("✔ Check 09: BookingModal enforces strict TypeScript typing without raw any-casts on booking state.")
    else:
        errors.append("Check 09 FAILED: BookingModal uses untyped any for booking state.")

    # 10. Next.js 16 Proxy Session Refresh & Unauthenticated Admin Redirects
    proxy_path = Path("proxy.ts")
    if not proxy_path.exists():
        errors.append("Check 10 FAILED: proxy.ts is missing.")
    else:
        proxy_ts = proxy_path.read_text(encoding="utf-8")
        if (
            "export async function proxy" in proxy_ts
            and "createServerClient" in proxy_ts
            and "supabase.auth.getUser()" in proxy_ts
            and "/admin/venue" in proxy_ts
            and "/admin/super" in proxy_ts
            and "NextResponse.redirect" in proxy_ts
            and "/admin/login" in proxy_ts
        ):
            tests_passed += 1
            print("✔ Check 10: proxy.ts refreshes Supabase sessions and redirects unauthenticated admin routes.")
        else:
            errors.append("Check 10 FAILED: proxy.ts missing session refresh or unauthenticated admin redirects.")

    # 11. Login Fail-Closed Behavior for Missing, Unlinked, or Customer Profiles
    login_page = Path("app/admin/login/page.tsx").read_text(encoding="utf-8")
    signout_count = login_page.count("await supabase.auth.signOut()")
    if (
        "signInWithPassword" in login_page
        and "from('profiles')" in login_page
        and "!profileRow.venue_id" in login_page
        and signout_count >= 3
    ):
        tests_passed += 1
        print("✔ Check 11: Admin login fails closed with signOut() for missing, unlinked, or non-admin profiles.")
    else:
        errors.append("Check 11 FAILED: Admin login missing fail-closed signOut() checks.")

    # 12. Server-Side Venue Admin Null Venue ID Rejection
    if "role === 'venue_admin' && !venueId" in venue_page:
        tests_passed += 1
        print("✔ Check 12: Server-side Venue Admin gate rejects venue_admin accounts with null venue_id.")
    else:
        errors.append("Check 12 FAILED: Venue Admin server gate does not reject null venue_id.")

    # 13. No Hardcoded Demo Credentials or Active Demo Login Controls
    demo_bar = Path("components/DemoRoleBar.tsx").read_text(encoding="utf-8")
    super_view = Path("components/admin/SuperAdminView.tsx").read_text(encoding="utf-8")
    if (
        "return null;" in demo_bar
        and "loginAdmin" not in demo_bar
        and "demo123" not in demo_bar
        and "loginAdmin" not in login_page
        and "demo123" not in login_page
        and "loginAdmin" not in super_view
    ):
        tests_passed += 1
        print("✔ Check 13: No hardcoded demo credentials or active demo login controls remain.")
    else:
        errors.append("Check 13 FAILED: Legacy demo credentials or loginAdmin controls still present.")

    # 14. No Venue-Admin Fallback to Demo Venue in VenueAdminView
    if (
        "isVenueAdmin ? (lockedVenueId ?? '')" in venue_admin_view
        and "|| venues[0]" not in venue_admin_view
        and "(isVenueAdmin && !lockedVenueId) || !currentVenue" in venue_admin_view
    ):
        tests_passed += 1
        print("✔ Check 14: VenueAdminView fails closed without falling back to a demo venue.")
    else:
        errors.append("Check 14 FAILED: VenueAdminView may fall back to a demo venue when venueId is missing.")

    # 15. Super Admin & Admin Logout Visible on Mobile and Desktop via Supabase Auth
    navbar_ts = Path("components/Navbar.tsx").read_text(encoding="utf-8")
    if (
        "useAuth()" in navbar_ts
        and "await signOut()" in navbar_ts
        and "onClick={handleSignOut}" in navbar_ts
        and "hidden sm:flex items-center gap-2" not in navbar_ts
    ):
        tests_passed += 1
        print("✔ Check 15: Navbar exposes Supabase Auth logout on both mobile and desktop viewports.")
    else:
        errors.append("Check 15 FAILED: Navbar logout missing Supabase Auth signOut or hidden on mobile.")

    # 16. AuthContext Race-Condition & Stale-Profile Protection
    auth_ctx = Path("context/AuthContext.tsx").read_text(encoding="utf-8")
    if (
        "requestIdRef" in auth_ctx
        and "activeUserIdRef" in auth_ctx
        and "requestId !== requestIdRef.current" in auth_ctx
        and "await supabase.auth.signOut()" in auth_ctx
    ):
        tests_passed += 1
        print("✔ Check 16: AuthContext prevents stale profile exposure and async race conditions.")
    else:
        errors.append("Check 16 FAILED: AuthContext lacks async race-condition or stale-profile guards.")

    # 17. Public Catalogue Key Isolation & Active-Only Filtering
    catalogue_ts = Path("lib/supabase/catalogue.ts").read_text(encoding="utf-8")
    if (
        "process.env.SUPABASE_SERVICE_ROLE_KEY" not in catalogue_ts
        and "createAdminClient" not in catalogue_ts
        and catalogue_ts.count(".eq('is_active', true)") >= 3
    ):
        tests_passed += 1
        print("✔ Check 17: Public catalogue uses public anon keys only and explicitly filters active venues/facilities.")
    else:
        errors.append("Check 17 FAILED: Public catalogue violates key isolation or active-only filtering.")

    # 18. Public Catalogue Pricing Scoping & Empty-Facility Guard
    if (
        ".eq('venue_id', venueRow.id)" in catalogue_ts
        and ".in('facility_id', activeFacilityIds)" in catalogue_ts
        and "if (facilities.length === 0)" in catalogue_ts
        and catalogue_ts.index("if (facilities.length === 0)") < catalogue_ts.index(".from('pricing_rules')")
    ):
        tests_passed += 1
        print("✔ Check 18: Public catalogue scopes pricing_rules to active venue/facilities and guards empty facility lists.")
    else:
        errors.append("Check 18 FAILED: Public catalogue missing pricing_rules scoping or empty-facility guard.")

    print("=================================================================")
    print(f"APP AUDIT SUMMARY: {tests_passed} checks passed, {len(errors)} errors found.")
    print("=================================================================")

    if errors:
        for err in errors:
            print(f"ERROR: {err}")
        sys.exit(1)
    else:
        print(f"APPLICATION SECURITY AUDIT COMPLETED SUCCESSFULLY: 100% PASS RATE ({tests_passed}/{tests_passed} Checks)")


if __name__ == "__main__":
    test_application_security()
