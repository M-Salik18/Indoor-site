import React from 'react';
import Link from 'next/link';
import VenueCard from '@/components/VenueCard';
import type { Venue } from '@/types';
import { AlertCircle, Building2, ChevronRight, Sparkles } from 'lucide-react';

interface FeaturedVenuesProps {
  venues: Venue[];
  loadError?: string | null;
}

export default function FeaturedVenues({
  venues,
  loadError = null,
}: FeaturedVenuesProps) {
  const activeVenues = venues.filter((v) => v.isActive).slice(0, 4);

  return (
    <section className="py-12 sm:py-16 bg-slate-950 border-t border-slate-900">
      <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8">
        
        {/* Section Header */}
        <div className="flex flex-col sm:flex-row sm:items-end justify-between mb-10 gap-4">
          <div>
            <div className="inline-flex items-center gap-1.5 px-2.5 py-0.5 rounded-full bg-emerald-500/10 border border-emerald-500/20 text-emerald-400 text-xs font-semibold mb-2">
              <Sparkles className="w-3.5 h-3.5" />
              <span>Verified Sports Venues</span>
            </div>
            <h2 className="text-2xl sm:text-3xl font-black text-white tracking-tight">
              Featured Indoor Sports Venues
            </h2>
            <p className="text-slate-400 text-sm mt-1 max-w-xl">
              Inspect verified pitches, check transparent hourly pricing rules, and explore indoor venues across Sri Lanka.
            </p>
          </div>

          <Link
            href="/venues"
            className="text-xs font-bold text-emerald-400 hover:text-emerald-300 flex items-center gap-1 group self-start sm:self-auto"
          >
            <span>Explore All Venues</span>
            <ChevronRight className="w-4 h-4 group-hover:translate-x-0.5 transition-transform" />
          </Link>
        </div>

        {/* Venues Grid, Error State, or Empty State */}
        {loadError ? (
          <div className="rounded-2xl bg-slate-900 border border-rose-500/30 p-6 text-center space-y-2">
            <div className="w-10 h-10 rounded-xl bg-rose-500/10 border border-rose-500/30 mx-auto flex items-center justify-center text-rose-400">
              <AlertCircle className="w-5 h-5" />
            </div>
            <h3 className="text-sm font-bold text-white">Featured Venues Temporarily Unavailable</h3>
            <p className="text-xs text-slate-400 max-w-md mx-auto">
              We couldn&apos;t load the live venue catalogue right now. You can retry or visit the{' '}
              <Link href="/venues" className="text-emerald-400 underline hover:text-emerald-300">
                venues directory
              </Link>
              .
            </p>
          </div>
        ) : activeVenues.length === 0 ? (
          <div className="rounded-2xl bg-slate-900 border border-slate-800 p-8 text-center space-y-2">
            <div className="w-10 h-10 rounded-xl bg-slate-800 mx-auto flex items-center justify-center text-slate-400">
              <Building2 className="w-5 h-5" />
            </div>
            <h3 className="text-sm font-bold text-white">No Featured Venues Available Yet</h3>
            <p className="text-xs text-slate-400 max-w-md mx-auto">
              Active indoor sports venues will appear here once published.
            </p>
          </div>
        ) : (
          <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-6">
            {activeVenues.map((venue) => (
              <VenueCard key={venue.id} venue={venue} />
            ))}
          </div>
        )}

        {/* Owner Callout banner */}
        <div className="mt-12 rounded-2xl bg-gradient-to-r from-slate-900 via-slate-900 to-slate-950 border border-slate-800 p-6 flex flex-col md:flex-row items-center justify-between gap-6">
          <div className="space-y-1 text-center md:text-left">
            <h3 className="text-base font-bold text-white flex items-center justify-center md:justify-start gap-2">
              <span>Are you an indoor sports venue owner in Sri Lanka?</span>
            </h3>
            <p className="text-xs text-slate-400 max-w-2xl">
              Eliminate double-bookings, automate your court schedule, and accept reservations 24/7 without changing your pay-at-venue process.
            </p>
          </div>
          <Link
            href="/admin/venue"
            className="px-5 py-2.5 rounded-xl bg-blue-600 hover:bg-blue-500 text-white font-bold text-xs shadow-lg shadow-blue-600/20 transition-all shrink-0"
          >
            Open Venue Admin Portal →
          </Link>
        </div>

      </div>
    </section>
  );
}
