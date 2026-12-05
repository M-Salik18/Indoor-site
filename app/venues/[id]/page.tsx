import React, { Suspense } from 'react';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import type { Metadata } from 'next';
import { AlertCircle, ArrowLeft } from 'lucide-react';
import VenueDetailClient from '@/components/VenueDetailClient';
import { getPublicVenueDetail } from '@/lib/supabase/catalogue';

interface VenuePageProps {
  params: Promise<{ id: string }>;
}

export async function generateMetadata({
  params,
}: VenuePageProps): Promise<Metadata> {
  const { id } = await params;

  try {
    const detail = await getPublicVenueDetail(id);
    if (!detail) {
      return {
        title: 'Venue Not Found | Courtly',
      };
    }

    return {
      title: `${detail.venue.name} | Courtly`,
      description:
        detail.venue.description ||
        `Explore indoor sports facilities, hourly rates, and amenities at ${detail.venue.name} in ${detail.venue.city}, ${detail.venue.district}.`,
    };
  } catch {
    return {
      title: 'Indoor Sports Venue | Courtly',
    };
  }
}

async function LiveVenueDetailLoader({
  params,
}: {
  params: Promise<{ id: string }>;
}) {
  const { id } = await params;

  let detail: Awaited<ReturnType<typeof getPublicVenueDetail>> = null;
  let loadError: string | null = null;

  try {
    detail = await getPublicVenueDetail(id);
  } catch (err) {
    loadError =
      err instanceof Error
        ? err.message
        : 'Unable to load venue details right now.';
  }

  if (loadError) {
    return (
      <div className="min-h-screen bg-slate-950 text-slate-200 flex items-center justify-center p-6">
        <div className="max-w-md w-full bg-slate-900 border border-rose-500/30 rounded-3xl p-8 text-center space-y-4 shadow-2xl">
          <div className="w-12 h-12 rounded-2xl bg-rose-500/10 border border-rose-500/30 mx-auto flex items-center justify-center text-rose-400">
            <AlertCircle className="w-6 h-6" />
          </div>
          <div>
            <h1 className="text-lg font-bold text-white">Unable to Load Venue</h1>
            <p className="text-xs text-slate-400 mt-1">
              We couldn&apos;t retrieve this venue from the live catalogue right now. Please try again shortly.
            </p>
          </div>
          <Link
            href="/venues"
            className="inline-flex items-center gap-1.5 px-4 py-2.5 rounded-xl bg-slate-800 hover:bg-slate-700 text-white text-xs font-bold transition-colors"
          >
            <ArrowLeft className="w-3.5 h-3.5" />
            <span>Back to All Venues</span>
          </Link>
        </div>
      </div>
    );
  }

  if (!detail) {
    notFound();
  }

  return (
    <VenueDetailClient
      venue={detail.venue}
      facilities={detail.facilities}
      pricingRules={detail.pricingRules}
    />
  );
}

export default function VenuePage({ params }: VenuePageProps) {
  return (
    <Suspense
      fallback={
        <div className="min-h-screen bg-slate-950 flex items-center justify-center text-slate-400 text-sm">
          Loading venue details...
        </div>
      }
    >
      <LiveVenueDetailLoader params={params} />
    </Suspense>
  );
}
