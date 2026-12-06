import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { createAdminClient } from '@/lib/supabase/server';
import {
  isValidSriLankanMobile,
  normalizeSriLankanPhone,
  sendSmsNotification,
} from '@/lib/sms/sender';

export interface AvailabilitySlot {
  slotTime: string;
  endTime: string;
  isAvailable: boolean;
  sessionPrice: number;
}

export interface PriceCalculationResult {
  totalPrice: number;
  effectiveHourlyRate: number;
  durationHours: number;
}

export interface OtpRequestResult {
  success: boolean;
  expiresInSeconds?: number;
  message?: string;
  error?: string;
  statusCode?: number;
}

export interface OtpVerifyResult {
  success: boolean;
  verificationToken?: string;
  message?: string;
  error?: string;
  attemptsRemaining?: number;
}

export interface GuestBookingInput {
  facilityId: string;
  verificationToken: string;
  customerName: string;
  customerMobile: string;
  sport: string;
  bookingDate: string;
  startTime: string;
  endTime: string;
  notes?: string;
}

export interface GuestBookingConfirmation {
  id: string;
  bookingRef: string;
  venueId: string;
  facilityId: string;
  customerName: string;
  customerMobile: string;
  sport: string;
  bookingDate: string;
  startTime: string;
  endTime: string;
  durationHours: number;
  hourlyRate: number;
  totalPrice: number;
  status: string;
  paymentStatus: string;
  createdAt: string;
}

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE_REGEX = /^\d{4}-\d{2}-\d{2}$/;
const TIME_REGEX = /^(?:[01]\d|2[0-3]):(?:00|30)(?::00)?$/;
const OTP_REGEX = /^\d{6}$/;

export function isValidUuid(value: string): boolean {
  return UUID_REGEX.test(value.trim());
}

export function isValidBookingDate(value: string): boolean {
  return DATE_REGEX.test(value.trim());
}

export function isValidSlotTime(value: string): boolean {
  return TIME_REGEX.test(value.trim());
}

function normalizeSqlTime(value: string): string {
  const trimmed = value.trim();
  return trimmed.length === 5 ? `${trimmed}:00` : trimmed;
}

function createPublicBookingClient() {
  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const supabaseKey =
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ||
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

  if (!supabaseUrl) {
    throw new Error('Missing environment variable: NEXT_PUBLIC_SUPABASE_URL');
  }
  if (!supabaseKey) {
    throw new Error(
      'Missing environment variable: NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY or NEXT_PUBLIC_SUPABASE_ANON_KEY'
    );
  }

  return createClient(supabaseUrl, supabaseKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });
}

export async function getFacilitySlotAvailability(
  facilityId: string,
  date: string
): Promise<AvailabilitySlot[]> {
  if (!isValidUuid(facilityId)) {
    throw new Error('Invalid facilityId.');
  }
  if (!isValidBookingDate(date)) {
    throw new Error('Invalid date format. Expected YYYY-MM-DD.');
  }

  const supabase = createPublicBookingClient();
  const { data, error } = await supabase.rpc('get_facility_slot_availability', {
    p_facility_id: facilityId.trim(),
    p_date: date.trim(),
  });

  if (error) {
    throw new Error(error.message || 'Failed to retrieve slot availability.');
  }

  const rows = Array.isArray(data)
    ? (data as Array<{
        slot_time: string;
        end_time: string;
        is_available: boolean;
        session_price: number | string;
      }>)
    : [];

  return rows.map((row) => ({
    slotTime: String(row.slot_time),
    endTime: String(row.end_time),
    isAvailable: Boolean(row.is_available),
    sessionPrice: Number(row.session_price ?? 0),
  }));
}

function timeToMinutes(hhmm: string): number {
  const [hStr, mStr = '0'] = hhmm.trim().split(':');
  const h = Number(hStr);
  const m = Number(mStr);
  return h * 60 + m;
}

