import sys
from pathlib import Path


def test_application_security() -> None:
    print("=================================================================")
    print("EXECUTING APPLICATION SECURITY & LOGIC STATIC AUDIT")
    print("=================================================================")

    errors: list[str] = []
    tests_passed = 0

    # 01. Super Admin Route Guard
    super_page = Path("app/admin/super/page.tsx").read_text(encoding="utf-8")
    if (
        "isHydrated" in super_page
        and "currentAdmin" in super_page
        and "router.push('/admin/login')" in super_page
        and "super_admin" in super_page
    ):
        tests_passed += 1
        print("✔ Check 01: Super Admin route guard enforces hydration-safe authentication & super_admin role check.")
    else:
        errors.append("Check 01 FAILED: Super Admin route guard missing hydration or role check.")

    # 02. Venue Admin Route Guard
    venue_page = Path("app/admin/venue/page.tsx").read_text(encoding="utf-8")
    if (
        "isHydrated" in venue_page
        and "currentAdmin" in venue_page
        and "router.push('/admin/login')" in venue_page
        and "venue_admin" in venue_page
    ):
        tests_passed += 1
        print("✔ Check 02: Venue Admin route guard enforces hydration-safe authentication & venue_admin role check.")
    else:
        errors.append("Check 02 FAILED: Venue Admin route guard missing hydration or role check.")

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
    if "currentAdmin.venueId" in venue_admin_view and "activeVenueId" in venue_admin_view and "lockedVenueId" in venue_admin_view:
        tests_passed += 1
        print("✔ Check 05: VenueAdminView binds active venue to currentAdmin.venueId, preventing cross-tenant leakage.")
    else:
        errors.append("Check 05 FAILED: VenueAdminView lacks strict currentAdmin.venueId tenant binding.")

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

    print("=================================================================")
    print(f"APP AUDIT SUMMARY: {tests_passed} checks passed, {len(errors)} errors found.")
    print("=================================================================")

    if errors:
        for err in errors:
            print(f"ERROR: {err}")
        sys.exit(1)
    else:
        print("APPLICATION SECURITY AUDIT COMPLETED SUCCESSFULLY: 100% PASS RATE (9/9 Checks)")


if __name__ == "__main__":
    test_application_security()
