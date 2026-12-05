import React, { Suspense } from 'react';
import HomeClient from '@/components/HomeClient';
import FeaturedVenues from '@/components/FeaturedVenues';
import { getPublicVenues } from '@/lib/supabase/catalogue';
import type { Venue } from '@/types';

async function LiveFeaturedVenuesSection() {
  let venues: Venue[] = [];
  let loadError: string | null = null;

  try {
    venues = await getPublicVenues();
  } catch (err) {
    loadError =
      err instanceof Error
        ? err.message
        : 'Unable to load featured venues right now.';
  }

  return <FeaturedVenues venues={venues} loadError={loadError} />;
}

export default function HomePage() {
  return (
    <main className="flex-1 flex flex-col bg-slate-950">
      <HomeClient />
      <Suspense
        fallback={
          <section className="py-12 bg-slate-950 border-t border-slate-900 text-center text-xs text-slate-400">
            Loading featured venues...
          </section>
        }
      >
        <LiveFeaturedVenuesSection />
      </Suspense>
    </main>
  );
}
