import { NextResponse } from 'next/server';
import {
  createVenueAdminPermanentBookingSeries,
  getVenueAdminPermanentBookingsData,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';

export async function GET(request: Request) {
  const { searchParams } = new URL(request.url);
  const venueId = searchParams.get('venueId');
  const status = searchParams.get('status');
  const facilityId = searchParams.get('facilityId');

  try {
    const data = await getVenueAdminPermanentBookingsData({
      venueId,
      status,
      facilityId,
    });

    return NextResponse.json(data, {
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch (err: unknown) {
    if (err instanceof VenueAdminAuthError) {
      return NextResponse.json(
        { error: err.message },
        { status: err.statusCode }
      );
    }

    console.error('[api/admin/permanent-bookings] Unexpected error:', err);
    return NextResponse.json(
      { error: 'Unable to load permanent bookings.' },
      { status: 500 }
    );
  }
}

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
        { error: 'Invalid recurring booking payload.' },
        { status: 400 }
      );
    }

    const payload = body as Record<string, unknown>;
    const created = await createVenueAdminPermanentBookingSeries(
      {
        facilityId:
          typeof payload.facilityId === 'string' ? payload.facilityId : '',
        customerName:
          typeof payload.customerName === 'string' ? payload.customerName : '',
        customerMobile:
          typeof payload.customerMobile === 'string'
            ? payload.customerMobile
            : '',
        sport: typeof payload.sport === 'string' ? payload.sport : '',
        dayOfWeek: Number(payload.dayOfWeek),
        startTime:
          typeof payload.startTime === 'string' ? payload.startTime : '',
        endTime: typeof payload.endTime === 'string' ? payload.endTime : '',
        effectiveFrom:
          typeof payload.effectiveFrom === 'string'
            ? payload.effectiveFrom
            : '',
        effectiveUntil:
          typeof payload.effectiveUntil === 'string'
            ? payload.effectiveUntil
            : null,
        notes: typeof payload.notes === 'string' ? payload.notes : undefined,
      },
      typeof payload.venueId === 'string' ? payload.venueId : null
    );

    return NextResponse.json(
      {
        series: created,
        message: `Recurring series ${created.seriesRef} created for ${created.customerName}.`,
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

    console.error('[api/admin/permanent-bookings] Unexpected create error:', err);
    return NextResponse.json(
      { error: 'Unable to create recurring booking series.' },
      { status: 500 }
    );
  }
}
