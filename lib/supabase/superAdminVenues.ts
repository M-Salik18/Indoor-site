import { createClient } from '@/lib/supabase/server';
import { mapVenueRow, type VenueRow } from '@/lib/supabase/mappers';
import type { DistrictType, Venue } from '@/types';

const DISTRICTS: DistrictType[] = [
  'Kandy', 'Colombo', 'Gampaha', 'Kurunegala', 'Galle', 'Matara', 'Kalutara',
];
const VENUE_SELECT = 'id, name, slug, district, city, address, phone, email, description, hero_image, gallery_images, sports_offered, rating, review_count, opening_time, closing_time, opening_hours, opening_days, amenities, starting_price_per_hour, is_active';
type RpcResult = { data: unknown; error: { message: string; code?: string } | null };

export type SuperAdminVenue = Venue & {
  facilityCount: number;
  activeFacilityCount: number;
  subscriptionStatus: string | null;
};

export type SuperAdminVenuePayload = {
  name: string;
  slug: string;
  district: DistrictType;
  city: string;
  address: string;
  phone: string;
  email: string;
  description: string;
  openingTime: string;
  closingTime: string;
  startingPricePerHour: number;
  sportsOffered: string[];
  amenities: string[];
  heroImage: string;
  galleryImages: string[];
};

export class SuperAdminVenueAuthError extends Error {
  statusCode: number;
  constructor(message: string, statusCode = 403) {
    super(message);
    this.statusCode = statusCode;
  }
}

export class SuperAdminVenueMutationError extends Error {
  statusCode: number;
  constructor(message: string, statusCode = 400) {
    super(message);
    this.statusCode = statusCode;
  }
}

export async function requireSuperAdmin() {
  const supabase = await createClient();
  const { data: { user }, error: userError } = await supabase.auth.getUser();
  if (userError || !user) throw new SuperAdminVenueAuthError('Authentication required.', 401);

  const { data: profile, error: profileError } = await supabase
    .from('profiles')
    .select('role')
    .eq('id', user.id)
    .maybeSingle<{ role: string }>();
  if (profileError || profile?.role !== 'super_admin') {
    throw new SuperAdminVenueAuthError('Super administrator authorization is required.', 403);
  }
  return supabase;
}

function asString(value: unknown) {
  return typeof value === 'string' ? value.trim() : '';
}

function asStringArray(value: unknown) {
  return Array.isArray(value)
    ? value.filter((item): item is string => typeof item === 'string').map((item) => item.trim()).filter(Boolean)
    : [];
}

export function normalizeVenuePayload(input: unknown): SuperAdminVenuePayload {
  if (!input || typeof input !== 'object' || Array.isArray(input)) {
    throw new SuperAdminVenueMutationError('Invalid venue payload.');
  }
  const body = input as Record<string, unknown>;
  const district = asString(body.district) as DistrictType;
  const payload: SuperAdminVenuePayload = {
    name: asString(body.name),
    slug: asString(body.slug).toLowerCase(),
    district,
    city: asString(body.city),
    address: asString(body.address),
    phone: asString(body.phone),
    email: asString(body.email).toLowerCase(),
    description: asString(body.description),
    openingTime: asString(body.openingTime),
    closingTime: asString(body.closingTime),
    startingPricePerHour: Number(body.startingPricePerHour),
    sportsOffered: asStringArray(body.sportsOffered),
    amenities: asStringArray(body.amenities),
    heroImage: asString(body.heroImage),
    galleryImages: asStringArray(body.galleryImages),
  };

  if (!payload.name || payload.name.length > 160 || !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(payload.slug)) {
    throw new SuperAdminVenueMutationError('Name and slug are required; slug may contain lowercase letters, numbers, and hyphens only.');
  }
  if (!DISTRICTS.includes(payload.district) || !payload.city || !payload.address) {
    throw new SuperAdminVenueMutationError('District, city, and address are required.');
  }
  if (!/^[+0-9][0-9 ()-]{6,19}$/.test(payload.phone)) {
    throw new SuperAdminVenueMutationError('Enter a valid venue contact phone number.');
  }
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(payload.email)) {
    throw new SuperAdminVenueMutationError('Enter a valid venue email address.');
  }
  if (!/^\d{2}:\d{2}$/.test(payload.openingTime) || !/^\d{2}:\d{2}$/.test(payload.closingTime)) {
    throw new SuperAdminVenueMutationError('Operating hours must use HH:mm format.');
  }
  const opening = Number(payload.openingTime.slice(0, 2)) * 60 + Number(payload.openingTime.slice(3));
  const closing = payload.closingTime === '00:00' ? 1440 : Number(payload.closingTime.slice(0, 2)) * 60 + Number(payload.closingTime.slice(3));
  if (![opening, closing].every(Number.isInteger) || opening < 0 || opening > 1430 || closing <= opening || closing > 1440 || opening % 30 !== 0 || closing % 30 !== 0) {
    throw new SuperAdminVenueMutationError('Closing time must be later than opening time and both must align to :00 or :30.');
  }
  if (!Number.isFinite(payload.startingPricePerHour) || payload.startingPricePerHour < 500) {
    throw new SuperAdminVenueMutationError('Starting price must be at least LKR 500 per hour.');
  }
  if (payload.sportsOffered.length === 0) {
    throw new SuperAdminVenueMutationError('Select at least one sport.');
  }
  return payload;
}

