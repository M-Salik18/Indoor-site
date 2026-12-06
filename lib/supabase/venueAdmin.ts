import { createClient } from '@/lib/supabase/server';
import {
  mapFacilityRow,
  mapVenueRow,
  type FacilityRow,
  type VenueRow,
} from '@/lib/supabase/mappers';
import type {
  BookingStatus,
  DemoBooking,
  Facility,
  PaymentCollectionStatus,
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
      bookings: [],
      subscription: null,
    };
  }

  const [venueRes, facilitiesRes, bookingsRes, subscriptionRes] =
    await Promise.all([
      supabase
        .from('venues')
        .select(
          'id, name, slug, district, city, address, phone, email, description, hero_image, gallery_images, sports_offered, rating, review_count, opening_hours, opening_days, amenities, starting_price_per_hour, is_active'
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
    bookings,
    subscription,
  };
}