function getBookingDayType(bookingDate: string): 'weekday' | 'weekend' {
  const [y, m, d] = bookingDate.split('-').map(Number);
  const dow = new Date(Date.UTC(y, m - 1, d)).getUTCDay();
  return dow === 0 || dow === 6 ? 'weekend' : 'weekday';
}

export async function verifyFacilityPricingCoverage(
  supabase: SupabaseClient<Record<string, unknown>>,
  facilityId: string,
  bookingDate: string,
  startTime: string,
  endTime: string
): Promise<void> {
  const startMin = timeToMinutes(startTime);
  const rawEndMin = timeToMinutes(endTime);
  const endMin = rawEndMin === 0 ? 1440 : rawEndMin;

  if (endMin <= startMin) {
    throw new Error('End time must be after start time.');
  }

  const dayType = getBookingDayType(bookingDate);

  const [facRes, rulesRes] = await Promise.all([
    supabase
      .from('facilities')
      .select('id, is_active, venues!inner(is_active)')
      .eq('id', facilityId.trim())
      .maybeSingle<{ id: string; is_active: boolean; venues: { is_active: boolean } }>(),
    supabase
      .from('pricing_rules')
      .select('day_type, start_minutes, end_minutes')
      .eq('facility_id', facilityId.trim())
      .in('day_type', ['all', dayType])
      .returns<{ day_type: string; start_minutes: number; end_minutes: number }[]>(),
  ]);

  if (facRes.error) {
    throw new Error('Unable to verify facility pricing status.');
  }
  if (!facRes.data || !facRes.data.is_active || !facRes.data.venues?.is_active) {
    throw new Error('Facility is unavailable or inactive.');
  }

  if (rulesRes.error) {
    throw new Error('Unable to verify pricing rules for this facility.');
  }

  const rules = rulesRes.data ?? [];
  if (rules.length === 0) {
    throw new Error(
      'Pricing is not configured for this facility. Please add a pricing rule first.'
    );
  }

  for (let curr = startMin; curr < endMin; curr += 30) {
    const covered = rules.some(
      (r) => curr >= r.start_minutes && curr < r.end_minutes
    );
    if (!covered) {
      throw new Error(
        'Selected time window is not fully covered by an active pricing rule for this facility.'
      );
    }
  }
}

export async function calculateBookingPrice(
  facilityId: string,
  bookingDate: string,
  startTime: string,
  endTime: string
): Promise<PriceCalculationResult> {
  if (!isValidUuid(facilityId)) {
    throw new Error('Invalid facilityId.');
  }
  if (!isValidBookingDate(bookingDate)) {
    throw new Error('Invalid bookingDate format. Expected YYYY-MM-DD.');
  }
  if (!isValidSlotTime(startTime) || !isValidSlotTime(endTime)) {
    throw new Error('Start and end times must be aligned to 30-minute intervals (:00 or :30).');
  }

  const supabase = createPublicBookingClient();
  await verifyFacilityPricingCoverage(
    supabase as unknown as SupabaseClient<Record<string, unknown>>,
    facilityId,
    bookingDate.trim(),
    startTime,
    endTime
  );

  const { data, error } = await supabase.rpc('calculate_booking_price', {
    p_facility_id: facilityId.trim(),
    p_booking_date: bookingDate.trim(),
    p_start_time: normalizeSqlTime(startTime),
    p_end_time: normalizeSqlTime(endTime),
  });

  if (error) {
    throw new Error(error.message || 'Failed to calculate booking price.');
  }

  const row = Array.isArray(data)
    ? (data[0] as
        | {
            total_price: number | string;
            effective_hourly_rate: number | string;
            duration_hours: number | string;
          }
        | undefined)
    : undefined;

  if (!row) {
    throw new Error('Unable to calculate booking price for the selected slot.');
  }

  return {
    totalPrice: Number(row.total_price),
    effectiveHourlyRate: Number(row.effective_hourly_rate),
    durationHours: Number(row.duration_hours),
  };
}