function toRpcPayload(payload: SuperAdminVenuePayload) {
  return {
    name: payload.name,
    slug: payload.slug,
    district: payload.district,
    city: payload.city,
    address: payload.address,
    phone: payload.phone,
    email: payload.email,
    description: payload.description,
    opening_time: payload.openingTime,
    closing_time: payload.closingTime,
    starting_price_per_hour: payload.startingPricePerHour,
    sports_offered: payload.sportsOffered,
    amenities: payload.amenities,
    hero_image: payload.heroImage,
    gallery_images: payload.galleryImages,
  };
}

function mapReturnedVenue(data: unknown): Venue {
  return mapVenueRow(data as VenueRow);
}

function mapRpcError(error: { message: string; code?: string }): SuperAdminVenueMutationError {
  const message = error.message || '';
  if (error.code === '42883' || message.toLowerCase().includes('does not exist')) {
    return new SuperAdminVenueMutationError('Venue management migration is not applied on this database yet.', 503);
  }
  if (error.code === '23505') {
    return new SuperAdminVenueMutationError('A venue with this slug already exists.', 409);
  }
  if (message.toLowerCase().includes('slug') && message.toLowerCase().includes('exist')) {
    return new SuperAdminVenueMutationError('A venue with this slug already exists.', 409);
  }
  if (message.toLowerCase().includes('access denied')) return new SuperAdminVenueMutationError(message, 403);
  return new SuperAdminVenueMutationError(message || 'Venue mutation failed.', 400);
}

async function callVenueRpc(supabase: Awaited<ReturnType<typeof requireSuperAdmin>>, functionName: string, args: Record<string, unknown>): Promise<unknown> {
  const rpc = supabase.rpc as unknown as (name: string, parameters: Record<string, unknown>) => Promise<RpcResult>;
  const { data, error } = await rpc(functionName, args);
  if (error) throw mapRpcError(error);
  return data;
}

export async function createSuperAdminVenue(input: unknown) {
  const supabase = await requireSuperAdmin();
  const payload = normalizeVenuePayload(input);
  const data = await callVenueRpc(supabase, 'superadmin_create_venue', { p_payload: toRpcPayload(payload) });
  return mapReturnedVenue(data);
}

export async function updateSuperAdminVenue(venueId: string, input: unknown) {
  const supabase = await requireSuperAdmin();
  const payload = normalizeVenuePayload(input);
  const data = await callVenueRpc(supabase, 'superadmin_update_venue', {
    p_venue_id: venueId,
    p_payload: toRpcPayload(payload),
  });
  return mapReturnedVenue(data);
}

export async function setSuperAdminVenueActive(venueId: string, isActive: boolean) {
  const supabase = await requireSuperAdmin();
  const data = await callVenueRpc(supabase, 'superadmin_set_venue_active', {
    p_venue_id: venueId,
    p_is_active: isActive,
  });
  return mapReturnedVenue(data);
}

export async function listSuperAdminVenues(search: string, active: string, page: number, pageSize: number) {
  const supabase = await requireSuperAdmin();
  const safePage = Math.max(1, Math.floor(page));
  const safePageSize = Math.min(50, Math.max(1, Math.floor(pageSize)));
  const from = (safePage - 1) * safePageSize;
  let query = supabase.from('venues').select(VENUE_SELECT, { count: 'exact' }).order('name', { ascending: true }).range(from, from + safePageSize - 1);
  if (active === 'true' || active === 'false') query = query.eq('is_active', active === 'true');
  const term = search.trim().replace(/[^a-zA-Z0-9\s-]/g, ' ').replace(/\s+/g, ' ');
  if (term) query = query.or(`name.ilike.%${term}%,city.ilike.%${term}%,slug.ilike.%${term}%`);
  const { data, count, error } = await query.returns<VenueRow[]>();
  if (error) throw new Error(`Unable to load venues: ${error.message}`);
  const rows = data ?? [];
  const venues = await Promise.all(rows.map(async (row) => {
    const [facilityResult, activeFacilityResult, subscriptionResult] = await Promise.all([
      supabase.from('facilities').select('*', { count: 'exact', head: true }).eq('venue_id', row.id),
      supabase.from('facilities').select('*', { count: 'exact', head: true }).eq('venue_id', row.id).eq('is_active', true),
      supabase.from('venue_subscriptions').select('status').eq('venue_id', row.id).maybeSingle<{ status: string }>(),
    ]);
    if (facilityResult.error || activeFacilityResult.error || subscriptionResult.error) {
      throw new Error('Unable to load venue details.');
    }
    return {
      ...mapVenueRow(row),
      facilityCount: facilityResult.count ?? 0,
      activeFacilityCount: activeFacilityResult.count ?? 0,
      subscriptionStatus: subscriptionResult.data?.status ?? null,
    } satisfies SuperAdminVenue;
  }));
  return { venues, total: count ?? 0, page: safePage, pageSize: safePageSize };
}
