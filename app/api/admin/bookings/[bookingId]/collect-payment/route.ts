import { NextResponse } from 'next/server';
import {
  collectVenueAdminBookingPayment,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';

export async function POST(
  request: Request,
  context: { params: Promise<{ bookingId: string }> }
) {
  try {
    const { bookingId } = await context.params;

    let notes: string | undefined;
    try {
      const text = await request.text();
      if (text.trim().length > 0) {
        const parsed = JSON.parse(text) as unknown;
        if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
          return NextResponse.json(
            { error: 'Invalid JSON request body.' },
            { status: 400 }
          );
        }
        if ('notes' in parsed) {
          const rawNotes = (parsed as { notes: unknown }).notes;
          if (
            rawNotes !== undefined &&
            rawNotes !== null &&
            typeof rawNotes !== 'string'
          ) {
            return NextResponse.json(
              { error: 'Collection notes must be a string.' },
              { status: 400 }
            );
          }
          notes = typeof rawNotes === 'string' ? rawNotes : undefined;
        }
      }
    } catch {
      return NextResponse.json(
        { error: 'Invalid JSON request body.' },
        { status: 400 }
      );
    }

    const collected = await collectVenueAdminBookingPayment(bookingId, notes);

    return NextResponse.json({
      booking: collected,
      message: `Payment collected for ${collected.bookingRef || collected.id} (LKR ${collected.totalPrice.toLocaleString()}).`,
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
      { error: 'Unable to record payment collection.' },
      { status: 500 }
    );
  }
}

