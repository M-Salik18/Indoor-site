import { NextResponse } from 'next/server';
import {
  unreleaseVenueAdminPermanentBookingOccurrence,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';

export async function POST(
  request: Request,
  context: { params: Promise<{ seriesId: string }> }
) {
  try {
    const { seriesId } = await context.params;

    let body: unknown;
    try {
      body = await request.json();
    } catch {
      return NextResponse.json(
        { error: 'Invalid JSON request body.' },
        { status: 400 }
      );
    }

    if (!body || typeof body !== 'object') {
      return NextResponse.json(
        { error: 'Invalid restore payload.' },
        { status: 400 }
      );
    }

    const payload = body as Record<string, unknown>;
    const releaseDate =
      typeof payload.releaseDate === 'string' ? payload.releaseDate : '';

    const result = await unreleaseVenueAdminPermanentBookingOccurrence(
      seriesId,
      releaseDate
    );

    return NextResponse.json(result);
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
      { error: 'Unable to restore recurring occurrence.' },
      { status: 500 }
    );
  }
}

