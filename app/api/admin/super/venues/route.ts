import { NextResponse } from 'next/server';
import { revalidatePath } from 'next/cache';
import {
  createSuperAdminVenue,
  listSuperAdminVenues,
  SuperAdminVenueAuthError,
  SuperAdminVenueMutationError,
} from '@/lib/supabase/superAdminVenues';

function errorResponse(error: unknown, fallback: string) {
  if (error instanceof SuperAdminVenueAuthError || error instanceof SuperAdminVenueMutationError) {
    return NextResponse.json({ error: error.message }, { status: error.statusCode });
  }
  return NextResponse.json({ error: fallback }, { status: 500 });
}

export async function GET(request: Request) {
  try {
    const url = new URL(request.url);
    const result = await listSuperAdminVenues(
      url.searchParams.get('search') ?? '',
      url.searchParams.get('active') ?? 'all',
      Number(url.searchParams.get('page') ?? 1),
      Number(url.searchParams.get('pageSize') ?? 10),
    );
    return NextResponse.json(result, { headers: { 'Cache-Control': 'private, no-store' } });
  } catch (error) {
    return errorResponse(error, 'Unable to load live venues.');
  }
}

export async function POST(request: Request) {
  try {
    let body: unknown;
    try { body = await request.json(); } catch { return NextResponse.json({ error: 'Invalid JSON request body.' }, { status: 400 }); }
    const venue = await createSuperAdminVenue(body);
    revalidatePath('/venues');
    revalidatePath('/admin/super');
    return NextResponse.json({ venue, message: 'Venue created successfully.' }, { status: 201 });
  } catch (error) {
    return errorResponse(error, 'Unable to create venue.');
  }
}
