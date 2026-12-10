import { NextResponse } from 'next/server';
import {
  releaseVenueAdminPermanentBookingOccurrence,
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
        { error: 'Invalid release payload.' },
        { status: 400 }
      );
    }

    const payload = body as Record<string, unknown>;
    const releaseDate =
      typeof payload.releaseDate === 'string' ? payload.releaseDate : '';

    if (
      payload.reason !== undefined &&
      payload.reason !== null &&
      typeof payload.reason !== 'string'
    ) {
      return NextResponse.json(
        { error: 'Release reason must be a string.' },
        { status: 400 }
      );
    }

    const release = await releaseVenueAdminPermanentBookingOccurrence(
      seriesId,
      releaseDate,
      typeof payload.reason === 'string' ? payload.reason : undefined
    );

    return NextResponse.json({
      release,
      message: `Occurrence on ${release.releaseDate} released for customer bookings.`,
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
      { error: 'Unable to release recurring occurrence.' },
      { status: 500 }
    );
  }
}

