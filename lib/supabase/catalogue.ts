import { cache } from 'react';
import { createClient } from '@supabase/supabase-js';
import type { Facility, PricingRule, Venue } from '@/types';
import {
  mapFacilityRow,
  mapPricingRuleRow,
  mapVenueRow,
  type FacilityRow,
  type PricingRuleRow,
  type VenueRow,
} from '@/lib/supabase/mappers';

export interface PublicVenueDetail {
  venue: Venue;
  facilities: Facility[];
  pricingRules: PricingRule[];
}

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const VENUE_PUBLIC_COLUMNS = [
  'id',
  'name',
  'slug',
  'district',
  'city',
  'address',
  'phone',
  'email',
  'description',
  'hero_image',
  'gallery_images',
  'sports_offered',
  'rating',
  'review_count',
  'opening_hours',
  'opening_days',
  'amenities',
  'starting_price_per_hour',
  'is_active',
].join(', ');

const FACILITY_PUBLIC_COLUMNS = [
  'id',
  'venue_id',
  'name',
  'sports',
  'slot_duration_minutes',
  'buffer_minutes',
  'surface_type',
  'features',
  'is_active',
].join(', ');

const PRICING_RULE_PUBLIC_COLUMNS = [
  'id',
  'venue_id',
  'facility_id',
  'day_type',
  'start_time',
  'end_time',
  'price_per_hour',
].join(', ');

/**
 * Creates a stateless, public (anon) Supabase client for reading public catalogue data.
 * Uses only public URL and publishable/anon key; never uses SUPABASE_SERVICE_ROLE_KEY.
 */
function createPublicCatalogueClient() {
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

/**
 * Fetches all active public venues ordered consistently by rating (desc) then name (asc).
 */
export async function getPublicVenues(): Promise<Venue[]> {
  const supabase = createPublicCatalogueClient();

  const { data, error } = await supabase
    .from('venues')
    .select(VENUE_PUBLIC_COLUMNS)
    .eq('is_active', true)
    .order('rating', { ascending: false })
    .order('name', { ascending: true })
    .returns<VenueRow[]>();

  if (error) {
    throw new Error(`Failed to fetch public venues: ${error.message}`);
  }

  return (data ?? []).map(mapVenueRow);
}

/**
 * Fetches an active public venue by UUID or slug along with its active facilities
 * and pricing rules scoped strictly to that active venue and its active facilities.
 * Wrapped in React.cache() for per-request deduplication across generateMetadata()
 * and streamed Server Component rendering without persistent cross-request caching.
 * Returns null if no matching active venue exists.
 */
export const getPublicVenueDetail = cache(async (
  slugOrId: string
): Promise<PublicVenueDetail | null> => {
  const identifier = slugOrId.trim();
  if (!identifier) {
    return null;
  }

  const supabase = createPublicCatalogueClient();
  const isUuid = UUID_REGEX.test(identifier);

  const venueQuery = supabase
    .from('venues')
    .select(VENUE_PUBLIC_COLUMNS)
    .eq('is_active', true);

  const { data: venueRow, error: venueError } = await (isUuid
    ? venueQuery.eq('id', identifier)
    : venueQuery.eq('slug', identifier)
  ).maybeSingle<VenueRow>();

  if (venueError) {
    throw new Error(`Failed to fetch public venue detail: ${venueError.message}`);
  }

  if (!venueRow) {
    return null;
  }

  const { data: facilityRows, error: facilitiesError } = await supabase
    .from('facilities')
    .select(FACILITY_PUBLIC_COLUMNS)
    .eq('venue_id', venueRow.id)
    .eq('is_active', true)
    .order('name', { ascending: true })
    .returns<FacilityRow[]>();

  if (facilitiesError) {
    throw new Error(`Failed to fetch venue facilities: ${facilitiesError.message}`);
  }

  const facilities = (facilityRows ?? []).map(mapFacilityRow);

  if (facilities.length === 0) {
    return {
      venue: mapVenueRow(venueRow),
      facilities: [],
      pricingRules: [],
    };
  }

  const activeFacilityIds = facilities.map((f) => f.id);

  // Explicitly restrict pricing_rules to the active venue and its active facilities
  // because pricing_rules SELECT RLS policy is USING (TRUE).
  const { data: pricingRows, error: pricingError } = await supabase
    .from('pricing_rules')
    .select(PRICING_RULE_PUBLIC_COLUMNS)
    .eq('venue_id', venueRow.id)
    .in('facility_id', activeFacilityIds)
    .order('day_type', { ascending: true })
    .order('start_minutes', { ascending: true })
    .returns<PricingRuleRow[]>();

  if (pricingError) {
    throw new Error(`Failed to fetch venue pricing rules: ${pricingError.message}`);
  }

  return {
    venue: mapVenueRow(venueRow),
    facilities,
    pricingRules: (pricingRows ?? []).map(mapPricingRuleRow),
  };
});

