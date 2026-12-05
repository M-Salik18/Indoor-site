import { NextResponse } from 'next/server';
import {
  getFacilitySlotAvailability,
  isValidBookingDate,
  isValidUuid,
} from '@/lib/supabase/bookings';

export async function GET(request: Request) {
  try {
    const { searchParams } = new URL(request.url);
    const facilityId = searchParams.get('facilityId') ?? '';
    const date = searchParams.get('date') ?? '';

    if (!isValidUuid(facilityId)) {
      return NextResponse.json(
        { error: 'Valid facilityId UUID is required.' },
        { status: 400 }
      );
    }

    if (!isValidBookingDate(date)) {
      return NextResponse.json(
        { error: 'Valid date (YYYY-MM-DD) is required.' },
        { status: 400 }
      );
    }

    const slots = await getFacilitySlotAvailability(facilityId, date);
    return NextResponse.json({ slots });
  } catch {
    return NextResponse.json(
      { error: 'Unable to retrieve slot availability.' },
      { status: 500 }
    );
  }
}