interface AdminOtpDatabase {
  public: {
    Tables: Record<string, never>;
    Views: Record<string, never>;
    Functions: {
      issue_guest_booking_otp_for_sms: {
        Args: { p_phone: string };
        Returns: {
          success?: boolean;
          session_id?: string;
          otp_code?: string;
          expires_in_seconds?: number;
        };
      };
      invalidate_guest_otp_session: {
        Args: { p_session_id: string };
        Returns: boolean;
      };
    };
  };
}

export async function requestAndSendGuestOtp(
  rawPhone: string
): Promise<OtpRequestResult> {
  const normalizedPhone = normalizeSriLankanPhone(rawPhone);
  if (!isValidSriLankanMobile(normalizedPhone)) {
    return {
      success: false,
      error: 'Please enter a valid Sri Lankan mobile number (e.g., 0771234567 or +94771234567).',
      statusCode: 400,
    };
  }

  // Fail closed before issuing an OTP session if SMS gateway credentials or approved sender ID are missing
  const configuredSenderId = process.env.SMS_SENDER_ID?.trim();
  if (!configuredSenderId || configuredSenderId !== 'COURTLY') {
    return {
      success: false,
      error:
        'Customer OTP verification is temporarily unavailable until the approved COURTLY SMS sender ID is configured.',
      statusCode: 503,
    };
  }

  if (
    !process.env.SMS_GATEWAY_API_KEY?.trim() ||
    !process.env.SMS_GATEWAY_USER_ID?.trim()
  ) {
    return {
      success: false,
      error: 'SMS verification service is not configured on the server.',
      statusCode: 503,
    };
  }

  const adminClient = createAdminClient<AdminOtpDatabase>();
  const { data, error } = await adminClient.rpc('issue_guest_booking_otp_for_sms', {
    p_phone: normalizedPhone,
  });

  if (error) {
    const message = error.message || 'Failed to issue verification code.';
    const isRateLimit =
      message.includes('60 seconds') || message.includes('Too many OTP');
    return {
      success: false,
      error: message,
      statusCode: isRateLimit ? 429 : 400,
    };
  }

  const payload = (data ?? {}) as {
    success?: boolean;
    session_id?: string;
    otp_code?: string;
    expires_in_seconds?: number;
  };

  if (!payload.success || !payload.session_id || !payload.otp_code) {
    return {
      success: false,
      error: 'Unable to generate verification code.',
      statusCode: 500,
    };
  }

  const smsResult = await sendSmsNotification({
    recipientPhone: normalizedPhone,
    message: `Your Courtly booking verification code is ${payload.otp_code}. Valid for 10 minutes. Do not share this code.`,
  });

  if (!smsResult.success) {
    // Only invalidate the exact OTP session when Notify.lk definitively rejected
    // or returned an HTTP/config error. On timeout_uncertain, the SMS may still
    // arrive, so we keep the session active and do not blindly invalidate/resend.
    if (
      smsResult.status === 'rejected' ||
      smsResult.status === 'http_error' ||
      smsResult.status === 'config_error'
    ) {
      try {
        await adminClient.rpc('invalidate_guest_otp_session', {
          p_session_id: payload.session_id,
        });
      } catch {
        // Best-effort cleanup; never expose session IDs or internal errors.
      }

      return {
        success: false,
        error: 'Failed to send SMS verification code. Please try again shortly.',
        statusCode: 502,
      };
    }

    return {
      success: false,
      error:
        'SMS delivery status could not be confirmed immediately. If you receive your code shortly, you can still enter it; otherwise please wait 60 seconds before requesting a new code.',
      statusCode: 504,
    };
  }

  return {
    success: true,
    expiresInSeconds: payload.expires_in_seconds ?? 600,
    message: 'Verification code sent to your mobile number.',
    statusCode: 200,
  };
}

