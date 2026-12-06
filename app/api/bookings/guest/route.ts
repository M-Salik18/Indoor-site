import { NextResponse } from 'next/server';
import { createGuestBooking } from '@/lib/supabase/bookings';

export async function POST(request: Request) {
  try {
    const body = (await request.json().catch(() => null)) as {
      facilityId?: unknown;
      verificationToken?: unknown;
      customerName?: unknown;
      customerMobile?: unknown;
      sport?: unknown;
      bookingDate?: unknown;
      startTime?: unknown;
      endTime?: unknown;
      notes?: unknown;
    } | null;

    const facilityId = typeof body?.facilityId === 'string' ? body.facilityId : '';
    const verificationToken =
      typeof body?.verificationToken === 'string' ? body.verificationToken : '';
    const customerName =
      typeof body?.customerName === 'string' ? body.customerName : '';
    const customerMobile =
      typeof body?.customerMobile === 'string' ? body.customerMobile : '';
    const sport = typeof body?.sport === 'string' ? body.sport : '';
    const bookingDate =
      typeof body?.bookingDate === 'string' ? body.bookingDate : '';
    const startTime = typeof body?.startTime === 'string' ? body.startTime : '';
    const endTime = typeof body?.endTime === 'string' ? body.endTime : '';
    const notes = typeof body?.notes === 'string' ? body.notes : undefined;

    const booking = await createGuestBooking({
      facilityId,
      verificationToken,
      customerName,
      customerMobile,
      sport,
      bookingDate,
      startTime,
      endTime,
      notes,
    });

    return NextResponse.json({ success: true, booking }, { status: 201 });
  } catch (err: unknown) {
    const rawMessage =
      err instanceof Error ? err.message : 'Unable to create booking.';
    const lower = rawMessage.toLowerCase();

    if (
      lower.includes('already booked') ||
      lower.includes('overlap') ||
      lower.includes('permanent booking') ||
      lower.includes('conflict') ||
      lower.includes('exclusion')
    ) {
      return NextResponse.json(
        {
          success: false,
          error: 'This time slot is no longer available. Please select another slot.',
        },
        { status: 409 }
      );
    }

    if (
      lower.includes('verification token') ||
      lower.includes('phone number') ||
      lower.includes('facility') ||
      lower.includes('venue') ||
      lower.includes('duration') ||
      lower.includes('opening') ||
      lower.includes('closing') ||
      lower.includes('sport') ||
      lower.includes('past') ||
      lower.includes('30-minute') ||
      lower.includes('customer name') ||
      lower.includes('notes')
    ) {
      return NextResponse.json(
        { success: false, error: rawMessage },
        { status: 400 }
      );
    }

    return NextResponse.json(
      { success: false, error: 'Unable to complete booking right now. Please try again.' },
      { status: 400 }
    );
  }
}

