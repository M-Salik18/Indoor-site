import { createClient } from '@/lib/supabase/server';
import {
  isValidBookingDate,
  isValidSlotTime,
  isValidUuid,
  verifyFacilityPricingCoverage,
} from '@/lib/supabase/bookings';
import {
  isValidSriLankanMobile,
  normalizeSriLankanPhone,
} from '@/lib/sms/sender';
import {
  mapFacilityRow,
  mapPricingRuleRow,
  mapVenueRow,
  type FacilityRow,
  type PricingRuleRow,
  type VenueRow,
} from '@/lib/supabase/mappers';
import type {
  BookingStatus,
  DayType,
  DemoBooking,
  DistrictType,
  Facility,
  PaymentCollectionStatus,
  PricingRule,
  SportType,
  Venue,
  VenueSubscription,
} from '@/types';

export interface AdminVenueOption {
  id: string;
  name: string;
  district: string;
}

export interface VenueAdminDashboardData {
  venue: Venue | null;
  availableVenues: AdminVenueOption[];
  facilities: Facility[];
  pricingRules: PricingRule[];
  bookings: DemoBooking[];
  subscription: VenueSubscription | null;
}

interface ProfileAuthRow {
  id: string;
  full_name: string | null;
  phone: string | null;
  role: string;
  venue_id: string | null;
}

interface BookingDbRow {
  id: string;
  booking_ref: string;
  venue_id: string;
  facility_id: string;
  customer_name: string;
  customer_mobile: string;
  sport: string;
  booking_date: string;
  start_time: string;
  end_time: string;
  duration_hours: number | string;
  hourly_rate: number | string;
  total_price: number | string;
  status: string;
  payment_status: string;
  created_at: string;
  payment_collected_at: string | null;
  notes: string | null;
}

interface SubscriptionDbRow {
  id: string;
  venue_id: string;
  plan_name: string;
  monthly_price: number | string;
  status: string;
  current_period_start: string;
  current_period_end: string;
  next_billing_date: string;
  grace_period_until: string | null;
}

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function normalizeBookingStatus(status: string): BookingStatus {
  if (
    status === 'confirmed' ||
    status === 'completed' ||
    status === 'cancelled' ||
    status === 'no-show'
  ) {
    return status;
  }
  return 'cancelled';
}

function normalizePaymentStatus(status: string): PaymentCollectionStatus {
  return status === 'collected_at_venue'
    ? 'collected_at_venue'
    : 'pending_at_venue';
}

function normalizeSubscriptionStatus(
  status: string
): VenueSubscription['status'] {
  if (
    status === 'active' ||
    status === 'past_due' ||
    status === 'suspended' ||
    status === 'trialing'
  ) {
    return status;
  }
  return 'active';
}

export class VenueAdminAuthError extends Error {
  statusCode: number;
  constructor(message: string, statusCode = 403) {
    super(message);
    this.statusCode = statusCode;
  }
}

export class VenueAdminMutationError extends Error {
  statusCode: number;
  constructor(message: string, statusCode = 400) {
    super(message);
    this.statusCode = statusCode;
  }
}

async function requireAuthenticatedAdmin() {
  const supabase = await createClient();

  const {
    data: { user },
    error: userError,
  } = await supabase.auth.getUser();

  if (userError || !user) {
    throw new VenueAdminAuthError('Authentication required.', 401);
  }

  const { data: profile, error: profileError } = await supabase
    .from('profiles')
    .select('id, full_name, phone, role, venue_id')
    .eq('id', user.id)
    .maybeSingle<ProfileAuthRow>();

  if (profileError || !profile) {
    throw new VenueAdminAuthError('Administrator profile not found.', 403);
  }

  if (profile.role !== 'venue_admin' && profile.role !== 'super_admin') {
    throw new VenueAdminAuthError('Unauthorized role.', 403);
  }

  if (profile.role === 'venue_admin' && !profile.venue_id) {
    throw new VenueAdminAuthError(
      'Venue administrator account is not linked to a venue.',
      403
    );
  }

  return { supabase, user, profile };
}

function mapBookingMutationRpcError(
  operation:
    | 'admin_update_booking_status'
    | 'cancel_booking'
    | 'admin_collect_booking_payment',
  error: { message: string; code?: string }
): VenueAdminMutationError {
  const normalized = (error.message || '').trim();
  const lower = normalized.toLowerCase();

  if (lower.includes('not found')) {
    return new VenueAdminMutationError('Booking not found.', 404);
  }
  if (
    lower.includes('access denied') ||
    lower.includes('tenant violation') ||
    lower.includes('do not have permission')
  ) {
    return new VenueAdminMutationError(normalized, 403);
  }
  if (
    lower.includes('cannot change status') ||
    lower.includes('cannot cancel') ||
    lower.includes('cannot collect') ||
    lower.includes('invalid status transition') ||
    lower.includes('already started')
  ) {
    return new VenueAdminMutationError(normalized, 409);
  }

  console.error('[venue-admin-booking] Unexpected RPC error', {
    operation,
    code: error.code ?? 'unknown',
    message: normalized || 'Unknown database error',
  });

  return new VenueAdminMutationError(
    'Unable to update booking status due to an unexpected server error.',
    500
  );
}

/**
 * Fetches live Venue Admin dashboard data using the authenticated user's
 * Supabase SSR client (preserving auth.uid() and RLS).
 * - venue_admin: strictly locked to profile.venue_id (ignores requestedVenueId).
 * - super_admin: may pass requestedVenueId (validated against public.venues).
 */
export async function getVenueAdminDashboardData(
  requestedVenueId?: string | null
): Promise<VenueAdminDashboardData> {
  const supabase = await createClient();

  const {
    data: { user },
    error: userError,
  } = await supabase.auth.getUser();

  if (userError || !user) {
    throw new VenueAdminAuthError('Authentication required.', 401);
  }

  const { data: profile, error: profileError } = await supabase
    .from('profiles')
    .select('id, full_name, phone, role, venue_id')
    .eq('id', user.id)
    .maybeSingle<ProfileAuthRow>();

  if (profileError || !profile) {
    throw new VenueAdminAuthError('Administrator profile not found.', 403);
  }

  if (profile.role !== 'venue_admin' && profile.role !== 'super_admin') {
    throw new VenueAdminAuthError('Unauthorized role.', 403);
  }

  let targetVenueId: string | null = null;
  let availableVenues: AdminVenueOption[] = [];

  if (profile.role === 'venue_admin') {
    if (!profile.venue_id) {
      throw new VenueAdminAuthError(
        'Venue administrator account is not linked to a venue.',
        403
      );
    }
    targetVenueId = String(profile.venue_id);
  } else {
    const { data: venueOptions, error: venuesListError } = await supabase
      .from('venues')
      .select('id, name, district')
      .order('name', { ascending: true })
      .returns<AdminVenueOption[]>();

    if (venuesListError) {
      throw new Error(`Failed to load venues: ${venuesListError.message}`);
    }

    availableVenues = venueOptions ?? [];

    if (requestedVenueId && requestedVenueId.trim()) {
      const trimmed = requestedVenueId.trim();
      if (!UUID_REGEX.test(trimmed)) {
        throw new VenueAdminAuthError('Invalid venueId parameter.', 400);
      }
      const matched = availableVenues.find((v) => v.id === trimmed);
      if (!matched) {
        throw new VenueAdminAuthError('Requested venue not found.', 404);
      }
      targetVenueId = matched.id;
    } else {
      targetVenueId = availableVenues[0]?.id ?? null;
    }
  }

  if (!targetVenueId) {
    return {
      venue: null,
      availableVenues,
      facilities: [],
      pricingRules: [],
      bookings: [],
      subscription: null,
    };
  }

  const [
    venueRes,
    facilitiesRes,
    pricingRulesRes,
    bookingsRes,
    subscriptionRes,
  ] = await Promise.all([
    supabase
      .from('venues')
      .select(
        'id, name, slug, district, city, address, phone, email, description, hero_image, gallery_images, sports_offered, rating, review_count, opening_time, closing_time, opening_hours, opening_days, amenities, starting_price_per_hour, is_active'
      )
      .eq('id', targetVenueId)
      .maybeSingle<VenueRow>(),
    supabase
      .from('facilities')
      .select(
        'id, venue_id, name, sports, slot_duration_minutes, buffer_minutes, surface_type, features, is_active'
      )
      .eq('venue_id', targetVenueId)
      .order('name', { ascending: true })
      .returns<FacilityRow[]>(),
    supabase
      .from('pricing_rules')
      .select(
        'id, venue_id, facility_id, day_type, start_time, end_time, price_per_hour'
      )
      .eq('venue_id', targetVenueId)
      .order('day_type', { ascending: true })
      .order('start_time', { ascending: true })
      .returns<PricingRuleRow[]>(),
    supabase
      .from('bookings')
      .select(
        'id, booking_ref, venue_id, facility_id, customer_name, customer_mobile, sport, booking_date, start_time, end_time, duration_hours, hourly_rate, total_price, status, payment_status, created_at, payment_collected_at, notes'
      )
      .eq('venue_id', targetVenueId)
      .order('booking_date', { ascending: false })
      .order('start_time', { ascending: false })
      .returns<BookingDbRow[]>(),
    supabase
      .from('venue_subscriptions')
      .select(
        'id, venue_id, plan_name, monthly_price, status, current_period_start, current_period_end, next_billing_date, grace_period_until'
      )
      .eq('venue_id', targetVenueId)
      .maybeSingle<SubscriptionDbRow>(),
  ]);

  if (venueRes.error) {
    throw new Error(`Failed to load venue: ${venueRes.error.message}`);
  }
  if (facilitiesRes.error) {
    throw new Error(
      `Failed to load facilities: ${facilitiesRes.error.message}`
    );
  }
  if (pricingRulesRes.error) {
    throw new Error(
      `Failed to load pricing rules: ${pricingRulesRes.error.message}`
    );
  }
  if (bookingsRes.error) {
    throw new Error(`Failed to load bookings: ${bookingsRes.error.message}`);
  }
  if (subscriptionRes.error) {
    throw new Error(
      `Failed to load subscription: ${subscriptionRes.error.message}`
    );
  }

  const venue = venueRes.data ? mapVenueRow(venueRes.data) : null;
  if (profile.role === 'venue_admin' && venue && availableVenues.length === 0) {
    availableVenues = [
      { id: venue.id, name: venue.name, district: venue.district },
    ];
  }

  const facilities = (facilitiesRes.data ?? []).map(mapFacilityRow);
  const pricingRules = (pricingRulesRes.data ?? []).map(mapPricingRuleRow);
  const facilityNameById = new Map(facilities.map((f) => [f.id, f.name]));

  const bookings: DemoBooking[] = (bookingsRes.data ?? []).map((b) => ({
    id: b.id,
    bookingRef: b.booking_ref,
    venueId: b.venue_id,
    venueName: venue?.name ?? 'Venue',
    facilityId: b.facility_id,
    facilityName: facilityNameById.get(b.facility_id) ?? 'Facility',
    sport: b.sport as SportType,
    date: b.booking_date,
    startTime: String(b.start_time).slice(0, 5),
    endTime: String(b.end_time).slice(0, 5),
    durationHours: Number(b.duration_hours),
    hourlyRate: Number(b.hourly_rate),
    totalPrice: Number(b.total_price),
    customerName: b.customer_name,
    customerMobile: b.customer_mobile,
    status: normalizeBookingStatus(b.status),
    paymentStatus: normalizePaymentStatus(b.payment_status),
    createdAt: b.created_at,
    paymentCollectedAt: b.payment_collected_at ?? undefined,
    notes: b.notes ?? undefined,
  }));

  const subscription: VenueSubscription | null = subscriptionRes.data
    ? {
        id: subscriptionRes.data.id,
        venueId: subscriptionRes.data.venue_id,
        planName: subscriptionRes.data.plan_name,
        monthlyPrice: Number(subscriptionRes.data.monthly_price),
        status: normalizeSubscriptionStatus(subscriptionRes.data.status),
        currentPeriodStart: subscriptionRes.data.current_period_start,
        currentPeriodEnd: subscriptionRes.data.current_period_end,
        nextBillingDate: subscriptionRes.data.next_billing_date,
        gracePeriodUntil:
          subscriptionRes.data.grace_period_until ?? undefined,
      }
    : null;

  return {
    venue,
    availableVenues,
    facilities,
    pricingRules,
    bookings,
    subscription,
  };
}