export async function verifyGuestOtp(
  rawPhone: string,
  rawOtpCode: string
): Promise<OtpVerifyResult> {
  const normalizedPhone = normalizeSriLankanPhone(rawPhone);
  const otpCode = rawOtpCode.trim();

  if (!isValidSriLankanMobile(normalizedPhone)) {
    return {
      success: false,
      error: 'Invalid Sri Lankan mobile number format.',
    };
  }

  if (!OTP_REGEX.test(otpCode)) {
    return {
      success: false,
      error: 'Please enter the 6-digit verification code.',
    };
  }

  const supabase = createPublicBookingClient();
  const { data, error } = await supabase.rpc('verify_guest_booking_otp', {
    p_phone: normalizedPhone,
    p_otp_code: otpCode,
  });

  if (error) {
    return {
      success: false,
      error: error.message || 'Verification failed.',
    };
  }

  const payload = (data ?? {}) as {
    success?: boolean;
    verification_token?: string;
    message?: string;
    error?: string;
    attempts_remaining?: number;
  };

  if (!payload.success || !payload.verification_token) {
    return {
      success: false,
      error: payload.error || 'Invalid or expired verification code.',
      attemptsRemaining: payload.attempts_remaining,
    };
  }

  return {
    success: true,
    verificationToken: String(payload.verification_token),
    message: payload.message || 'Mobile number verified successfully.',
  };
}

export async function createGuestBooking(
  input: GuestBookingInput
): Promise<GuestBookingConfirmation> {
  if (!isValidUuid(input.facilityId)) {
    throw new Error('Invalid facilityId.');
  }
  if (!isValidUuid(input.verificationToken)) {
    throw new Error('Invalid verification token.');
  }

  const customerName = input.customerName.trim();
  if (customerName.length < 2 || customerName.length > 120) {
    throw new Error('Customer name must be between 2 and 120 characters.');
  }

  const normalizedPhone = normalizeSriLankanPhone(input.customerMobile);
  if (!isValidSriLankanMobile(normalizedPhone)) {
    throw new Error('Valid Sri Lankan mobile number is required.');
  }

  const sport = input.sport.trim();
  if (!sport) {
    throw new Error('Sport selection is required.');
  }

  if (!isValidBookingDate(input.bookingDate)) {
    throw new Error('Invalid booking date. Expected YYYY-MM-DD.');
  }
  if (!isValidSlotTime(input.startTime) || !isValidSlotTime(input.endTime)) {
    throw new Error('Start and end times must be aligned to 30-minute intervals (:00 or :30).');
  }

  const trimmedNotes = input.notes?.trim() ?? '';
  if (trimmedNotes.length > 200) {
    throw new Error('Booking notes must be 200 characters or fewer.');
  }

  const supabase = createPublicBookingClient();
  await verifyFacilityPricingCoverage(
    supabase as unknown as SupabaseClient<Record<string, unknown>>,
    input.facilityId,
    input.bookingDate.trim(),
    input.startTime,
    input.endTime
  );

  const { data, error } = await supabase.rpc('create_guest_booking', {
    p_facility_id: input.facilityId.trim(),
    p_verification_token: input.verificationToken.trim(),
    p_customer_name: customerName,
    p_customer_mobile: normalizedPhone,
    p_sport: sport,
    p_booking_date: input.bookingDate.trim(),
    p_start_time: normalizeSqlTime(input.startTime),
    p_end_time: normalizeSqlTime(input.endTime),
    p_notes: trimmedNotes || null,
  });

  if (error) {
    throw new Error(error.message || 'Failed to create booking.');
  }

  const row = (data ?? {}) as Record<string, unknown>;
  if (!row.id || !row.booking_ref) {
    throw new Error('Unexpected booking response from database.');
  }

  return {
    id: String(row.id),
    bookingRef: String(row.booking_ref),
    venueId: String(row.venue_id),
    facilityId: String(row.facility_id),
    customerName: String(row.customer_name),
    customerMobile: String(row.customer_mobile),
    sport: String(row.sport),
    bookingDate: String(row.booking_date),
    startTime: String(row.start_time).slice(0, 5),
    endTime: String(row.end_time).slice(0, 5),
    durationHours: Number(row.duration_hours),
    hourlyRate: Number(row.hourly_rate),
    totalPrice: Number(row.total_price),
    status: String(row.status),
    paymentStatus: String(row.payment_status),
    createdAt: String(row.created_at),
  };
}
