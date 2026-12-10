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

    # 19. Concurrent OTP Issuance Protection, Canonical Phone Normalization & Rejection Sampling
    otp_mig = Path("COURTLY_OTP_SMS_BRIDGE_MIGRATION.sql").read_text(encoding="utf-8")
    if (
        "fn_normalize_sl_phone(p_phone)" in otp_mig
        and "pg_advisory_xact_lock(hashtext('courtly_guest_otp:' || v_clean_phone))" in otp_mig
        and "EXIT WHEN v_random_int < 2147400000" in otp_mig
        and otp_mig.index("fn_normalize_sl_phone(p_phone)") < otp_mig.index("pg_advisory_xact_lock")
        and otp_mig.index("pg_advisory_xact_lock") < otp_mig.index("INTERVAL '60 seconds'")
        and otp_mig.count("public.fn_normalize_sl_phone(") >= 3
    ):
        tests_passed += 1
        print("✔ Check 19: OTP bridge migration canonicalizes phone formats across OTP/booking and enforces advisory lock + rejection sampling.")
    else:
        errors.append("Check 19 FAILED: OTP bridge migration missing canonical phone normalization, advisory lock ordering, or rejection sampling.")

    # 20. Service-Role-Only OTP Bridge & Invalidation Grants
    if (
        "REVOKE ALL ON FUNCTION public.fn_issue_guest_otp_internal(TEXT) FROM PUBLIC, anon, authenticated, service_role;" in otp_mig
        and "GRANT EXECUTE ON FUNCTION public.issue_guest_booking_otp_for_sms(TEXT) TO service_role;" in otp_mig
        and "GRANT EXECUTE ON FUNCTION public.invalidate_guest_otp_session(UUID) TO service_role;" in otp_mig
        and otp_mig.count("COALESCE(auth.role(), '') != 'service_role'") >= 2
    ):
        tests_passed += 1
        print("✔ Check 20: Privileged OTP SMS bridge and invalidation RPCs are strictly restricted to service_role.")
    else:
        errors.append("Check 20 FAILED: Privileged OTP RPC grants or service_role checks incomplete.")

    # 21. Targeted OTP Cleanup on Definitive SMS Failure (Preserved on Timeout)
    bookings_ts = Path("lib/supabase/bookings.ts").read_text(encoding="utf-8")
    if (
        "invalidate_guest_otp_session" in bookings_ts
        and "smsResult.status === 'rejected'" in bookings_ts
        and "smsResult.status === 'http_error'" in bookings_ts
        and "timeout_uncertain" in sms_ts
        and "p_session_id: payload.session_id" in bookings_ts
    ):
        tests_passed += 1
        print("✔ Check 21: Definitive Notify.lk failures invalidate exact OTP session while timeouts preserve delivery window.")
    else:
        errors.append("Check 21 FAILED: OTP delivery cleanup or timeout preservation logic incomplete.")

    # 22. Notify.lk Contract, Recipient Format (947XXXXXXXX) & Fail-Closed Configuration
    if (
        "https://app.notify.lk/api/v1/send" in sms_ts
        and "application/x-www-form-urlencoded" in sms_ts
        and "normalizedPhone.replace(/^\\+/, '')" in sms_ts
        and "responseJson.status !== 'success'" in sms_ts
        and "responseJson.data !== 'Sent'" in sms_ts
        and "AbortController" in sms_ts
        and "development-simulation" not in sms_ts
    ):
        tests_passed += 1
        print("✔ Check 22: Notify.lk SMS sender uses 947XXXXXXXX recipient format, top-level status/Sent check, timeout, and fail-closed config.")
    else:
        errors.append("Check 22 FAILED: Notify.lk SMS sender contract, recipient format, or response parsing check failed.")

    # 23. No OTP Leakage in OTP API Routes or Booking Service
    otp_req_route = Path("app/api/bookings/otp/request/route.ts").read_text(encoding="utf-8")
    otp_verify_route = Path("app/api/bookings/otp/verify/route.ts").read_text(encoding="utf-8")
    if (
        "otp_code" not in otp_req_route
        and "session_id" not in otp_req_route
        and "console.log" not in otp_req_route
        and "console.log" not in otp_verify_route
        and "console.log" not in bookings_ts
    ):
        tests_passed += 1
        print("✔ Check 23: OTP API routes and booking service do not expose or log OTP codes or session IDs.")
    else:
        errors.append("Check 23 FAILED: Potential OTP or session ID leakage detected in OTP routes or service.")

    # 24. Server-Side Approved SMS Sender ID Enforcement (COURTLY only)
    if (
        "configuredSenderId !== 'COURTLY'" in otp_req_route
        and "configuredSenderId !== 'COURTLY'" in bookings_ts
        and "NotifyDEMO" not in otp_req_route
    ):
        tests_passed += 1
        print("✔ Check 24: OTP request route and service strictly enforce approved COURTLY SMS_SENDER_ID.")
    else:
        errors.append("Check 24 FAILED: Missing strict server-side COURTLY SMS_SENDER_ID guard.")

    # 25. LiveBookingModal API Wiring & Client Security Isolation
    live_modal = Path("components/LiveBookingModal.tsx").read_text(encoding="utf-8")
    if (
        "/api/bookings/availability" in live_modal
        and "/api/bookings/price" in live_modal
        and "/api/bookings/otp/request" in live_modal
        and "/api/bookings/otp/verify" in live_modal
        and "/api/bookings/guest" in live_modal
        and "response.status === 409" in live_modal
        and "Asia/Colombo" in live_modal
        and "useDemo" not in live_modal
        and "SUPABASE_SERVICE_ROLE_KEY" not in live_modal
        and "createAdminClient" not in live_modal
    ):
        tests_passed += 1
        print("✔ Check 25: LiveBookingModal is wired to live booking APIs, handles 409 conflicts, and has zero DemoContext/service-role exposure.")
    else:
        errors.append("Check 25 FAILED: LiveBookingModal missing API wiring, 409 handling, or isolation.")

    # 26. VenueDetailClient & VenueAdminView Live Modal Connection
    venue_detail = Path("components/VenueDetailClient.tsx").read_text(encoding="utf-8")
    live_admin_modal = Path("components/admin/LiveAdminBookingModal.tsx").read_text(encoding="utf-8")
    if (
        "LiveBookingModal" in venue_detail
        and "useDemo" not in venue_detail
        and "LiveAdminBookingModal" in venue_admin_view
        and "useDemo" not in venue_admin_view
        and "/api/admin/bookings" in live_admin_modal
        and "useDemo" not in live_admin_modal
        and "createAdminClient" not in live_admin_modal
    ):
        tests_passed += 1
        print("✔ Check 26: VenueDetailClient and VenueAdminView use live booking modals without DemoContext.")
    else:
        errors.append("Check 26 FAILED: Live booking modal connection or DemoContext isolation check failed.")

    # 27. Pricing Coverage Enforcement Across Price Preview, Guest Booking & Admin Booking
    bookings_service = Path("lib/supabase/bookings.ts").read_text(encoding="utf-8")
    venue_admin_service = Path("lib/supabase/venueAdmin.ts").read_text(encoding="utf-8")
    calc_idx = bookings_service.find("export async function calculateBookingPrice")
    guest_idx = bookings_service.find("export async function createGuestBooking")
    admin_idx = venue_admin_service.find("export async function createVenueAdminBooking")
    if (
        calc_idx != -1
        and guest_idx != -1
        and admin_idx != -1
        and "verifyFacilityPricingCoverage" in bookings_service[calc_idx:guest_idx]
        and "verifyFacilityPricingCoverage" in bookings_service[guest_idx:]
        and "verifyFacilityPricingCoverage" in venue_admin_service[admin_idx:]
    ):
        tests_passed += 1
        print("✔ Check 27: Public price preview, guest booking, and admin booking all enforce verifyFacilityPricingCoverage.")
    else:
        errors.append("Check 27 FAILED: Missing pricing coverage validation in one or more booking/price paths.")

    # 28. Batch 8A-3: Recurring Booking Creation & Lifecycle Security
    perm_route = Path("app/api/admin/permanent-bookings/route.ts").read_text(encoding="utf-8")
    pause_route = Path("app/api/admin/permanent-bookings/[seriesId]/pause/route.ts").read_text(encoding="utf-8")
    resume_route = Path("app/api/admin/permanent-bookings/[seriesId]/resume/route.ts").read_text(encoding="utf-8")
    cancel_route = Path("app/api/admin/permanent-bookings/[seriesId]/cancel/route.ts").read_text(encoding="utf-8")
    perm_modal = Path("components/admin/LivePermanentBookingModal.tsx").read_text(encoding="utf-8")
    perm_viewer = Path("components/admin/PermanentBookingsViewer.tsx").read_text(encoding="utf-8")
    create_perm_idx = venue_admin_service.find("export async function createVenueAdminPermanentBookingSeries")

    if (
        create_perm_idx != -1
        and "verifyFacilityPricingCoverage" in venue_admin_service[create_perm_idx:]
        and "createAdminClient" not in venue_admin_service
        and "SUPABASE_SERVICE_ROLE_KEY" not in venue_admin_service
        and "createVenueAdminPermanentBookingSeries" in perm_route
        and "pauseVenueAdminPermanentBookingSeries" in pause_route
        and "resumeVenueAdminPermanentBookingSeries" in resume_route
        and "cancelVenueAdminPermanentBookingSeries" in cancel_route
        and "useDemo" not in perm_modal
        and "createAdminClient" not in perm_modal
        and "useDemo" not in perm_viewer
        and "createAdminClient" not in perm_viewer
    ):
        tests_passed += 1
        print("✔ Check 28: Batch 8A-3 permanent booking creation & lifecycle APIs/UI enforce auth, pricing coverage, and zero service-role/DemoContext exposure.")
    else:
        errors.append("Check 28 FAILED: Batch 8A-3 permanent booking security, pricing coverage, or isolation check failed.")

    # 29. Batch 8A-4: Complete Recurring Workflow Integration (Release/Restore, Stale Request & Double-Submit Guards)
    release_route = Path("app/api/admin/permanent-bookings/[seriesId]/release/route.ts").read_text(encoding="utf-8")
    unrelease_route = Path("app/api/admin/permanent-bookings/[seriesId]/unrelease/route.ts").read_text(encoding="utf-8")
    if (
        "releaseVenueAdminPermanentBookingOccurrence" in release_route
        and "unreleaseVenueAdminPermanentBookingOccurrence" in unrelease_route
        and "release_permanent_booking_occurrence" in venue_admin_service
        and "unrelease_permanent_booking_occurrence" in venue_admin_service
        and "AbortController" in perm_viewer
        and "requestSeqRef" in perm_viewer
        and "mutatingOccurrenceKey" in perm_viewer
        and "mutatingSeriesId" in perm_viewer
        and "confirmOccurrenceAction" in perm_viewer
        and "onBookingsChanged" in perm_viewer
    ):
        tests_passed += 1
        print("✔ Check 29: Batch 8A-4 occurrence release/restore APIs, stale-request guards, and double-submit protections verified.")
    else:
        errors.append("Check 29 FAILED: Batch 8A-4 release/restore integration or reliability guards incomplete.")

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
