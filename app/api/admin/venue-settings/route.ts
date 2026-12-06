import { NextResponse } from 'next/server';
import { revalidatePath } from 'next/cache';
import {
  updateVenueAdminSettings,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';
import type { DistrictType } from '@/types';

export async function PATCH(request: Request) {
  try {
    let body: unknown;
    try {
      body = await request.json();
    } catch {
      return NextResponse.json(
        { error: 'Invalid JSON request body.' },
        { status: 400 }
      );
    }

    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      return NextResponse.json(
        { error: 'Invalid venue settings payload.' },
        { status: 400 }
      );
    }

    const payload = body as Record<string, unknown>;
    const updatedVenue = await updateVenueAdminSettings(
      {
        name: typeof payload.name === 'string' ? payload.name : '',
        district: payload.district as DistrictType,
        city: typeof payload.city === 'string' ? payload.city : '',
        address: typeof payload.address === 'string' ? payload.address : '',
        phone: typeof payload.phone === 'string' ? payload.phone : '',
        email: typeof payload.email === 'string' ? payload.email : '',
        description:
          typeof payload.description === 'string' ? payload.description : '',
        openingTime:
          typeof payload.openingTime === 'string' ? payload.openingTime : '',
        closingTime:
          typeof payload.closingTime === 'string' ? payload.closingTime : '',
      },
      typeof payload.venueId === 'string' ? payload.venueId : null
    );

    revalidatePath('/venues');
    if (updatedVenue.slug) {
      revalidatePath(`/venues/${updatedVenue.slug}`);
    }

    return NextResponse.json({
      venue: updatedVenue,
      message: 'Venue settings updated successfully.',
    });
  } catch (err: unknown) {
    if (
      err instanceof VenueAdminAuthError ||
      err instanceof VenueAdminMutationError
    ) {
      return NextResponse.json(
        { error: err.message },
        { status: err.statusCode }
      );
    }

    return NextResponse.json(
      { error: 'Unable to update venue settings.' },
      { status: 500 }
    );
  }
}

