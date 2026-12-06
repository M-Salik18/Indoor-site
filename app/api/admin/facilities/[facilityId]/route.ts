import { NextResponse } from 'next/server';
import {
  setVenueAdminFacilityActive,
  updateVenueAdminFacility,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';
import type { SportType } from '@/types';

export async function PATCH(
  request: Request,
  context: { params: Promise<{ facilityId: string }> }
) {
  try {
    const { facilityId } = await context.params;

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
        { error: 'Invalid facility update payload.' },
        { status: 400 }
      );
    }

    const payload = body as Record<string, unknown>;

    // Status toggle path (activate / deactivate)
    if (
      typeof payload.isActive === 'boolean' &&
      payload.name === undefined &&
      payload.sports === undefined
    ) {
      const facility = await setVenueAdminFacilityActive(
        facilityId,
        payload.isActive
      );

      return NextResponse.json({
        facility,
        message: facility.isActive
          ? `Facility "${facility.name}" is now active.`
          : `Facility "${facility.name}" has been deactivated.`,
      });
    }

    // Spec update path
    const facility = await updateVenueAdminFacility(facilityId, {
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
    });

    return NextResponse.json({
      facility,
      message: `Facility "${facility.name}" updated successfully.`,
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
      { error: 'Unable to update facility.' },
      { status: 500 }
    );
  }
}

