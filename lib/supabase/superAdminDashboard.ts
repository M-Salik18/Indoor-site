import type { SupabaseClient } from '@supabase/supabase-js';

export type DashboardStatusCount = {
  status: string;
  count: number;
};

export type DashboardBooking = {
  bookingRef: string;
  venueName: string;
  facilityName: string;
  bookingDate: string;
  startTime: string;
  endTime: string;
  status: string;
  totalPrice: number;
};

export type DashboardActivity = {
  action: string;
  targetEntity: string;
  actorRole: string;
  createdAt: string;
};

export type SuperAdminDashboardData = {
  generatedAt: string;
  venues: { total: number; active: number; inactive: number };
  facilities: { total: number; active: number };
  bookings: { total: number; statusBreakdown: DashboardStatusCount[]; upcoming: DashboardBooking[] };
  subscriptions: {
    total: number;
    statusBreakdown: DashboardStatusCount[];
    activeMonthlyRevenue: number;
    verifiedRevenue: number;
  };
  recentActivity: DashboardActivity[];
};

type CountResult = { count: number | null; error: { message: string } | null };

const BOOKING_STATUSES = ['confirmed', 'completed', 'cancelled', 'no-show', 'released'];
const SUBSCRIPTION_STATUSES = ['trialing', 'active', 'past_due', 'suspended', 'cancelled'];

async function countRows(
  supabase: SupabaseClient,
  table: string,
  filterColumn?: string,
  filterValue?: string | boolean,
): Promise<number> {
  let result = supabase.from(table).select('*', { count: 'exact', head: true });
  if (filterColumn !== undefined) result = result.eq(filterColumn, filterValue);
  const countResult = result as unknown as CountResult;
  const { count, error } = await countResult;
  if (error) throw new Error(`Unable to read ${table} count: ${error.message}`);
  return count ?? 0;
}

async function countByStatus(supabase: SupabaseClient, table: string, statuses: string[]) {
  return Promise.all(
    statuses.map(async (status) => ({
      status,
      count: await countRows(supabase, table, 'status', status),
    })),
  );
}

async function sumAll(
  supabase: SupabaseClient,
  table: string,
  column: string,
  filterColumn?: string,
  filterValue?: string | boolean,
): Promise<number> {
  const pageSize = 1000;
  let offset = 0;
  let total = 0;

  while (true) {
    let query = supabase.from(table).select(column);
    if (filterColumn !== undefined) query = query.eq(filterColumn, filterValue);
    const { data, error } = await query.order('id', { ascending: true }).range(offset, offset + pageSize - 1);
    if (error) throw new Error(`Unable to read ${table} amounts: ${error.message}`);

    const rows = (data ?? []) as unknown as Array<Record<string, number | string | null>>;
    total += rows.reduce((sum, row) => sum + Number(row[column] ?? 0), 0);
    if (rows.length < pageSize) return total;
    offset += pageSize;
  }
}

function colomboDateTime() {
  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Asia/Colombo',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
    hourCycle: 'h23',
  }).formatToParts(new Date());
  const values = Object.fromEntries(parts.map(({ type, value }) => [type, value]));
  return {
    date: `${values.year}-${values.month}-${values.day}`,
    time: `${values.hour}:${values.minute}:${values.second}`,
  };
}

export async function getSuperAdminDashboard(
  supabase: SupabaseClient,
): Promise<SuperAdminDashboardData> {
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) throw new Error('Authentication is required.');

  const { data: profile, error: profileError } = await supabase
    .from('profiles')
    .select('role')
    .eq('id', user.id)
    .maybeSingle<{ role: string }>();
  if (profileError) throw new Error(`Unable to verify administrator role: ${profileError.message}`);
  if (profile?.role !== 'super_admin') throw new Error('Super administrator authorization is required.');
  const colomboNow = colomboDateTime();

  const [
    venueTotal,
    activeVenues,
    facilityTotal,
    activeFacilities,
    bookingTotal,
    bookingStatusBreakdown,
    subscriptionTotal,
    subscriptionStatusBreakdown,
    activeMonthlyRevenue,
    verifiedRevenue,
    upcomingResult,
    activityResult,
  ] = await Promise.all([
    countRows(supabase, 'venues'),
    countRows(supabase, 'venues', 'is_active', true),
    countRows(supabase, 'facilities'),
    countRows(supabase, 'facilities', 'is_active', true),
    countRows(supabase, 'bookings'),
    countByStatus(supabase, 'bookings', BOOKING_STATUSES),
    countRows(supabase, 'venue_subscriptions'),
    countByStatus(supabase, 'venue_subscriptions', SUBSCRIPTION_STATUSES),
    sumAll(supabase, 'venue_subscriptions', 'monthly_price', 'status', 'active'),
    sumAll(supabase, 'subscription_payments', 'amount', 'verification_status', 'verified'),
    supabase
      .from('bookings')
      .select('booking_ref, venue_id, facility_id, booking_date, start_time, end_time, status, total_price, venues(name), facilities(name)')
      .or(`booking_date.gt.${colomboNow.date},and(booking_date.eq.${colomboNow.date},start_time.gte.${colomboNow.time})`)
      .not('status', 'in', '(cancelled,released)')
      .order('booking_date', { ascending: true })
      .order('start_time', { ascending: true })
      .limit(8),
    supabase
      .from('audit_logs')
      .select('action, target_entity, actor_role, created_at')
      .order('created_at', { ascending: false })
      .limit(8),
  ]);

  if (upcomingResult.error) throw new Error(`Unable to read upcoming bookings: ${upcomingResult.error.message}`);
  if (activityResult.error) throw new Error(`Unable to read recent activity: ${activityResult.error.message}`);

  const upcoming = ((upcomingResult.data ?? []) as Array<Record<string, unknown>>).map((row) => ({
    bookingRef: String(row.booking_ref),
    venueName: String((row.venues as { name?: string } | null)?.name ?? 'Unknown venue'),
    facilityName: String((row.facilities as { name?: string } | null)?.name ?? 'Unknown facility'),
    bookingDate: String(row.booking_date),
    startTime: String(row.start_time),
    endTime: String(row.end_time),
    status: String(row.status),
    totalPrice: Number(row.total_price ?? 0),
  }));

  const recentActivity = ((activityResult.data ?? []) as Array<Record<string, unknown>>).map((row) => ({
    action: String(row.action),
    targetEntity: String(row.target_entity),
    actorRole: String(row.actor_role),
    createdAt: String(row.created_at),
  }));

  return {
    generatedAt: new Date().toISOString(),
    venues: { total: venueTotal, active: activeVenues, inactive: Math.max(venueTotal - activeVenues, 0) },
    facilities: { total: facilityTotal, active: activeFacilities },
    bookings: { total: bookingTotal, statusBreakdown: bookingStatusBreakdown, upcoming },
    subscriptions: {
      total: subscriptionTotal,
      statusBreakdown: subscriptionStatusBreakdown,
      activeMonthlyRevenue,
      verifiedRevenue,
    },
    recentActivity,
  };
}
