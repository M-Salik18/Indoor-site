import type {
  DayType,
  DistrictType,
  Facility,
  PricingRule,
  SportType,
  Venue,
} from '@/types';

/**
 * Fallback venue hero image (uses an allowlisted host from next.config.ts)
 * when a venue record has an empty or missing hero_image.
 */
export const DEFAULT_VENUE_HERO_IMAGE =
  'https://images.unsplash.com/photo-1574629810360-7efbbe195018?auto=format&fit=crop&w=1200&q=80';

const VALID_DISTRICTS: ReadonlySet<DistrictType> = new Set<DistrictType>([
  'Kandy',
  'Colombo',
  'Gampaha',
  'Kurunegala',
  'Galle',
  'Matara',
  'Kalutara',
]);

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

const VALID_DAY_TYPES: ReadonlySet<DayType> = new Set<DayType>([
  'weekday',
  'weekend',
  'all',
]);

export interface VenueRow {
  id: string;
  name: string;
  slug: string;
  district: string;
  city: string;
  address: string;
  phone: string;
  email: string;
  description: string | null;
  hero_image: string | null;
  gallery_images: string[] | null;
  sports_offered: string[] | null;
  rating: number | string | null;
  review_count: number | string | null;
  opening_time?: string | null;
  closing_time?: string | null;
  opening_hours: string | null;
  opening_days: string | null;
  amenities: string[] | null;
  starting_price_per_hour: number | string;
  is_active: boolean;
}

export interface FacilityRow {
  id: string;
  venue_id: string;
  name: string;
  sports: string[] | null;
  slot_duration_minutes: number | string;
  buffer_minutes: number | string;
  surface_type: string | null;
  features: string[] | null;
  is_active: boolean;
}

export interface PricingRuleRow {
  id: string;
  venue_id: string;
  facility_id: string;
  day_type: string;
  start_time: string;
  end_time: string;
  price_per_hour: number | string;
}

function isDistrictType(value: string): value is DistrictType {
  return VALID_DISTRICTS.has(value as DistrictType);
}

function isSportType(value: string): value is SportType {
  return VALID_SPORTS.has(value as SportType);
}

function isDayType(value: string): value is DayType {
  return VALID_DAY_TYPES.has(value as DayType);
}

function toFiniteNumber(value: number | string | null | undefined, fallback: number): number {
  if (typeof value === 'number') {
    return Number.isFinite(value) ? value : fallback;
  }
  if (typeof value === 'string') {
    const parsed = Number(value);
    return Number.isFinite(parsed) ? parsed : fallback;
  }
  return fallback;
}

/**
 * Normalizes PostgreSQL TIME ("HH:MM:SS" or "HH:MM") to "HH:mm" expected by UI components.
 */
export function normalizePostgresTime(value: string | null | undefined): string {
  if (!value) return '00:00';
  const trimmed = value.trim();
  const match = /^(\d{2}:\d{2})/.exec(trimmed);
  return match ? match[1] : trimmed;
}

function sanitizeStringArray(values: string[] | null | undefined): string[] {
  if (!Array.isArray(values)) return [];
  return values.map((item) => item.trim()).filter((item) => item.length > 0);
}

export function mapVenueRow(row: VenueRow): Venue {
  const galleryImages = sanitizeStringArray(row.gallery_images);
  const rawHero = row.hero_image?.trim() ?? '';
  const heroImage = rawHero || galleryImages[0] || DEFAULT_VENUE_HERO_IMAGE;

  const sportsOffered = sanitizeStringArray(row.sports_offered).filter(isSportType);
  const district: DistrictType = isDistrictType(row.district) ? row.district : 'Colombo';

  return {
    id: row.id,
    name: row.name,
    slug: row.slug,
    district,
    city: row.city,
    address: row.address,
    phone: row.phone,
    email: row.email,
    description: row.description?.trim() ?? '',
    heroImage,
    galleryImages: galleryImages.length > 0 ? galleryImages : [heroImage],
    sportsOffered,
    rating: toFiniteNumber(row.rating, 5.0),
    reviewCount: Math.max(0, Math.trunc(toFiniteNumber(row.review_count, 0))),
    openingTime: row.opening_time ? normalizePostgresTime(row.opening_time) : undefined,
    closingTime: row.closing_time ? normalizePostgresTime(row.closing_time) : undefined,
    openingHours: row.opening_hours?.trim() || '06:00 AM – 12:00 AM',
    openingDays: row.opening_days?.trim() || 'Monday to Sunday (All 7 Days)',
    amenities: sanitizeStringArray(row.amenities),
    startingPricePerHour: toFiniteNumber(row.starting_price_per_hour, 2000),
    isActive: Boolean(row.is_active),
  };
}

export function mapFacilityRow(row: FacilityRow): Facility {
  const surfaceType = row.surface_type?.trim() ?? '';

  return {
    id: row.id,
    venueId: row.venue_id,
    name: row.name,
    sports: sanitizeStringArray(row.sports).filter(isSportType),
    slotDurationMinutes: Math.max(30, Math.trunc(toFiniteNumber(row.slot_duration_minutes, 60))),
    bufferMinutes: Math.max(0, Math.trunc(toFiniteNumber(row.buffer_minutes, 0))),
    isActive: Boolean(row.is_active),
    surfaceType: surfaceType || undefined,
    features: sanitizeStringArray(row.features),
  };
}

export function mapPricingRuleRow(row: PricingRuleRow): PricingRule {
  const dayType: DayType = isDayType(row.day_type) ? row.day_type : 'all';

  return {
    id: row.id,
    venueId: row.venue_id,
    facilityId: row.facility_id,
    dayType,
    startTime: normalizePostgresTime(row.start_time),
    endTime: normalizePostgresTime(row.end_time),
    pricePerHour: toFiniteNumber(row.price_per_hour, 2000),
  };
}

