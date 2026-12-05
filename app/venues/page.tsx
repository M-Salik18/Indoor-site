import React, { Suspense } from 'react';
import VenuesListClient from '@/components/VenuesListClient';
import { getPublicVenues } from '@/lib/supabase/catalogue';
import type { Venue } from '@/types';

export const metadata = {
  title: 'Explore Indoor Sports Venues in Sri Lanka | Courtly',
  description: 'Discover and book indoor futsal turfs, badminton courts, cricket nets, and snooker clubs across Kandy, Colombo, and Gampaha.',
};

async function LiveVenuesLoader() {
  let venues: Venue[] = [];
  let loadError: string | null = null;

  try {
    venues = await getPublicVenues();
  } catch (err) {
    loadError =
      err instanceof Error
        ? err.message
        : 'Unable to load venues from the live catalogue right now.';
  }

  return <VenuesListClient initialVenues={venues} loadError={loadError} />;
}

export default function VenuesPage() {
  return (
    <Suspense fallback={
      <div className="min-h-screen bg-slate-950 flex items-center justify-center text-slate-400 text-sm">
        Loading sports venues...
      </div>
    }>
      <LiveVenuesLoader />
    </Suspense>
  );
}