export type AdminMutableBookingStatus = 'completed' | 'no-show';

export interface BookingMutationResult {
  id: string;
  bookingRef: string;
  status: BookingStatus;
  venueId: string;
}

function parseRpcBookingResult(data: unknown): BookingMutationResult {
  const row = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;

  if (!row.id || !row.status) {
    throw new VenueAdminMutationError(
      'Unexpected response from booking status update.',
      500
    );
  }

  return {
    id: String(row.id),
    bookingRef: String(row.booking_ref ?? ''),
    status: normalizeBookingStatus(String(row.status)),
    venueId: String(row.venue_id ?? ''),
  };
}

type BookingRpcInvoker = (
  fn:
    | 'admin_update_booking_status'
    | 'cancel_booking'
    | 'create_admin_booking'
    | 'admin_collect_booking_payment',
  args: Record<string, unknown>
) => Promise<{ data: unknown; error: { message: string; code?: string } | null }>;

export type AdminBookingSource = 'venue_admin_walkin' | 'venue_admin_phone';

export interface CreateAdminBookingInput {
  facilityId: string;
  customerName: string;
  customerMobile: string;
  sport: string;
  bookingDate: string;
  startTime: string;
  endTime: string;
  bookingSource?: AdminBookingSource;
  notes?: string;
}

export interface CreatedAdminBooking {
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
  status: BookingStatus;
  paymentStatus: PaymentCollectionStatus;
  createdAt: string;
  notes?: string;
}

function normalizeSqlTime(value: string): string {
  const trimmed = value.trim();
  return trimmed.length === 5 ? `${trimmed}:00` : trimmed;
}

function mapCreateBookingRpcError(error: {
  message: string;
  code?: string;
}): VenueAdminMutationError {
  const normalized = (error.message || '').trim();
  const lower = normalized.toLowerCase();

  if (lower.includes('not found')) {
    return new VenueAdminMutationError(normalized, 404);
  }
  if (
    lower.includes('access denied') ||
    lower.includes('tenant violation') ||
    lower.includes('do not have permission')
  ) {
    return new VenueAdminMutationError(normalized, 403);
  }
  if (
    error.code === '23P01' ||
    lower.includes('overlap') ||
    lower.includes('conflict') ||
    lower.includes('already booked') ||
    lower.includes('permanent booking') ||
    lower.includes('inactive') ||
    lower.includes('no_overlapping_court_reservations')
  ) {
    return new VenueAdminMutationError(
      normalized || 'The selected time slot is no longer available.',
      409
    );
  }
  if (
    lower.includes('required') ||
    lower.includes('past') ||
    lower.includes('30-minute') ||
    lower.includes('duration') ||
    lower.includes('opening time') ||
    lower.includes('closing time') ||
    lower.includes('offered') ||
    lower.includes('valid sri lankan')
  ) {
    return new VenueAdminMutationError(normalized, 400);
  }

  console.error('[venue-admin-booking] Unexpected create_admin_booking error', {
    operation: 'create_admin_booking',
    code: error.code ?? 'unknown',
    message: normalized || 'Unknown database error',
  });

  return new VenueAdminMutationError(
    'Unable to create booking due to an unexpected server error.',
    500
  );
}

/**
 * Creates a walk-in or phone booking on behalf of a customer via public.create_admin_booking.
 * - Preserves authenticated user session and RLS (never uses service-role).
 * - Never trusts client-supplied venueId or customPrice (always passes p_custom_price: null).
 * - Enforces venue_admin ownership against the target facility's venue_id.
 */
