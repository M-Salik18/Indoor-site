import { NextResponse } from 'next/server';
import {
  cancelVenueAdminPermanentBookingSeries,
  VenueAdminAuthError,
  VenueAdminMutationError,
} from '@/lib/supabase/venueAdmin';

export async function POST(
  request: Request,
  context: { params: Promise<{ seriesId: string }> }
) {
  try {
    const { seriesId } = await context.params;

    let reason: string | undefined;
    try {
      const text = await request.text();
      if (text.trim().length > 0) {
        const parsed = JSON.parse(text) as unknown;
        if (parsed && typeof parsed === 'object' && 'reason' in parsed) {
          const rawReason = (parsed as { reason: unknown }).reason;
          if (
            rawReason !== undefined &&
            rawReason !== null &&
            typeof rawReason !== 'string'
          ) {
            return NextResponse.json(
              { error: 'Cancellation reason must be a string.' },
              { status: 400 }
            );
          }
          reason = typeof rawReason === 'string' ? rawReason : undefined;
        }
      }
    } catch {
      return NextResponse.json(
        { error: 'Invalid JSON request body.' },
        { status: 400 }
      );
    }

    const result = await cancelVenueAdminPermanentBookingSeries(
      seriesId,
      reason
    );

    return NextResponse.json({
      series: result.series,
      cancelledOccurrences: result.affectedOccurrences,
      message: `Recurring series ${result.series.seriesRef} cancelled (${result.affectedOccurrences} future occurrence(s) cancelled).`,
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
      { error: 'Unable to cancel recurring booking series.' },
      { status: 500 }
    );
  }
}

