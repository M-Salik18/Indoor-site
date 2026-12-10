import { NextResponse } from 'next/server';
import {
  resumeVenueAdminPermanentBookingSeries,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';

export async function POST(
  _request: Request,
  context: { params: Promise<{ seriesId: string }> }
) {
  try {
    const { seriesId } = await context.params;
    const result = await resumeVenueAdminPermanentBookingSeries(seriesId);

    return NextResponse.json({
      series: result.series,
      restoredOccurrences: result.affectedOccurrences,
      message: `Recurring series ${result.series.seriesRef} resumed (${result.affectedOccurrences} upcoming occurrence(s) active).`,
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
      { error: 'Unable to resume recurring booking series.' },
      { status: 500 }
    );
  }
}