export async function createVenueAdminBooking(
  input: CreateAdminBookingInput
): Promise<CreatedAdminBooking> {
  const { supabase, profile } = await requireAuthenticatedAdmin();

  const facilityId = typeof input.facilityId === 'string' ? input.facilityId.trim() : '';
  if (!isValidUuid(facilityId)) {
    throw new VenueAdminMutationError('Invalid facilityId parameter.', 400);
  }

  const customerName =
    typeof input.customerName === 'string' ? input.customerName.trim() : '';
  if (!customerName || customerName.length > 120) {
    throw new VenueAdminMutationError(
      'Customer full name is required (1â€“120 characters).',
      400
    );
  }

  const rawMobile =
    typeof input.customerMobile === 'string' ? input.customerMobile.trim() : '';
  if (!isValidSriLankanMobile(rawMobile)) {
    throw new VenueAdminMutationError(
      'Valid Sri Lankan mobile number is required (e.g., 0771234567).',
      400
    );
  }
  const normalizedPhone = normalizeSriLankanPhone(rawMobile);

  const sport = typeof input.sport === 'string' ? input.sport.trim() : '';
  if (!sport || sport.length > 60) {
    throw new VenueAdminMutationError('Valid sport selection is required.', 400);
  }

  const bookingDate =
    typeof input.bookingDate === 'string' ? input.bookingDate.trim() : '';
  if (!isValidBookingDate(bookingDate)) {
    throw new VenueAdminMutationError(
      'Valid bookingDate (YYYY-MM-DD) is required.',
      400
    );
  }

  const startTime =
    typeof input.startTime === 'string' ? input.startTime.trim() : '';
  const endTime = typeof input.endTime === 'string' ? input.endTime.trim() : '';
  if (!isValidSlotTime(startTime) || !isValidSlotTime(endTime)) {
    throw new VenueAdminMutationError(
      'Booking start and end times must be 30-minute aligned (HH:MM).',
      400
    );
  }

  const bookingSource: AdminBookingSource =
    input.bookingSource === 'venue_admin_phone'
      ? 'venue_admin_phone'
      : 'venue_admin_walkin';

  const notes =
    typeof input.notes === 'string' && input.notes.trim().length > 0
      ? input.notes.trim().slice(0, 500)
      : null;

  const { data: facilityRow, error: facilityError } = await supabase
    .from('facilities')
    .select('id, venue_id, is_active')
    .eq('id', facilityId)
    .maybeSingle<{ id: string; venue_id: string; is_active: boolean }>();

  if (facilityError) {
    console.error('[venue-admin-booking] Unexpected facility lookup error', {
      operation: 'create_admin_booking_facility_lookup',
      code: facilityError.code ?? 'unknown',
      message: facilityError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to verify facility due to an unexpected server error.',
      500
    );
  }

  if (!facilityRow) {
    throw new VenueAdminMutationError('Facility not found.', 404);
  }

  if (
    profile.role === 'venue_admin' &&
    String(facilityRow.venue_id) !== String(profile.venue_id)
  ) {
    throw new VenueAdminMutationError(
      'Tenant Violation: Venue Admins can only create reservations within their own venue.',
      403
    );
  }

  try {
    await verifyFacilityPricingCoverage(
      supabase,
      facilityId,
      bookingDate,
      startTime,
      endTime
    );
  } catch (err: unknown) {
    throw new VenueAdminMutationError(
      err instanceof Error ? err.message : 'Pricing is not configured for this facility.',
      400
    );
  }

  const invokeRpc = supabase.rpc.bind(supabase) as unknown as BookingRpcInvoker;

  const { data, error } = await invokeRpc('create_admin_booking', {
    p_facility_id: facilityId,
    p_customer_name: customerName,
    p_customer_mobile: normalizedPhone,
    p_sport: sport,
    p_booking_date: bookingDate,
    p_start_time: normalizeSqlTime(startTime),
    p_end_time: normalizeSqlTime(endTime),
    p_booking_source: bookingSource,
    p_custom_price: null,
    p_notes: notes,
  });

  if (error) {
    throw mapCreateBookingRpcError(error);
  }

  const row = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;

  if (!row.id || !row.booking_ref) {
    throw new VenueAdminMutationError(
      'Unexpected response from booking creation.',
      500
    );
  }

  return {
    id: String(row.id),
    bookingRef: String(row.booking_ref),
    venueId: String(row.venue_id ?? ''),
    facilityId: String(row.facility_id ?? ''),
    customerName: String(row.customer_name ?? customerName),
    customerMobile: String(row.customer_mobile ?? normalizedPhone),
    sport: String(row.sport ?? sport),
    bookingDate: String(row.booking_date ?? bookingDate),
    startTime: String(row.start_time ?? startTime).slice(0, 5),
    endTime: String(row.end_time ?? endTime).slice(0, 5),
    durationHours: Number(row.duration_hours ?? 0),
    hourlyRate: Number(row.hourly_rate ?? 0),
    totalPrice: Number(row.total_price ?? 0),
    status: normalizeBookingStatus(String(row.status ?? 'confirmed')),
    paymentStatus: normalizePaymentStatus(
      String(row.payment_status ?? 'pending_at_venue')
    ),
    createdAt: String(row.created_at ?? ''),
    notes: row.notes ? String(row.notes) : undefined,
  };
}

const VALID_SPORTS: ReadonlySet<SportType> = new Set<SportType>([
  'Football',
  'Futsal',
  'Badminton',
  'Basketball',
  'Snooker',
  '8-Ball Pool',
  'Cricket Nets',
  'Table Tennis',
]);

const VALID_SLOT_DURATIONS: ReadonlySet<number> = new Set([30, 60, 90, 120]);

export interface FacilityMutationInput {
  name: string;
  sports: SportType[];
  slotDurationMinutes: number;
  bufferMinutes: number;
  surfaceType?: string;
  features?: string[];
}

function validateFacilityInput(raw: FacilityMutationInput) {
  const name = typeof raw.name === 'string' ? raw.name.trim() : '';
  if (!name || name.length > 100) {
    throw new VenueAdminMutationError(
      'Facility name is required (1â€“100 characters).',
      400
    );
  }

  if (!Array.isArray(raw.sports) || raw.sports.length === 0) {
    throw new VenueAdminMutationError(
      'At least one supported sport must be selected.',
      400
    );
  }

  const sports = Array.from(
    new Set(raw.sports.map((s) => (typeof s === 'string' ? s.trim() : '')))
  ).filter((s): s is SportType => VALID_SPORTS.has(s as SportType));

  if (sports.length === 0 || sports.length !== raw.sports.length) {
    throw new VenueAdminMutationError(
      'One or more selected sports are invalid.',
      400
    );
  }

  const slotDurationMinutes = Number(raw.slotDurationMinutes);
  if (
    !Number.isInteger(slotDurationMinutes) ||
    !VALID_SLOT_DURATIONS.has(slotDurationMinutes)
  ) {
    throw new VenueAdminMutationError(
      'Slot duration must be 30, 60, 90, or 120 minutes.',
      400
    );
  }

  const bufferMinutes = Number(raw.bufferMinutes);
  if (
    !Number.isInteger(bufferMinutes) ||
    bufferMinutes < 0 ||
    bufferMinutes > 60
  ) {
    throw new VenueAdminMutationError(
      'Buffer interval must be a whole number between 0 and 60 minutes.',
      400
    );
  }

  const surfaceType =
    typeof raw.surfaceType === 'string' ? raw.surfaceType.trim().slice(0, 120) : '';

  const features = Array.isArray(raw.features)
    ? Array.from(
        new Set(
          raw.features
            .map((f) => (typeof f === 'string' ? f.trim() : ''))
            .filter(Boolean)
            .map((f) => f.slice(0, 60))
        )
      ).slice(0, 20)
    : [];

  return {
    name,
    sports,
    slotDurationMinutes,
    bufferMinutes,
    surfaceType,
    features,
  };
}

function getColomboTodayDateString(): string {
  return new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Colombo',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).format(new Date());
}

/**
 * Creates a new facility for the authenticated admin's venue.
 * - venue_admin: strictly uses profile.venue_id (ignores requestedVenueId).
 * - super_admin: requires a valid requestedVenueId matching an existing venue.
 */
export async function createVenueAdminFacility(
  input: FacilityMutationInput,
  requestedVenueId?: string | null
): Promise<Facility> {
  const { supabase, profile } = await requireAuthenticatedAdmin();
  const validated = validateFacilityInput(input);

  let targetVenueId: string;
  if (profile.role === 'venue_admin') {
    targetVenueId = String(profile.venue_id);
  } else {
    const trimmedVenueId =
      typeof requestedVenueId === 'string' ? requestedVenueId.trim() : '';
    if (!isValidUuid(trimmedVenueId)) {
      throw new VenueAdminMutationError('Valid venueId is required.', 400);
    }

    const { data: venueExists, error: venueError } = await supabase
      .from('venues')
      .select('id')
      .eq('id', trimmedVenueId)
      .maybeSingle<{ id: string }>();

    if (venueError) {
      console.error('[venue-admin-facility] Unexpected venue lookup error', {
        operation: 'create_facility_venue_lookup',
        code: venueError.code ?? 'unknown',
        message: venueError.message,
      });
      throw new VenueAdminMutationError(
        'Unable to verify venue due to an unexpected server error.',
        500
      );
    }
    if (!venueExists) {
      throw new VenueAdminMutationError('Target venue not found.', 404);
    }
    targetVenueId = venueExists.id;
  }

  const facilitiesInsert = supabase.from('facilities') as unknown as {
    insert: (values: {
      venue_id: string;
      name: string;
      sports: SportType[];
      slot_duration_minutes: number;
      buffer_minutes: number;
      surface_type: string;
      features: string[];
      is_active: boolean;
    }) => {
      select: (columns: string) => {
        single: <T>() => Promise<{
          data: T | null;
          error: { message: string; code?: string } | null;
        }>;
      };
    };
  };

  const { data, error } = await facilitiesInsert
    .insert({
      venue_id: targetVenueId,
      name: validated.name,
      sports: validated.sports,
      slot_duration_minutes: validated.slotDurationMinutes,
      buffer_minutes: validated.bufferMinutes,
      surface_type: validated.surfaceType,
      features: validated.features,
      is_active: true,
    })
    .select(
      'id, venue_id, name, sports, slot_duration_minutes, buffer_minutes, surface_type, features, is_active'
    )
    .single<FacilityRow>();

  if (error || !data) {
    console.error('[venue-admin-facility] Unexpected create facility error', {
      operation: 'create_facility',
      code: error?.code ?? 'unknown',
      message: error?.message ?? 'No row returned',
    });
    throw new VenueAdminMutationError(
      'Unable to create facility due to an unexpected server error.',
      500
    );
  }

  return mapFacilityRow(data);
}

/**
 * Updates an existing facility's specs, enforcing tenant isolation and booking integrity:
 * - Never changes venue_id.
 * - Blocks slot_duration_minutes or sport-removal changes if future confirmed or active recurring bookings exist.
 */
export async function updateVenueAdminFacility(
  facilityId: string,
  input: FacilityMutationInput
): Promise<Facility> {
  const { supabase, profile } = await requireAuthenticatedAdmin();

  if (!isValidUuid(facilityId)) {
    throw new VenueAdminMutationError('Invalid facilityId parameter.', 400);
  }

  const validated = validateFacilityInput(input);

  const { data: existing, error: fetchError } = await supabase
    .from('facilities')
    .select(
      'id, venue_id, name, sports, slot_duration_minutes, buffer_minutes, surface_type, features, is_active'
    )
    .eq('id', facilityId.trim())
    .maybeSingle<FacilityRow>();

  if (fetchError) {
    console.error('[venue-admin-facility] Unexpected facility fetch error', {
      operation: 'update_facility_lookup',
      code: fetchError.code ?? 'unknown',
      message: fetchError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to load facility due to an unexpected server error.',
      500
    );
  }

  if (!existing) {
    throw new VenueAdminMutationError('Facility not found.', 404);
  }

  if (
    profile.role === 'venue_admin' &&
    String(existing.venue_id) !== String(profile.venue_id)
  ) {
    throw new VenueAdminMutationError(
      'Tenant Violation: Cannot modify another venueâ€™s facility.',
      403
    );
  }

  const slotDurationChanged =
    validated.slotDurationMinutes !== Number(existing.slot_duration_minutes);
  const removedSports = (existing.sports ?? []).filter(
    (s) => !validated.sports.includes(s as SportType)
  );

  if (slotDurationChanged || removedSports.length > 0) {
    const todayStr = getColomboTodayDateString();
    const [futureBookingsRes, activeSeriesRes] = await Promise.all([
      supabase
        .from('bookings')
        .select('id, sport')
        .eq('facility_id', existing.id)
        .eq('status', 'confirmed')
        .gte('booking_date', todayStr)
        .returns<{ id: string; sport: string }[]>(),
      supabase
        .from('permanent_bookings')
        .select('id, sport')
        .eq('facility_id', existing.id)
        .eq('status', 'active')
        .returns<{ id: string; sport: string }[]>(),
    ]);

    if (futureBookingsRes.error || activeSeriesRes.error) {
      console.error('[venue-admin-facility] Integrity check query failed', {
        operation: 'update_facility_integrity_check',
        code:
          futureBookingsRes.error?.code ??
          activeSeriesRes.error?.code ??
          'unknown',
        message:
          futureBookingsRes.error?.message ??
          activeSeriesRes.error?.message ??
          'Unknown error',
      });
      throw new VenueAdminMutationError(
        'Unable to verify existing bookings for this facility.',
        500
      );
    }

    const futureBookings = futureBookingsRes.data ?? [];
    const activeSeries = activeSeriesRes.data ?? [];

    if (
      slotDurationChanged &&
      (futureBookings.length > 0 || activeSeries.length > 0)
    ) {
      throw new VenueAdminMutationError(
        'Cannot change slot duration while future confirmed or active recurring bookings exist on this facility.',
        409
      );
    }

    if (removedSports.length > 0) {
      const affectedBySport =
        futureBookings.some((b) => removedSports.includes(b.sport)) ||
        activeSeries.some((p) => removedSports.includes(p.sport));

      if (affectedBySport) {
        throw new VenueAdminMutationError(
          `Cannot remove sport(s) (${removedSports.join(', ')}) that have active or upcoming bookings on this facility.`,
          409
        );
      }
    }
  }

  const facilitiesUpdate = supabase.from('facilities') as unknown as {
    update: (values: {
      name: string;
      sports: SportType[];
      slot_duration_minutes: number;
      buffer_minutes: number;
      surface_type: string;
      features: string[];
    }) => {
      eq: (col: string, val: string) => {
        select: (columns: string) => {
          single: <T>() => Promise<{
            data: T | null;
            error: { message: string; code?: string } | null;
          }>;
        };
      };
    };
  };

  const { data: updated, error: updateError } = await facilitiesUpdate
    .update({
      name: validated.name,
      sports: validated.sports,
      slot_duration_minutes: validated.slotDurationMinutes,
      buffer_minutes: validated.bufferMinutes,
      surface_type: validated.surfaceType,
      features: validated.features,
    })
    .eq('id', existing.id)
    .select(
      'id, venue_id, name, sports, slot_duration_minutes, buffer_minutes, surface_type, features, is_active'
    )
    .single<FacilityRow>();

  if (updateError || !updated) {
    const msg = (updateError?.message ?? '').trim();
    if (msg.toLowerCase().includes('cannot update facility buffer')) {
      throw new VenueAdminMutationError(msg, 409);
    }
    console.error('[venue-admin-facility] Unexpected update facility error', {
      operation: 'update_facility',
      code: updateError?.code ?? 'unknown',
      message: msg || 'No row returned',
    });
    throw new VenueAdminMutationError(
      'Unable to update facility due to an unexpected server error.',
      500
    );
  }

  return mapFacilityRow(updated);
}


/**
 * Soft-activates or deactivates a facility (never deletes records or booking history).
 */
export async function setVenueAdminFacilityActive(
  facilityId: string,
  isActive: boolean
): Promise<Facility> {
  const { supabase, profile } = await requireAuthenticatedAdmin();

  if (!isValidUuid(facilityId)) {
    throw new VenueAdminMutationError('Invalid facilityId parameter.', 400);
  }

  const { data: existing, error: fetchError } = await supabase
    .from('facilities')
    .select('id, venue_id')
    .eq('id', facilityId.trim())
    .maybeSingle<{ id: string; venue_id: string }>();

  if (fetchError) {
    console.error('[venue-admin-facility] Unexpected facility lookup error', {
      operation: 'toggle_facility_lookup',
      code: fetchError.code ?? 'unknown',
      message: fetchError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to load facility due to an unexpected server error.',
      500
    );
  }

  if (!existing) {
    throw new VenueAdminMutationError('Facility not found.', 404);
  }

  if (
    profile.role === 'venue_admin' &&
    String(existing.venue_id) !== String(profile.venue_id)
  ) {
    throw new VenueAdminMutationError(
      'Tenant Violation: Cannot modify another venueâ€™s facility.',
      403
    );
  }

  const facilitiesToggle = supabase.from('facilities') as unknown as {
    update: (values: { is_active: boolean }) => {
      eq: (col: string, val: string) => {
        select: (columns: string) => {
          single: <T>() => Promise<{
            data: T | null;
            error: { message: string; code?: string } | null;
          }>;
        };
      };
    };
  };

  const { data: updated, error: updateError } = await facilitiesToggle
    .update({ is_active: Boolean(isActive) })
    .eq('id', existing.id)
    .select(
      'id, venue_id, name, sports, slot_duration_minutes, buffer_minutes, surface_type, features, is_active'
    )
    .single<FacilityRow>();

  if (updateError || !updated) {
    console.error('[venue-admin-facility] Unexpected toggle facility error', {
      operation: 'toggle_facility_active',
      code: updateError?.code ?? 'unknown',
      message: updateError?.message ?? 'No row returned',
    });
    throw new VenueAdminMutationError(
      'Unable to update facility status due to an unexpected server error.',
      500
    );
  }

  return mapFacilityRow(updated);
}

const VALID_DAY_TYPES: ReadonlySet<DayType> = new Set<DayType>([
  'weekday',
  'weekend',
  'all',
]);

export interface PricingRuleMutationInput {
  facilityId: string;
  dayType: DayType;
  startTime: string;
  endTime: string;
  pricePerHour: number;
}

function parseSqlTimeMinutes(hhmm: string): number {
  const [hStr, mStr = '0'] = hhmm.trim().split(':');
  return Number(hStr) * 60 + Number(mStr);
}

function validatePricingRuleInput(raw: PricingRuleMutationInput) {
  const facilityId =
    typeof raw.facilityId === 'string' ? raw.facilityId.trim() : '';
  if (!isValidUuid(facilityId)) {
    throw new VenueAdminMutationError('Invalid facilityId parameter.', 400);
  }

  if (!VALID_DAY_TYPES.has(raw.dayType)) {
    throw new VenueAdminMutationError(
      'dayType must be "weekday", "weekend", or "all".',
      400
    );
  }

  const startTime =
    typeof raw.startTime === 'string' ? raw.startTime.trim() : '';
  const endTime = typeof raw.endTime === 'string' ? raw.endTime.trim() : '';
  if (!isValidSlotTime(startTime) || !isValidSlotTime(endTime)) {
    throw new VenueAdminMutationError(
      'Start and end times must be 30-minute aligned (HH:MM).',
      400
    );
  }

  const startMin = parseSqlTimeMinutes(startTime);
  const rawEndMin = parseSqlTimeMinutes(endTime);
  const endMin = rawEndMin === 0 ? 1440 : rawEndMin;

  if (endMin <= startMin) {
    throw new VenueAdminMutationError(
      'End time must be later than start time.',
      400
    );
  }

  const pricePerHour = Number(raw.pricePerHour);
  if (
    !Number.isFinite(pricePerHour) ||
    pricePerHour < 500 ||
    pricePerHour > 100000
  ) {
    throw new VenueAdminMutationError(
      'Hourly rate must be between LKR 500 and LKR 100,000.',
      400
    );
  }

  return {
    facilityId,
    dayType: raw.dayType,
    startTime: normalizeSqlTime(startTime),
    endTime: normalizeSqlTime(endTime),
    startMin,
    endMin,
    pricePerHour: Math.round(pricePerHour * 100) / 100,
  };
}

async function assertNoOverlappingPricingRule(
  supabase: Awaited<ReturnType<typeof createClient<Record<string, unknown>>>>,
  facilityId: string,
  dayType: DayType,
  startMin: number,
  endMin: number,
  excludeRuleId?: string
): Promise<void> {
  const { data: existingRules, error } = await supabase
    .from('pricing_rules')
    .select('id, day_type, start_minutes, end_minutes')
    .eq('facility_id', facilityId)
    .returns<
      {
        id: string;
        day_type: DayType;
        start_minutes: number;
        end_minutes: number;
      }[]
    >();

  if (error) {
    console.error('[venue-admin-pricing] Overlap check query failed', {
      operation: 'pricing_overlap_check',
      code: error.code ?? 'unknown',
      message: error.message,
    });
    throw new VenueAdminMutationError(
      'Unable to validate pricing rule overlaps.',
      500
    );
  }

  const conflict = (existingRules ?? []).some((r) => {
    if (excludeRuleId && r.id === excludeRuleId) return false;
    const dayMatches =
      r.day_type === 'all' || dayType === 'all' || r.day_type === dayType;
    if (!dayMatches) return false;
    return Math.max(startMin, r.start_minutes) < Math.min(endMin, r.end_minutes);
  });

  if (conflict) {
    throw new VenueAdminMutationError(
      'This time window overlaps with an existing pricing rule for this facility and day schedule.',
      409
    );
  }
}

export async function createVenueAdminPricingRule(
  input: PricingRuleMutationInput
): Promise<PricingRule> {
  const { supabase, profile } = await requireAuthenticatedAdmin();
  const validated = validatePricingRuleInput(input);

  const { data: facility, error: facError } = await supabase
    .from('facilities')
    .select('id, venue_id')
    .eq('id', validated.facilityId)
    .maybeSingle<{ id: string; venue_id: string }>();

  if (facError) {
    console.error('[venue-admin-pricing] Facility lookup error', {
      operation: 'create_pricing_facility_lookup',
      code: facError.code ?? 'unknown',
      message: facError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to verify facility due to an unexpected server error.',
      500
    );
  }
  if (!facility) {
    throw new VenueAdminMutationError('Facility not found.', 404);
  }
  if (
    profile.role === 'venue_admin' &&
    String(facility.venue_id) !== String(profile.venue_id)
  ) {
    throw new VenueAdminMutationError(
      'Tenant Violation: Cannot manage pricing rules for another venue.',
      403
    );
  }

  await assertNoOverlappingPricingRule(
    supabase,
    facility.id,
    validated.dayType,
    validated.startMin,
    validated.endMin
  );

  const pricingInsert = supabase.from('pricing_rules') as unknown as {
    insert: (values: {
      venue_id: string;
      facility_id: string;
      day_type: DayType;
      start_time: string;
      end_time: string;
      start_minutes: number;
      end_minutes: number;
      price_per_hour: number;
    }) => {
      select: (columns: string) => {
        single: <T>() => Promise<{
          data: T | null;
          error: { message: string; code?: string } | null;
        }>;
      };
    };
  };

  const { data, error } = await pricingInsert
    .insert({
      venue_id: facility.venue_id,
      facility_id: facility.id,
      day_type: validated.dayType,
      start_time: validated.startTime,
      end_time: validated.endTime,
      start_minutes: validated.startMin,
      end_minutes: validated.endMin,
      price_per_hour: validated.pricePerHour,
    })
    .select(
      'id, venue_id, facility_id, day_type, start_time, end_time, price_per_hour'
    )
    .single<PricingRuleRow>();

  if (error || !data) {
    if (error?.code === '23P01') {
      throw new VenueAdminMutationError(
        'This time window overlaps with an existing pricing rule.',
        409
      );
    }
    console.error('[venue-admin-pricing] Create pricing rule error', {
      operation: 'create_pricing_rule',
      code: error?.code ?? 'unknown',
      message: error?.message ?? 'No row returned',
    });
    throw new VenueAdminMutationError(
      'Unable to create pricing rule due to an unexpected server error.',
      500
    );
  }

  return mapPricingRuleRow(data);
}

export async function updateVenueAdminPricingRule(
  ruleId: string,
  input: PricingRuleMutationInput
): Promise<PricingRule> {
  const { supabase, profile } = await requireAuthenticatedAdmin();
  if (!isValidUuid(ruleId)) {
    throw new VenueAdminMutationError('Invalid ruleId parameter.', 400);
  }

  const validated = validatePricingRuleInput(input);

  const { data: existingRule, error: ruleLookupError } = await supabase
    .from('pricing_rules')
    .select('id, venue_id, facility_id')
    .eq('id', ruleId.trim())
    .maybeSingle<{ id: string; venue_id: string; facility_id: string }>();

  if (ruleLookupError) {
    console.error('[venue-admin-pricing] Rule lookup error', {
      operation: 'update_pricing_rule_lookup',
      code: ruleLookupError.code ?? 'unknown',
      message: ruleLookupError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to load pricing rule due to an unexpected server error.',
      500
    );
  }
  if (!existingRule) {
    throw new VenueAdminMutationError('Pricing rule not found.', 404);
  }
  if (
    profile.role === 'venue_admin' &&
    String(existingRule.venue_id) !== String(profile.venue_id)
  ) {
    throw new VenueAdminMutationError(
      'Tenant Violation: Cannot modify pricing rules for another venue.',
      403
    );
  }

  const { data: facility, error: facError } = await supabase
    .from('facilities')
    .select('id, venue_id')
    .eq('id', validated.facilityId)
    .maybeSingle<{ id: string; venue_id: string }>();

  if (facError) {
    throw new VenueAdminMutationError(
      'Unable to verify target facility.',
      500
    );
  }
  if (!facility) {
    throw new VenueAdminMutationError('Facility not found.', 404);
  }
  if (String(facility.venue_id) !== String(existingRule.venue_id)) {
    throw new VenueAdminMutationError(
      'Cannot move a pricing rule to a facility in another venue.',
      403
    );
  }

  await assertNoOverlappingPricingRule(
    supabase,
    facility.id,
    validated.dayType,
    validated.startMin,
    validated.endMin,
    existingRule.id
  );

  const pricingUpdate = supabase.from('pricing_rules') as unknown as {
    update: (values: {
      facility_id: string;
      day_type: DayType;
      start_time: string;
      end_time: string;
      start_minutes: number;
      end_minutes: number;
      price_per_hour: number;
    }) => {
      eq: (col: string, val: string) => {
        select: (columns: string) => {
          single: <T>() => Promise<{
            data: T | null;
            error: { message: string; code?: string } | null;
          }>;
        };
      };
    };
  };

  const { data: updated, error: updateError } = await pricingUpdate
    .update({
      facility_id: facility.id,
      day_type: validated.dayType,
      start_time: validated.startTime,
      end_time: validated.endTime,
      start_minutes: validated.startMin,
      end_minutes: validated.endMin,
      price_per_hour: validated.pricePerHour,
    })
    .eq('id', existingRule.id)
    .select(
      'id, venue_id, facility_id, day_type, start_time, end_time, price_per_hour'
    )
    .single<PricingRuleRow>();

  if (updateError || !updated) {
    if (updateError?.code === '23P01') {
      throw new VenueAdminMutationError(
        'This time window overlaps with an existing pricing rule.',
        409
      );
    }
    console.error('[venue-admin-pricing] Update pricing rule error', {
      operation: 'update_pricing_rule',
      code: updateError?.code ?? 'unknown',
      message: updateError?.message ?? 'No row returned',
    });
    throw new VenueAdminMutationError(
      'Unable to update pricing rule due to an unexpected server error.',
      500
    );
  }

  return mapPricingRuleRow(updated);
}

export async function deleteVenueAdminPricingRule(
  ruleId: string
): Promise<{ id: string }> {
  const { supabase, profile } = await requireAuthenticatedAdmin();
  if (!isValidUuid(ruleId)) {
    throw new VenueAdminMutationError('Invalid ruleId parameter.', 400);
  }

  const { data: existingRule, error: ruleLookupError } = await supabase
    .from('pricing_rules')
    .select('id, venue_id')
    .eq('id', ruleId.trim())
    .maybeSingle<{ id: string; venue_id: string }>();

  if (ruleLookupError) {
    console.error('[venue-admin-pricing] Delete lookup error', {
      operation: 'delete_pricing_rule_lookup',
      code: ruleLookupError.code ?? 'unknown',
      message: ruleLookupError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to load pricing rule due to an unexpected server error.',
      500
    );
  }
  if (!existingRule) {
    throw new VenueAdminMutationError('Pricing rule not found.', 404);
  }
  if (
    profile.role === 'venue_admin' &&
    String(existingRule.venue_id) !== String(profile.venue_id)
  ) {
    throw new VenueAdminMutationError(
      'Tenant Violation: Cannot delete pricing rules for another venue.',
      403
    );
  }

  const { error: deleteError } = await supabase
    .from('pricing_rules')
    .delete()
    .eq('id', existingRule.id);

  if (deleteError) {
    console.error('[venue-admin-pricing] Delete pricing rule error', {
      operation: 'delete_pricing_rule',
      code: deleteError.code ?? 'unknown',
      message: deleteError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to delete pricing rule due to an unexpected server error.',
      500
    );
  }

  return { id: existingRule.id };
}

const VALID_DISTRICTS: ReadonlySet<DistrictType> = new Set<DistrictType>([
  'Kandy',
  'Colombo',
  'Gampaha',
  'Kurunegala',
  'Galle',
  'Matara',
  'Kalutara',
]);

const EMAIL_REGEX = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export interface VenueSettingsMutationInput {
  name: string;
  district: DistrictType;
  city: string;
  address: string;
  phone: string;
  email: string;
  description: string;
  openingTime: string;
  closingTime: string;
}

function format12HourTime(hhmm: string): string {
  const [hStr, mStr = '00'] = hhmm.split(':');
  const h = Number(hStr);
  const m = Number(mStr);
  if (h === 0 && m === 0) return '12:00 AM';
  const period = h >= 12 ? 'PM' : 'AM';
  const displayH = h === 0 ? 12 : h > 12 ? h - 12 : h;
  return `${String(displayH).padStart(2, '0')}:${String(m).padStart(2, '0')} ${period}`;
}

/**
 * Updates allowlisted venue profile & daily operating hours for the authenticated admin's venue.
 * - venue_admin: strictly uses profile.venue_id (ignores requestedVenueId).
 * - super_admin: uses validated requestedVenueId.
 * - Never modifies id, slug, is_active, rating, or review_count.
 * - Rejects shrinking operating hours across existing future confirmed or active recurring bookings (409).
 */
export async function updateVenueAdminSettings(
  input: VenueSettingsMutationInput,
  requestedVenueId?: string | null
): Promise<Venue> {
  const { supabase, profile } = await requireAuthenticatedAdmin();

  const name = typeof input.name === 'string' ? input.name.trim() : '';
  if (name.length < 2 || name.length > 120) {
    throw new VenueAdminMutationError(
      'Venue name must be between 2 and 120 characters.',
      400
    );
  }

  if (!VALID_DISTRICTS.has(input.district)) {
    throw new VenueAdminMutationError('Invalid district selection.', 400);
  }

  const city = typeof input.city === 'string' ? input.city.trim() : '';
  if (city.length < 2 || city.length > 80) {
    throw new VenueAdminMutationError(
      'City / town must be between 2 and 80 characters.',
      400
    );
  }

  const address = typeof input.address === 'string' ? input.address.trim() : '';
  if (address.length < 5 || address.length > 250) {
    throw new VenueAdminMutationError(
      'Full address must be between 5 and 250 characters.',
      400
    );
  }

  const phone = typeof input.phone === 'string' ? input.phone.trim() : '';
  if (phone.length < 7 || phone.length > 30) {
    throw new VenueAdminMutationError(
      'Contact phone must be between 7 and 30 characters.',
      400
    );
  }

  const email = typeof input.email === 'string' ? input.email.trim() : '';
  if (!EMAIL_REGEX.test(email) || email.length > 120) {
    throw new VenueAdminMutationError(
      'Please enter a valid contact email address.',
      400
    );
  }

  const description =
    typeof input.description === 'string' ? input.description.trim() : '';
  if (description.length > 1500) {
    throw new VenueAdminMutationError(
      'Venue description must be 1500 characters or fewer.',
      400
    );
  }

  const openingTime =
    typeof input.openingTime === 'string' ? input.openingTime.trim() : '';
  const closingTime =
    typeof input.closingTime === 'string' ? input.closingTime.trim() : '';

  if (!isValidSlotTime(openingTime) || !isValidSlotTime(closingTime)) {
    throw new VenueAdminMutationError(
      'Opening and closing times must be aligned to 30-minute intervals (HH:MM).',
      400
    );
  }

  const openMin = parseSqlTimeMinutes(openingTime);
  const rawCloseMin = parseSqlTimeMinutes(closingTime);
  const closeMin = rawCloseMin === 0 ? 1440 : rawCloseMin;

  if (closeMin <= openMin) {
    throw new VenueAdminMutationError(
      'Closing time must be later than opening time.',
      400
    );
  }

  const targetVenueId =
    profile.role === 'venue_admin'
      ? String(profile.venue_id)
      : typeof requestedVenueId === 'string'
      ? requestedVenueId.trim()
      : '';

  if (!isValidUuid(targetVenueId)) {
    throw new VenueAdminMutationError('Valid venueId is required.', 400);
  }

  const { data: existingVenue, error: venueLookupError } = await supabase
    .from('venues')
    .select('id, opening_time, closing_time')
    .eq('id', targetVenueId)
    .maybeSingle<{ id: string; opening_time: string; closing_time: string }>();

  if (venueLookupError) {
    console.error('[venue-admin-settings] Venue lookup error', {
      operation: 'update_venue_settings_lookup',
      code: venueLookupError.code ?? 'unknown',
      message: venueLookupError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to verify venue due to an unexpected server error.',
      500
    );
  }

  if (!existingVenue) {
    throw new VenueAdminMutationError('Venue not found.', 404);
  }

  // App-layer conflict check (paired with DB trigger trg_guard_venue_operating_hours_update)
  const todayStr = getColomboTodayDateString();
  const [futureBookingsRes, activeSeriesRes] = await Promise.all([
    supabase
      .from('bookings')
      .select('id, booking_ref, booking_date, start_time, end_time')
      .eq('venue_id', existingVenue.id)
      .eq('status', 'confirmed')
      .gte('booking_date', todayStr)
      .returns<
        {
          id: string;
          booking_ref: string;
          booking_date: string;
          start_time: string;
          end_time: string;
        }[]
      >(),
    supabase
      .from('permanent_bookings')
      .select('id, start_time, end_time')
      .eq('venue_id', existingVenue.id)
      .eq('status', 'active')
      .returns<{ id: string; start_time: string; end_time: string }[]>(),
  ]);

  if (futureBookingsRes.error || activeSeriesRes.error) {
    console.error('[venue-admin-settings] Conflict check query failed', {
      operation: 'update_venue_settings_conflict_check',
      code:
        futureBookingsRes.error?.code ??
        activeSeriesRes.error?.code ??
        'unknown',
      message:
        futureBookingsRes.error?.message ??
        activeSeriesRes.error?.message ??
        'Unknown error',
    });
    throw new VenueAdminMutationError(
      'Unable to verify existing bookings before updating operating hours.',
      500
    );
  }

  const conflictingBooking = (futureBookingsRes.data ?? []).find((b) => {
    const bStart = parseSqlTimeMinutes(String(b.start_time).slice(0, 5));
    const rawBEnd = parseSqlTimeMinutes(String(b.end_time).slice(0, 5));
    const bEnd = rawBEnd === 0 ? 1440 : rawBEnd;
    return bStart < openMin || bEnd > closeMin;
  });

  if (conflictingBooking) {
    throw new VenueAdminMutationError(
      `Cannot update operating hours: Future confirmed booking ${conflictingBooking.booking_ref} on ${conflictingBooking.booking_date} (${String(conflictingBooking.start_time).slice(0, 5)}–${String(conflictingBooking.end_time).slice(0, 5)}) falls outside the proposed schedule.`,
      409
    );
  }

  const conflictingSeries = (activeSeriesRes.data ?? []).find((p) => {
    const pStart = parseSqlTimeMinutes(String(p.start_time).slice(0, 5));
    const rawPEnd = parseSqlTimeMinutes(String(p.end_time).slice(0, 5));
    const pEnd = rawPEnd === 0 ? 1440 : rawPEnd;
    return pStart < openMin || pEnd > closeMin;
  });

  if (conflictingSeries) {
    throw new VenueAdminMutationError(
      `Cannot update operating hours: An active recurring booking series (${String(conflictingSeries.start_time).slice(0, 5)}–${String(conflictingSeries.end_time).slice(0, 5)}) falls outside the proposed schedule.`,
      409
    );
  }

  const normalizedOpen = openingTime.slice(0, 5);
  const normalizedClose = closingTime.slice(0, 5);
  const openingHoursLabel = `${format12HourTime(normalizedOpen)} – ${format12HourTime(normalizedClose)}`;

  const venuesUpdate = supabase.from('venues') as unknown as {
    update: (values: {
      name: string;
      district: DistrictType;
      city: string;
      address: string;
      phone: string;
      email: string;
      description: string;
      opening_time: string;
      closing_time: string;
      opening_hours: string;
    }) => {
      eq: (col: string, val: string) => {
        select: (columns: string) => {
          single: <T>() => Promise<{
            data: T | null;
            error: { message: string; code?: string } | null;
          }>;
        };
      };
    };
  };

  const { data: updated, error: updateError } = await venuesUpdate
    .update({
      name,
      district: input.district,
      city,
      address,
      phone,
      email,
      description,
      opening_time: normalizeSqlTime(normalizedOpen),
      closing_time: normalizeSqlTime(normalizedClose),
      opening_hours: openingHoursLabel,
    })
    .eq('id', existingVenue.id)
    .select(
      'id, name, slug, district, city, address, phone, email, description, hero_image, gallery_images, sports_offered, rating, review_count, opening_time, closing_time, opening_hours, opening_days, amenities, starting_price_per_hour, is_active'
    )
    .single<VenueRow>();

  if (updateError || !updated) {
    const msg = (updateError?.message ?? '').trim();
    const lower = msg.toLowerCase();
    if (
      lower.includes('cannot update venue operating hours') ||
      lower.includes('opening and closing times') ||
      lower.includes('closing time must be later')
    ) {
      throw new VenueAdminMutationError(msg, 409);
    }
    console.error('[venue-admin-settings] Unexpected update venue error', {
      operation: 'update_venue_settings',
      code: updateError?.code ?? 'unknown',
      message: msg || 'No row returned',
    });
    throw new VenueAdminMutationError(
      'Unable to update venue settings due to an unexpected server error.',
      500
    );
  }

  return mapVenueRow(updated);
}

/**
 * Updates a booking status ('completed' | 'no-show') via public.admin_update_booking_status.
 * Preserves authenticated user session & RLS; never trusts client-supplied venueId.
 */
export async function updateVenueAdminBookingStatus(
  bookingId: string,
  newStatus: AdminMutableBookingStatus
): Promise<BookingMutationResult> {
  if (!UUID_REGEX.test(bookingId)) {
    throw new VenueAdminMutationError('Invalid bookingId parameter.', 400);
  }
  if (newStatus !== 'completed' && newStatus !== 'no-show') {
    throw new VenueAdminMutationError(
      'Status must be either "completed" or "no-show".',
      400
    );
  }

  const { supabase } = await requireAuthenticatedAdmin();
  const invokeRpc = supabase.rpc.bind(supabase) as unknown as BookingRpcInvoker;

  const { data, error } = await invokeRpc('admin_update_booking_status', {
    p_booking_id: bookingId,
    p_new_status: newStatus,
    p_cancellation_reason: null,
  });

  if (error) {
    throw mapBookingMutationRpcError('admin_update_booking_status', error);
  }

  return parseRpcBookingResult(data);
}

/**
 * Cancels a booking via public.cancel_booking.
 * Preserves authenticated user session & RLS; never trusts client-supplied venueId.
 */
export async function cancelVenueAdminBooking(
  bookingId: string,
  reason?: string
): Promise<BookingMutationResult> {
  if (!UUID_REGEX.test(bookingId)) {
    throw new VenueAdminMutationError('Invalid bookingId parameter.', 400);
  }

  const trimmedReason =
    typeof reason === 'string' && reason.trim().length > 0
      ? reason.trim().slice(0, 300)
      : 'Cancelled by venue admin';

  const { supabase } = await requireAuthenticatedAdmin();

  const { data: existingBooking, error: lookupError } = await supabase
    .from('bookings')
    .select('id, status')
    .eq('id', bookingId)
    .maybeSingle<{ id: string; status: string }>();

  if (lookupError) {
    console.error('[venue-admin-booking] Unexpected booking lookup error', {
      operation: 'cancel_booking_precheck',
      code: lookupError.code ?? 'unknown',
      message: lookupError.message,
    });
    throw new VenueAdminMutationError(
      'Unable to verify booking status due to an unexpected server error.',
      500
    );
  }

  if (!existingBooking) {
    throw new VenueAdminMutationError('Booking not found.', 404);
  }

  if (existingBooking.status === 'no-show') {
    throw new VenueAdminMutationError(
      'Cannot cancel a booking that is no-show.',
      409
    );
  }

  const invokeRpc = supabase.rpc.bind(supabase) as unknown as BookingRpcInvoker;

  const { data, error } = await invokeRpc('cancel_booking', {
    p_booking_id: bookingId,
    p_reason: trimmedReason,
  });

  if (error) {
    throw mapBookingMutationRpcError('cancel_booking', error);
  }

  return parseRpcBookingResult(data);
}

export interface CollectedBookingPaymentResult {
  id: string;
  bookingRef: string;
  venueId: string;
  status: BookingStatus;
  paymentStatus: PaymentCollectionStatus;
  paymentCollectedAt?: string;
  totalPrice: number;
  notes?: string;
}

/**
 * Records full venue payment collection via public.admin_collect_booking_payment.
 * Preserves authenticated user session & RLS; never trusts client-supplied venueId or amount.
 */
export async function collectVenueAdminBookingPayment(
  bookingId: string,
  notes?: string
): Promise<CollectedBookingPaymentResult> {
  const { supabase } = await requireAuthenticatedAdmin();

  if (!isValidUuid(bookingId)) {
    throw new VenueAdminMutationError('Invalid bookingId parameter.', 400);
  }

  let normalizedNotes: string | null = null;
  if (notes !== undefined && notes !== null) {
    if (typeof notes !== 'string') {
      throw new VenueAdminMutationError(
        'Collection notes must be a string.',
        400
      );
    }
    const trimmed = notes.trim();
    if (trimmed.length > 200) {
      throw new VenueAdminMutationError(
        'Collection notes must be 200 characters or fewer.',
        400
      );
    }
    normalizedNotes = trimmed.length > 0 ? trimmed : null;
  }

  const invokeRpc = supabase.rpc.bind(supabase) as unknown as BookingRpcInvoker;

  const { data, error } = await invokeRpc('admin_collect_booking_payment', {
    p_booking_id: bookingId.trim(),
    p_notes: normalizedNotes,
  });

  if (error) {
    throw mapBookingMutationRpcError('admin_collect_booking_payment', error);
  }

  const row = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;

  if (!row.id || !row.payment_status) {
    throw new VenueAdminMutationError(
      'Unexpected response from payment collection.',
      500
    );
  }

  return {
    id: String(row.id),
    bookingRef: String(row.booking_ref ?? ''),
    venueId: String(row.venue_id ?? ''),
    status: normalizeBookingStatus(String(row.status ?? 'confirmed')),
    paymentStatus: normalizePaymentStatus(String(row.payment_status)),
    paymentCollectedAt: row.payment_collected_at
      ? String(row.payment_collected_at)
      : undefined,
    totalPrice: Number(row.total_price ?? 0),
    notes: row.notes ? String(row.notes) : undefined,
  };
}

export type PermanentBookingStatus =
  | 'active'
  | 'paused'
  | 'cancelled'
  | 'completed';

export interface PermanentOccurrenceItem {
  id: string;
  bookingRef: string;
  permanentBookingId: string;
  facilityId: string;
  date: string;
  startTime: string;
  endTime: string;
  status: string;
  paymentStatus: PaymentCollectionStatus;
  totalPrice: number;
}

export interface PermanentReleaseItem {
  id: string;
  permanentBookingId: string;
  releaseDate: string;
  reason: string | null;
  createdAt: string;
}

export interface PermanentBookingSeriesItem {
  id: string;
  seriesRef: string;
  venueId: string;
  facilityId: string;
  facilityName: string;
  customerName: string;
  customerMobile: string;
  sport: string;
  dayOfWeek: number;
  startTime: string;
  endTime: string;
  effectiveFrom: string;
  effectiveUntil: string | null;
  durationHours: number;
  hourlyRate: number;
  pricePerOccurrence: number;
  status: PermanentBookingStatus;
  notes: string | null;
  createdAt: string;
  upcomingOccurrences: PermanentOccurrenceItem[];
  releasedDates: PermanentReleaseItem[];
}

export interface VenueAdminPermanentBookingsData {
  venueId: string | null;
  todayDate: string;
  series: PermanentBookingSeriesItem[];
}

interface PermanentBookingDbRow {
  id: string;
  series_ref: string;
  venue_id: string;
  facility_id: string;
  customer_name: string;
  customer_mobile: string;
  sport: string;
  day_of_week: number;
  start_time: string;
  end_time: string;
  effective_from: string;
  effective_until: string | null;
  duration_hours: number | string;
  hourly_rate: number | string;
  price_per_occurrence: number | string;
  status: string;
  notes: string | null;
  created_at: string;
}

interface PermanentOccurrenceDbRow {
  id: string;
  booking_ref: string;
  permanent_booking_id: string | null;
  facility_id: string;
  booking_date: string;
  start_time: string;
  end_time: string;
  status: string;
  payment_status: string;
  total_price: number | string;
}

interface PermanentReleaseDbRow {
  id: string;
  permanent_booking_id: string;
  release_date: string;
  reason: string | null;
  created_at: string;
}

const VALID_PERMANENT_STATUSES = new Set<PermanentBookingStatus>([
  'active',
  'paused',
  'cancelled',
  'completed',
]);

function normalizePermanentStatus(status: string): PermanentBookingStatus {
  if (VALID_PERMANENT_STATUSES.has(status as PermanentBookingStatus)) {
    return status as PermanentBookingStatus;
  }
  return 'active';
}

const SUPABASE_PAGE_SIZE = 1000;
const SERIES_ID_CHUNK_SIZE = 100;

async function fetchAllSupabasePages<T>(
  fetchPage: (
    from: number,
    to: number
  ) => PromiseLike<{ data: T[] | null; error: { message: string } | null }>,
  errorContext: string
): Promise<T[]> {
  const rows: T[] = [];
  let from = 0;

  while (true) {
    const to = from + SUPABASE_PAGE_SIZE - 1;
    const { data, error } = await fetchPage(from, to);
    if (error) {
      throw new Error(`${errorContext}: ${error.message}`);
    }

    const batch = data ?? [];
    rows.push(...batch);

    if (batch.length < SUPABASE_PAGE_SIZE) {
      break;
    }
    from += SUPABASE_PAGE_SIZE;
  }

  return rows;
}

function chunkArray<T>(items: T[], chunkSize: number): T[][] {
  const chunks: T[][] = [];
  for (let i = 0; i < items.length; i += chunkSize) {
    chunks.push(items.slice(i, i + chunkSize));
  }
  return chunks;
}

/**
 * Fetches read-only permanent/recurring booking series, upcoming materialized
 * occurrences, and upcoming released dates for the authorized venue.
 * - Uses authenticated SSR Supabase client (preserving auth.uid() and RLS).
 * - venue_admin: strictly enforced against profile.venue_id.
 * - super_admin: may select a valid venueId.
 */
export async function getVenueAdminPermanentBookingsData(options?: {
  venueId?: string | null;
  status?: string | null;
  facilityId?: string | null;
}): Promise<VenueAdminPermanentBookingsData> {
  const { supabase, profile } = await requireAuthenticatedAdmin();

  const rawVenueId = options?.venueId?.trim() ?? '';
  const rawStatus = options?.status?.trim().toLowerCase() ?? '';
  const rawFacilityId = options?.facilityId?.trim() ?? '';

  if (rawStatus && rawStatus !== 'all') {
    if (!VALID_PERMANENT_STATUSES.has(rawStatus as PermanentBookingStatus)) {
      throw new VenueAdminAuthError('Invalid status parameter.', 400);
    }
  }

  if (rawFacilityId && rawFacilityId !== 'all') {
    if (!UUID_REGEX.test(rawFacilityId)) {
      throw new VenueAdminAuthError('Invalid facilityId parameter.', 400);
    }
  }

  let targetVenueId: string | null = null;

  if (profile.role === 'venue_admin') {
    const assignedVenueId = String(profile.venue_id);
    if (rawVenueId) {
      if (!UUID_REGEX.test(rawVenueId)) {
        throw new VenueAdminAuthError('Invalid venueId parameter.', 400);
      }
      if (rawVenueId !== assignedVenueId) {
        throw new VenueAdminAuthError(
          'Access denied: venue administrators cannot query another venue.',
          403
        );
      }
    }
    targetVenueId = assignedVenueId;
  } else {
    if (rawVenueId) {
      if (!UUID_REGEX.test(rawVenueId)) {
        throw new VenueAdminAuthError('Invalid venueId parameter.', 400);
      }
      const { data: matchedVenue, error: venueError } = await supabase
        .from('venues')
        .select('id')
        .eq('id', rawVenueId)
        .maybeSingle<{ id: string }>();

      if (venueError) {
        throw new Error(`Failed to verify venue: ${venueError.message}`);
      }
      if (!matchedVenue) {
        throw new VenueAdminAuthError('Requested venue not found.', 404);
      }
      targetVenueId = matchedVenue.id;
    } else {
      const { data: firstVenue, error: firstVenueError } = await supabase
        .from('venues')
        .select('id')
        .order('name', { ascending: true })
        .limit(1)
        .maybeSingle<{ id: string }>();

      if (firstVenueError) {
        throw new Error(`Failed to load venues: ${firstVenueError.message}`);
      }
      targetVenueId = firstVenue?.id ?? null;
    }
  }

  const todayDate = getColomboTodayDateString();

  if (!targetVenueId) {
    if (rawFacilityId && rawFacilityId !== 'all') {
      throw new VenueAdminAuthError(
        'Requested facility not found for this venue.',
        404
      );
    }
    return {
      venueId: null,
      todayDate,
      series: [],
    };
  }

  const resolvedVenueId = targetVenueId;

  const [seriesRows, facilityRows] = await Promise.all([
    fetchAllSupabasePages<PermanentBookingDbRow>(
      (from, to) => {
        let query = supabase
          .from('permanent_bookings')
          .select(
            'id, series_ref, venue_id, facility_id, customer_name, customer_mobile, sport, day_of_week, start_time, end_time, effective_from, effective_until, duration_hours, hourly_rate, price_per_occurrence, status, notes, created_at'
          )
          .eq('venue_id', resolvedVenueId)
          .order('day_of_week', { ascending: true })
          .order('start_time', { ascending: true })
          .order('created_at', { ascending: false })
          .order('id', { ascending: true })
          .range(from, to);

        if (rawStatus && rawStatus !== 'all') {
          query = query.eq('status', rawStatus);
        }
        if (rawFacilityId && rawFacilityId !== 'all') {
          query = query.eq('facility_id', rawFacilityId);
        }

        return query.returns<PermanentBookingDbRow[]>();
      },
      'Failed to load permanent bookings'
    ),
    fetchAllSupabasePages<{ id: string; name: string }>(
      (from, to) =>
        supabase
          .from('facilities')
          .select('id, name')
          .eq('venue_id', resolvedVenueId)
          .order('id', { ascending: true })
          .range(from, to)
          .returns<{ id: string; name: string }[]>(),
      'Failed to load venue facilities'
    ),
  ]);

  const facilityNameById = new Map<string, string>(
    facilityRows.map((f) => [f.id, f.name])
  );

  if (rawFacilityId && rawFacilityId !== 'all') {
    if (!facilityNameById.has(rawFacilityId)) {
      throw new VenueAdminAuthError(
        'Requested facility not found for this venue.',
        404
      );
    }
  }

  const seriesIds = seriesRows.map((row) => row.id);

  const occurrencesBySeries = new Map<string, PermanentOccurrenceItem[]>();
  const releasesBySeries = new Map<string, PermanentReleaseItem[]>();

  if (seriesIds.length > 0) {
    const seriesIdChunks = chunkArray(seriesIds, SERIES_ID_CHUNK_SIZE);

    const chunkResults = await Promise.all(
      seriesIdChunks.map(async (chunkIds) => {
        const [occurrences, releases] = await Promise.all([
          fetchAllSupabasePages<PermanentOccurrenceDbRow>(
            (from, to) =>
              supabase
                .from('bookings')
                .select(
                  'id, booking_ref, permanent_booking_id, facility_id, booking_date, start_time, end_time, status, payment_status, total_price'
                )
                .eq('venue_id', resolvedVenueId)
                .eq('reservation_type', 'permanent_instance')
                .gte('booking_date', todayDate)
                .in('permanent_booking_id', chunkIds)
                .order('booking_date', { ascending: true })
                .order('start_time', { ascending: true })
                .order('id', { ascending: true })
                .range(from, to)
                .returns<PermanentOccurrenceDbRow[]>(),
            'Failed to load permanent booking occurrences'
          ),
          fetchAllSupabasePages<PermanentReleaseDbRow>(
            (from, to) =>
              supabase
                .from('permanent_booking_releases')
                .select('id, permanent_booking_id, release_date, reason, created_at')
                .eq('venue_id', resolvedVenueId)
                .gte('release_date', todayDate)
                .in('permanent_booking_id', chunkIds)
                .order('release_date', { ascending: true })
                .order('id', { ascending: true })
                .range(from, to)
                .returns<PermanentReleaseDbRow[]>(),
            'Failed to load permanent booking releases'
          ),
        ]);

        return { occurrences, releases };
      })
    );

    const allOccurrences = chunkResults.flatMap((c) => c.occurrences);
    const allReleases = chunkResults.flatMap((c) => c.releases);

    allOccurrences.sort((a, b) => {
      const dateCmp = a.booking_date.localeCompare(b.booking_date);
      if (dateCmp !== 0) return dateCmp;
      return String(a.start_time).localeCompare(String(b.start_time));
    });

    allReleases.sort((a, b) => a.release_date.localeCompare(b.release_date));

    for (const row of allOccurrences) {
      if (!row.permanent_booking_id) continue;
      const list = occurrencesBySeries.get(row.permanent_booking_id) ?? [];
      list.push({
        id: row.id,
        bookingRef: row.booking_ref,
        permanentBookingId: row.permanent_booking_id,
        facilityId: row.facility_id,
        date: row.booking_date,
        startTime: String(row.start_time).slice(0, 5),
        endTime: String(row.end_time).slice(0, 5),
        status: row.status,
        paymentStatus: normalizePaymentStatus(row.payment_status),
        totalPrice: Number(row.total_price ?? 0),
      });
      occurrencesBySeries.set(row.permanent_booking_id, list);
    }

    for (const row of allReleases) {
      const list = releasesBySeries.get(row.permanent_booking_id) ?? [];
      list.push({
        id: row.id,
        permanentBookingId: row.permanent_booking_id,
        releaseDate: row.release_date,
        reason: row.reason,
        createdAt: row.created_at,
      });
      releasesBySeries.set(row.permanent_booking_id, list);
    }
  }

  return {
    venueId: targetVenueId,
    todayDate,
    series: seriesRows.map((row) => ({
      id: row.id,
      seriesRef: row.series_ref,
      venueId: row.venue_id,
      facilityId: row.facility_id,
      facilityName: facilityNameById.get(row.facility_id) ?? 'Unknown Facility',
      customerName: row.customer_name,
      customerMobile: row.customer_mobile,
      sport: row.sport,
      dayOfWeek: Number(row.day_of_week),
      startTime: String(row.start_time).slice(0, 5),
      endTime: String(row.end_time).slice(0, 5),
      effectiveFrom: row.effective_from,
      effectiveUntil: row.effective_until,
      durationHours: Number(row.duration_hours),
      hourlyRate: Number(row.hourly_rate),
      pricePerOccurrence: Number(row.price_per_occurrence),
      status: normalizePermanentStatus(row.status),
      notes: row.notes,
      createdAt: row.created_at,
      upcomingOccurrences: occurrencesBySeries.get(row.id) ?? [],
      releasedDates: releasesBySeries.get(row.id) ?? [],
    })),
  };
}

export interface CreatePermanentBookingSeriesInput {
  facilityId: string;
  customerName: string;
  customerMobile: string;
  sport: string;
  dayOfWeek: number;
  startTime: string;
  endTime: string;
  effectiveFrom: string;
  effectiveUntil?: string | null;
  notes?: string;
}

export interface PermanentSeriesMutationResult {
  series: PermanentBookingSeriesItem;
  affectedOccurrences: number;
}

type PermanentSeriesRpcInvoker = (
  fn: string,
  params: Record<string, unknown>
) => Promise<{
  data: unknown;
  error: { message: string; code?: string } | null;
}>;

function mapPermanentBookingRpcError(
  operation:
    | 'create_permanent_booking_series'
    | 'pause_permanent_booking_series'
    | 'resume_permanent_booking_series'
    | 'cancel_permanent_booking_series'
    | 'release_permanent_booking_occurrence'
    | 'unrelease_permanent_booking_occurrence',
  error: { message: string; code?: string }
): VenueAdminMutationError {
  const normalized = (error.message || '').trim();
  const lower = normalized.toLowerCase();

  if (lower.includes('not found')) {
    return new VenueAdminMutationError(normalized, 404);
  }
  if (
    lower.includes('tenant violation') ||
    lower.includes('access denied') ||
    lower.includes('unauthorized') ||
    lower.includes('permission')
  ) {
    return new VenueAdminMutationError(normalized, 403);
  }
  if (
    lower.includes('overlaps') ||
    lower.includes('conflicts') ||
    lower.includes('reserved by') ||
    lower.includes('cannot pause') ||
    lower.includes('cannot resume') ||
    lower.includes('cannot cancel') ||
    lower.includes('cannot reclaim') ||
    lower.includes('already claimed') ||
    lower.includes('no confirmed occurrence') ||
    lower.includes('no released occurrence') ||
    error.code === '23P01'
  ) {
    return new VenueAdminMutationError(normalized, 409);
  }
  if (
    lower.includes('required') ||
    lower.includes('sri lankan mobile') ||
    lower.includes('not offered') ||
    lower.includes('day of week') ||
    lower.includes('aligned') ||
    lower.includes('duration') ||
    lower.includes('opening time') ||
    lower.includes('closing time') ||
    lower.includes('operating hours') ||
    lower.includes('in the past') ||
    lower.includes('past occurrence') ||
    lower.includes('does not match the recurring day') ||
    lower.includes('outside the active effective range') ||
    lower.includes('has already started') ||
    lower.includes('earlier than start date') ||
    lower.includes('no occurrence') ||
    lower.includes('effective end date') ||
    lower.includes('inactive') ||
    lower.includes('pricing') ||
    lower.includes('must be after start time')
  ) {
    return new VenueAdminMutationError(normalized, 400);
  }

  console.error('[venue-admin-permanent-booking] Unexpected RPC error', {
    operation,
    code: error.code ?? 'unknown',
    message: normalized || 'Unknown database error',
  });

  return new VenueAdminMutationError(
    'Unable to complete recurring booking operation due to an unexpected server error.',
    500
  );
}

function mapRawPermanentSeriesRow(
  row: Record<string, unknown>,
  facilityName = 'Court'
): PermanentBookingSeriesItem {
  return {
    id: String(row.id ?? ''),
    seriesRef: String(row.series_ref ?? ''),
    venueId: String(row.venue_id ?? ''),
    facilityId: String(row.facility_id ?? ''),
    facilityName,
    customerName: String(row.customer_name ?? ''),
    customerMobile: String(row.customer_mobile ?? ''),
    sport: String(row.sport ?? ''),
    dayOfWeek: Number(row.day_of_week ?? 0),
    startTime: String(row.start_time ?? '').slice(0, 5),
    endTime: String(row.end_time ?? '').slice(0, 5),
    effectiveFrom: String(row.effective_from ?? ''),
    effectiveUntil: row.effective_until ? String(row.effective_until) : null,
    durationHours: Number(row.duration_hours ?? 0),
    hourlyRate: Number(row.hourly_rate ?? 0),
    pricePerOccurrence: Number(row.price_per_occurrence ?? 0),
    status: normalizePermanentStatus(String(row.status ?? 'active')),
    notes: row.notes ? String(row.notes) : null,
    createdAt: String(row.created_at ?? ''),
    upcomingOccurrences: [],
    releasedDates: [],
  };
}

/**
 * Creates a new recurring permanent booking series via the hardened
 * create_permanent_booking_series RPC using the authenticated SSR client.
 */
export async function createVenueAdminPermanentBookingSeries(
  input: CreatePermanentBookingSeriesInput,
  requestedVenueId?: string | null
): Promise<PermanentBookingSeriesItem> {
  const { supabase, profile } = await requireAuthenticatedAdmin();

  const facilityId = (input.facilityId || '').trim();
  const customerName = (input.customerName || '').trim();
  const customerMobile = (input.customerMobile || '').trim();
  const sport = (input.sport || '').trim();
  const dayOfWeek = Number(input.dayOfWeek);
  const startTime = (input.startTime || '').trim();
  const endTime = (input.endTime || '').trim();
  const effectiveFrom = (input.effectiveFrom || '').trim();
  const effectiveUntil = input.effectiveUntil?.trim() || null;
  const notes = input.notes?.trim() || null;

  if (!isValidUuid(facilityId)) {
    throw new VenueAdminMutationError('Invalid facilityId.', 400);
  }
  if (!customerName || customerName.length > 100) {
    throw new VenueAdminMutationError(
      'Customer name is required and must be 100 characters or fewer.',
      400
    );
  }
  if (!isValidSriLankanMobile(customerMobile)) {
    throw new VenueAdminMutationError(
      'Valid Sri Lankan mobile number required (e.g., 0771234567 or +94771234567).',
      400
    );
  }
  if (!sport) {
    throw new VenueAdminMutationError('Sport is required.', 400);
  }
  if (!Number.isInteger(dayOfWeek) || dayOfWeek < 0 || dayOfWeek > 6) {
    throw new VenueAdminMutationError(
      'Day of week must be an integer between 0 (Sunday) and 6 (Saturday).',
      400
    );
  }
  if (!isValidSlotTime(startTime) || !isValidSlotTime(endTime)) {
    throw new VenueAdminMutationError(
      'Start and end times must be valid 30-minute intervals.',
      400
    );
  }
  if (!isValidBookingDate(effectiveFrom)) {
    throw new VenueAdminMutationError(
      'Effective start date must be a valid YYYY-MM-DD date.',
      400
    );
  }
  if (effectiveUntil !== null && !isValidBookingDate(effectiveUntil)) {
    throw new VenueAdminMutationError(
      'Effective end date must be a valid YYYY-MM-DD date.',
      400
    );
  }
  if (effectiveUntil !== null && effectiveUntil < effectiveFrom) {
    throw new VenueAdminMutationError(
      'Effective end date cannot be earlier than effective start date.',
      400
    );
  }
  if (notes && notes.length > 300) {
    throw new VenueAdminMutationError(
      'Notes must be 300 characters or fewer.',
      400
    );
  }

  const { data: facilityRow, error: facilityError } = await supabase
    .from('facilities')
    .select('id, venue_id, name, is_active')
    .eq('id', facilityId)
    .maybeSingle<{ id: string; venue_id: string; name: string; is_active: boolean }>();

  if (facilityError) {
    throw new VenueAdminMutationError('Unable to verify facility.', 500);
  }
  if (!facilityRow) {
    throw new VenueAdminMutationError('Facility not found.', 404);
  }

  if (profile.role === 'venue_admin') {
    if (String(profile.venue_id) !== facilityRow.venue_id) {
      throw new VenueAdminAuthError(
        'Access denied: facility belongs to another venue.',
        403
      );
    }
  } else if (requestedVenueId && requestedVenueId.trim()) {
    const trimmedVenueId = requestedVenueId.trim();
    if (!UUID_REGEX.test(trimmedVenueId)) {
      throw new VenueAdminMutationError('Invalid venueId parameter.', 400);
    }
    if (trimmedVenueId !== facilityRow.venue_id) {
      throw new VenueAdminMutationError(
        'Selected facility does not belong to the active venue.',
        400
      );
    }
  }

  const [y, m, d] = effectiveFrom.split('-').map(Number);
  const startUtc = new Date(Date.UTC(y, m - 1, d));
  const offsetDays = (dayOfWeek - startUtc.getUTCDay() + 7) % 7;
  startUtc.setUTCDate(startUtc.getUTCDate() + offsetDays);
  const testDate = startUtc.toISOString().slice(0, 10);

  if (effectiveUntil !== null && testDate > effectiveUntil) {
    throw new VenueAdminMutationError(
      'No occurrence of the selected weekday falls within the effective date range.',
      400
    );
  }

  try {
    await verifyFacilityPricingCoverage(
      supabase,
      facilityId,
      testDate,
      startTime,
      endTime
    );
  } catch (err: unknown) {
    const message =
      err instanceof Error
        ? err.message
        : 'Pricing is not configured for this facility and selected time window.';
    throw new VenueAdminMutationError(message, 400);
  }

  const normalizedMobile = normalizeSriLankanPhone(customerMobile);
  const invokeRpc = supabase.rpc.bind(supabase) as unknown as PermanentSeriesRpcInvoker;

  const { data, error } = await invokeRpc('create_permanent_booking_series', {
    p_facility_id: facilityId,
    p_customer_name: customerName,
    p_customer_mobile: normalizedMobile,
    p_sport: sport,
    p_day_of_week: dayOfWeek,
    p_start_time: startTime,
    p_end_time: endTime,
    p_effective_from: effectiveFrom,
    p_effective_until: effectiveUntil,
    p_notes: notes,
  });

  if (error) {
    throw mapPermanentBookingRpcError('create_permanent_booking_series', error);
  }

  const row = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;
  if (!row.id) {
    throw new VenueAdminMutationError(
      'Unexpected response when creating recurring series.',
      500
    );
  }

  return mapRawPermanentSeriesRow(row, facilityRow.name);
}

/**
 * Pauses an active recurring series via pause_permanent_booking_series RPC.
 */
export async function pauseVenueAdminPermanentBookingSeries(
  seriesId: string,
  reason?: string
): Promise<PermanentSeriesMutationResult> {
  const { supabase } = await requireAuthenticatedAdmin();
  const trimmedId = (seriesId || '').trim();
  if (!isValidUuid(trimmedId)) {
    throw new VenueAdminMutationError('Invalid recurring series ID.', 400);
  }

  let normalizedReason: string | null = null;
  if (reason !== undefined && reason !== null) {
    const trimmedReason = reason.trim();
    if (trimmedReason.length > 250) {
      throw new VenueAdminMutationError(
        'Pause reason must be 250 characters or fewer.',
        400
      );
    }
    normalizedReason = trimmedReason.length > 0 ? trimmedReason : null;
  }

  const invokeRpc = supabase.rpc.bind(supabase) as unknown as PermanentSeriesRpcInvoker;
  const { data, error } = await invokeRpc('pause_permanent_booking_series', {
    p_permanent_booking_id: trimmedId,
    p_reason: normalizedReason,
  });

  if (error) {
    throw mapPermanentBookingRpcError('pause_permanent_booking_series', error);
  }

  const payload = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;
  const seriesRow = (
    payload.series && typeof payload.series === 'object' ? payload.series : {}
  ) as Record<string, unknown>;

  if (!seriesRow.id) {
    throw new VenueAdminMutationError(
      'Unexpected response when pausing recurring series.',
      500
    );
  }

  return {
    series: mapRawPermanentSeriesRow(seriesRow),
    affectedOccurrences: Number(payload.cancelled_occurrences ?? 0),
  };
}

/**
 * Resumes a paused recurring series via resume_permanent_booking_series RPC.
 */
export async function resumeVenueAdminPermanentBookingSeries(
  seriesId: string
): Promise<PermanentSeriesMutationResult> {
  const { supabase } = await requireAuthenticatedAdmin();
  const trimmedId = (seriesId || '').trim();
  if (!isValidUuid(trimmedId)) {
    throw new VenueAdminMutationError('Invalid recurring series ID.', 400);
  }

  const invokeRpc = supabase.rpc.bind(supabase) as unknown as PermanentSeriesRpcInvoker;
  const { data, error } = await invokeRpc('resume_permanent_booking_series', {
    p_permanent_booking_id: trimmedId,
  });

  if (error) {
    throw mapPermanentBookingRpcError('resume_permanent_booking_series', error);
  }

  const payload = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;
  const seriesRow = (
    payload.series && typeof payload.series === 'object' ? payload.series : {}
  ) as Record<string, unknown>;

  if (!seriesRow.id) {
    throw new VenueAdminMutationError(
      'Unexpected response when resuming recurring series.',
      500
    );
  }

  const reactivated = Number(payload.reactivated_occurrences ?? 0);
  const newlyMaterialized = Number(payload.newly_materialized_occurrences ?? 0);

  return {
    series: mapRawPermanentSeriesRow(seriesRow),
    affectedOccurrences: reactivated + newlyMaterialized,
  };
}

/**
 * Cancels an active or paused recurring series via cancel_permanent_booking_series RPC.
 */
export async function cancelVenueAdminPermanentBookingSeries(
  seriesId: string,
  reason?: string
): Promise<PermanentSeriesMutationResult> {
  const { supabase } = await requireAuthenticatedAdmin();
  const trimmedId = (seriesId || '').trim();
  if (!isValidUuid(trimmedId)) {
    throw new VenueAdminMutationError('Invalid recurring series ID.', 400);
  }

  let normalizedReason: string | null = null;
  if (reason !== undefined && reason !== null) {
    const trimmedReason = reason.trim();
    if (trimmedReason.length > 250) {
      throw new VenueAdminMutationError(
        'Cancellation reason must be 250 characters or fewer.',
        400
      );
    }
    normalizedReason = trimmedReason.length > 0 ? trimmedReason : null;
  }

  const invokeRpc = supabase.rpc.bind(supabase) as unknown as PermanentSeriesRpcInvoker;
  const { data, error } = await invokeRpc('cancel_permanent_booking_series', {
    p_permanent_booking_id: trimmedId,
    p_reason: normalizedReason,
  });

  if (error) {
    throw mapPermanentBookingRpcError('cancel_permanent_booking_series', error);
  }

  const payload = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;
  const seriesRow = (
    payload.series && typeof payload.series === 'object' ? payload.series : {}
  ) as Record<string, unknown>;

  if (!seriesRow.id) {
    throw new VenueAdminMutationError(
      'Unexpected response when cancelling recurring series.',
      500
    );
  }

  return {
    series: mapRawPermanentSeriesRow(seriesRow),
    affectedOccurrences: Number(payload.cancelled_occurrences ?? 0),
  };
}

/**
 * Releases an individual upcoming materialized occurrence so casual customers
 * can book that slot, via release_permanent_booking_occurrence RPC.
 */
export async function releaseVenueAdminPermanentBookingOccurrence(
  seriesId: string,
  releaseDate: string,
  reason?: string
): Promise<PermanentReleaseItem> {
  const { supabase } = await requireAuthenticatedAdmin();

  const trimmedSeriesId = (seriesId || '').trim();
  const trimmedDate = (releaseDate || '').trim();

  if (!isValidUuid(trimmedSeriesId)) {
    throw new VenueAdminMutationError('Invalid recurring series ID.', 400);
  }
  if (!isValidBookingDate(trimmedDate)) {
    throw new VenueAdminMutationError(
      'Release date must be a valid YYYY-MM-DD date.',
      400
    );
  }

  let normalizedReason: string | undefined;
  if (reason !== undefined && reason !== null) {
    const trimmedReason = reason.trim();
    if (trimmedReason.length > 250) {
      throw new VenueAdminMutationError(
        'Release reason must be 250 characters or fewer.',
        400
      );
    }
    if (trimmedReason.length > 0) {
      normalizedReason = trimmedReason;
    }
  }

  const invokeRpc = supabase.rpc.bind(
    supabase
  ) as unknown as PermanentSeriesRpcInvoker;

  const rpcParams: Record<string, unknown> = {
    p_permanent_booking_id: trimmedSeriesId,
    p_release_date: trimmedDate,
  };
  if (normalizedReason !== undefined) {
    rpcParams.p_reason = normalizedReason;
  }

  const { data, error } = await invokeRpc(
    'release_permanent_booking_occurrence',
    rpcParams
  );

  if (error) {
    throw mapPermanentBookingRpcError(
      'release_permanent_booking_occurrence',
      error
    );
  }

  const row = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;
  if (!row.id || !row.release_date) {
    throw new VenueAdminMutationError(
      'Unexpected response when releasing recurring occurrence.',
      500
    );
  }

  return {
    id: String(row.id),
    permanentBookingId: String(row.permanent_booking_id ?? trimmedSeriesId),
    releaseDate: String(row.release_date),
    reason: row.reason ? String(row.reason) : null,
    createdAt: String(row.created_at ?? ''),
  };
}

/**
 * Restores (reclaims) a previously released occurrence via
 * unrelease_permanent_booking_occurrence RPC.
 */
export async function unreleaseVenueAdminPermanentBookingOccurrence(
  seriesId: string,
  releaseDate: string
): Promise<{ success: boolean; message: string }> {
  const { supabase } = await requireAuthenticatedAdmin();

  const trimmedSeriesId = (seriesId || '').trim();
  const trimmedDate = (releaseDate || '').trim();

  if (!isValidUuid(trimmedSeriesId)) {
    throw new VenueAdminMutationError('Invalid recurring series ID.', 400);
  }
  if (!isValidBookingDate(trimmedDate)) {
    throw new VenueAdminMutationError(
      'Release date must be a valid YYYY-MM-DD date.',
      400
    );
  }

  const invokeRpc = supabase.rpc.bind(
    supabase
  ) as unknown as PermanentSeriesRpcInvoker;

  const { data, error } = await invokeRpc(
    'unrelease_permanent_booking_occurrence',
    {
      p_permanent_booking_id: trimmedSeriesId,
      p_release_date: trimmedDate,
    }
  );

  if (error) {
    throw mapPermanentBookingRpcError(
      'unrelease_permanent_booking_occurrence',
      error
    );
  }

  const row = (data && typeof data === 'object' ? data : {}) as Record<
    string,
    unknown
  >;

  return {
    success: Boolean(row.success ?? true),
    message: String(
      row.message ?? `Occurrence on ${trimmedDate} restored successfully.`
    ),
  };
}

