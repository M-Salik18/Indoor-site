import { NextResponse } from 'next/server';
import { revalidatePath } from 'next/cache';
import {
  setSuperAdminVenueActive,
  SuperAdminVenueAuthError,
  SuperAdminVenueMutationError,
  updateSuperAdminVenue,
} from '@/lib/supabase/superAdminVenues';

export async function PATCH(request: Request, context: { params: Promise<{ venueId: string }> }) {
  try {
    const { venueId } = await context.params;
    let body: unknown;
    try { body = await request.json(); } catch { return NextResponse.json({ error: 'Invalid JSON request body.' }, { status: 400 }); }
    const payload = body && typeof body === 'object' && !Array.isArray(body) ? body as Record<string, unknown> : null;
    if (payload && typeof payload.isActive === 'boolean' && Object.keys(payload).length === 1) {
      const venue = await setSuperAdminVenueActive(venueId, payload.isActive);
      revalidatePath('/venues');
      revalidatePath('/admin/super');
      return NextResponse.json({ venue, message: payload.isActive ? 'Venue activated.' : 'Venue deactivated.' });
    }
    const venue = await updateSuperAdminVenue(venueId, body);
    revalidatePath('/venues');
    revalidatePath('/admin/super');
    return NextResponse.json({ venue, message: 'Venue updated successfully.' });
  } catch (error) {
    if (error instanceof SuperAdminVenueAuthError || error instanceof SuperAdminVenueMutationError) {
      return NextResponse.json({ error: error.message }, { status: error.statusCode });
    }
    return NextResponse.json({ error: 'Unable to update venue.' }, { status: 500 });
  }
}
