import { NextResponse } from 'next/server';
import {
  calculateBookingPrice,
  isValidBookingDate,
  isValidSlotTime,
  isValidUuid,
} from '@/lib/supabase/bookings';

export async function POST(request: Request) {
  try {
    const body = (await request.json().catch(() => null)) as {
      facilityId?: unknown;
      bookingDate?: unknown;
      startTime?: unknown;
      endTime?: unknown;
    } | null;

    const facilityId = typeof body?.facilityId === 'string' ? body.facilityId : '';
    const bookingDate = typeof body?.bookingDate === 'string' ? body.bookingDate : '';
    const startTime = typeof body?.startTime === 'string' ? body.startTime : '';
    const endTime = typeof body?.endTime === 'string' ? body.endTime : '';

    if (!isValidUuid(facilityId)) {
      return NextResponse.json({ error: 'Valid facilityId UUID is required.' }, { status: 400 });
    }
    if (!isValidBookingDate(bookingDate)) {
      return NextResponse.json({ error: 'Valid bookingDate (YYYY-MM-DD) is required.' }, { status: 400 });
    }
    if (!isValidSlotTime(startTime) || !isValidSlotTime(endTime)) {
      return NextResponse.json(
        { error: 'Start and end times must be aligned to 30-minute intervals.' },
        { status: 400 }
      );
    }

    const price = await calculateBookingPrice(facilityId, bookingDate, startTime, endTime);
    return NextResponse.json(price);
  } catch (err: unknown) {
    const message =
      err instanceof Error ? err.message : 'Unable to calculate booking price.';
    return NextResponse.json({ error: message }, { status: 400 });
  }
}

