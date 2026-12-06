import { NextResponse } from 'next/server';
import {
  getVenueAdminDashboardData,
  VenueAdminAuthError,
} from '@/lib/supabase/venueAdmin';

export async function GET(request: Request) {
  try {
    const { searchParams } = new URL(request.url);
    const venueId = searchParams.get('venueId');

    const data = await getVenueAdminDashboardData(venueId);
    return NextResponse.json(data);
  } catch (err: unknown) {
    if (err instanceof VenueAdminAuthError) {
      return NextResponse.json(
        { error: err.message },
        { status: err.statusCode }
      );
    }

    return NextResponse.json(
      { error: 'Unable to load venue dashboard data.' },
      { status: 500 }
    );
  }
}

