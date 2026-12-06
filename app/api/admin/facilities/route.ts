import { NextResponse } from 'next/server';
import {
  createVenueAdminFacility,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';
import type { SportType } from '@/types';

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
        { error: 'Invalid facility payload.' },
        { status: 400 }
      );
    }

    const payload = body as Record<string, unknown>;
    const facility = await createVenueAdminFacility(
      {
        name: typeof payload.name === 'string' ? payload.name : '',
        sports: Array.isArray(payload.sports)
          ? (payload.sports as SportType[])
          : [],
        slotDurationMinutes: Number(payload.slotDurationMinutes),
        bufferMinutes: Number(payload.bufferMinutes ?? 0),
        surfaceType:
          typeof payload.surfaceType === 'string' ? payload.surfaceType : '',
        features: Array.isArray(payload.features)
          ? (payload.features as string[])
          : [],
      },
      typeof payload.venueId === 'string' ? payload.venueId : null
    );

    return NextResponse.json(
      {
        facility,
        message: `Facility "${facility.name}" created successfully.`,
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
      { error: 'Unable to create facility.' },
      { status: 500 }
    );
  }
}

