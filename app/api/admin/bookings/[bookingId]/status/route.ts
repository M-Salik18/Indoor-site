import { NextResponse } from 'next/server';
import {
  updateVenueAdminBookingStatus,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';

export async function PATCH(
  request: Request,
  context: { params: Promise<{ bookingId: string }> }
) {
  try {
    const { bookingId } = await context.params;

    let body: unknown;
    try {
      body = await request.json();
    } catch {
      return NextResponse.json(
        { error: 'Invalid JSON request body.' },
        { status: 400 }
      );
    }

    const status =
      body && typeof body === 'object' && 'status' in body
        ? (body as { status: unknown }).status
        : null;

    if (status !== 'completed' && status !== 'no-show') {
      return NextResponse.json(
        { error: 'Status must be either "completed" or "no-show".' },
        { status: 400 }
      );
    }

    const updated = await updateVenueAdminBookingStatus(bookingId, status);

    return NextResponse.json({
      booking: updated,
      message: `Booking ${updated.bookingRef || updated.id} marked as ${updated.status}.`,
    });
  } catch (err: unknown) {
    if (err instanceof VenueAdminAuthError || err instanceof VenueAdminMutationError) {
      return NextResponse.json(
        { error: err.message },
        { status: err.statusCode }
      );
    }

    return NextResponse.json(
      { error: 'Unable to update booking status.' },
      { status: 500 }
    );
  }
}

