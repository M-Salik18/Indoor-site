import { NextResponse } from 'next/server';
import {
  createVenueAdminBooking,
  VenueAdminAuthError,
  VenueAdminMutationError,
  type AdminBookingSource,
} from '@/lib/supabase/venueAdmin';

export async function POST(request: Request) {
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

    if (!body || typeof body !== 'object') {
      return NextResponse.json(
        { error: 'Invalid booking payload.' },
        { status: 400 }
      );
    }

    const payload = body as Record<string, unknown>;
    const bookingSource: AdminBookingSource =
      payload.bookingSource === 'venue_admin_phone'
        ? 'venue_admin_phone'
        : 'venue_admin_walkin';

    if (
      payload.bookingSource !== undefined &&
      payload.bookingSource !== 'venue_admin_walkin' &&
      payload.bookingSource !== 'venue_admin_phone'
    ) {
      return NextResponse.json(
        { error: 'Invalid bookingSource parameter.' },
        { status: 400 }
      );
    }

    const created = await createVenueAdminBooking({
      facilityId: typeof payload.facilityId === 'string' ? payload.facilityId : '',
      customerName:
        typeof payload.customerName === 'string' ? payload.customerName : '',
      customerMobile:
        typeof payload.customerMobile === 'string' ? payload.customerMobile : '',
      sport: typeof payload.sport === 'string' ? payload.sport : '',
      bookingDate:
        typeof payload.bookingDate === 'string' ? payload.bookingDate : '',
      startTime: typeof payload.startTime === 'string' ? payload.startTime : '',
      endTime: typeof payload.endTime === 'string' ? payload.endTime : '',
      bookingSource,
      notes: typeof payload.notes === 'string' ? payload.notes : undefined,
    });

    return NextResponse.json(
      {
        booking: created,
        message: `Booking ${created.bookingRef} created for ${created.customerName}.`,
      },
      { status: 201 }
    );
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
      { error: 'Unable to create booking.' },
      { status: 500 }
    );
  }
}

