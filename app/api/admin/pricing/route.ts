import { NextResponse } from 'next/server';
import {
  createVenueAdminPricingRule,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';
import type { DayType } from '@/types';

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
        { error: 'Invalid pricing rule payload.' },
        { status: 400 }
      );
    }

    const payload = body as Record<string, unknown>;
    const rule = await createVenueAdminPricingRule({
      facilityId:
        typeof payload.facilityId === 'string' ? payload.facilityId : '',
      dayType: payload.dayType as DayType,
      startTime: typeof payload.startTime === 'string' ? payload.startTime : '',
      endTime: typeof payload.endTime === 'string' ? payload.endTime : '',
      pricePerHour: Number(payload.pricePerHour),
    });

    return NextResponse.json(
      {
        rule,
        message: 'Pricing rule created successfully.',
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
      { error: 'Unable to create pricing rule.' },
      { status: 500 }
    );
  }
}

