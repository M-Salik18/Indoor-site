import React, { Suspense } from 'react';
import Link from 'next/link';
import { io } from 'next/cache';
import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import VenueAdminView, { type ServerAdminContext } from '@/components/admin/VenueAdminView';
import {
  getVenueAdminDashboardData,
  type VenueAdminDashboardData,
} from '@/lib/supabase/venueAdmin';
import { ShieldAlert, ArrowLeft } from 'lucide-react';

async function VenueAdminServerGate() {
  await io();
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    redirect('/admin/login');
  }

  const { data: profile } = await supabase
    .from('profiles')
    .select('id, full_name, phone, role, venue_id')
    .eq('id', user.id)
    .maybeSingle<{
      id: string;
      full_name: string | null;
      phone: string | null;
      role: string;
      venue_id: string | null;
    }>();

  const role = profile?.role;
  const venueId = profile?.venue_id ? String(profile.venue_id) : null;

  if (!profile || (role !== 'venue_admin' && role !== 'super_admin')) {
    return (
      <div className="min-h-screen bg-slate-950 flex flex-col items-center justify-center p-6 text-center text-slate-200">
        <div className="max-w-md w-full bg-slate-900 border border-slate-800 rounded-3xl p-8 space-y-5 shadow-2xl">
          <div className="w-16 h-16 rounded-2xl bg-amber-500/10 border border-amber-500/30 mx-auto flex items-center justify-center text-amber-400">
            <ShieldAlert className="w-8 h-8" />
          </div>
          <div>
            <span className="text-[10px] font-bold uppercase tracking-widest text-amber-400 bg-amber-950 px-2.5 py-0.5 rounded-full border border-amber-800/40">
              Access Denied
            </span>
            <h1 className="text-xl font-bold text-white mt-2">
              Unauthorized Role
            </h1>
            <p className="text-xs text-slate-400 mt-2 leading-relaxed">
              Your account does not have venue administration privileges.
            </p>
          </div>
          <Link
            href="/admin/login"
            className="w-full py-3 rounded-xl bg-slate-800 hover:bg-slate-700 text-white font-bold text-xs transition-colors flex items-center justify-center gap-2"
          >
            <ArrowLeft className="w-4 h-4" />
            <span>Return to Login</span>
          </Link>
        </div>
      </div>
    );
  }

  if (role === 'venue_admin' && !venueId) {
    return (
      <div className="min-h-screen bg-slate-950 flex flex-col items-center justify-center p-6 text-center text-slate-200">
        <div className="max-w-md w-full bg-slate-900 border border-slate-800 rounded-3xl p-8 space-y-5 shadow-2xl">
          <div className="w-16 h-16 rounded-2xl bg-amber-500/10 border border-amber-500/30 mx-auto flex items-center justify-center text-amber-400">
            <ShieldAlert className="w-8 h-8" />
          </div>
          <div>
            <h1 className="text-xl font-bold text-white mt-2">
              No Venue Assigned
            </h1>
            <p className="text-xs text-slate-400 mt-2 leading-relaxed">
              Your venue administrator account is not linked to an indoor sports venue. Contact a Super Administrator.
            </p>
          </div>
          <Link
            href="/admin/login"
            className="w-full py-3 rounded-xl bg-slate-800 hover:bg-slate-700 text-white font-bold text-xs transition-colors flex items-center justify-center gap-2"
          >
            <ArrowLeft className="w-4 h-4" />
            <span>Return to Login</span>
          </Link>
        </div>
      </div>
    );
  }

  const serverAdmin: ServerAdminContext = {
    id: String(profile.id),
    fullName: String(profile.full_name || 'Venue Administrator'),
    phone: profile.phone ? String(profile.phone) : null,
    role,
    venueId,
    email: user.email || '',
  };

  let initialData: VenueAdminDashboardData | null = null;
  let initialLoadError: string | null = null;

  try {
    initialData = await getVenueAdminDashboardData(
      role === 'venue_admin' ? venueId : undefined
    );
  } catch (err) {
    initialLoadError =
      err instanceof Error
        ? err.message
        : 'Unable to load venue dashboard data from Supabase.';
  }

  return (
    <VenueAdminView
      serverAdmin={serverAdmin}
      initialData={initialData}
      initialLoadError={initialLoadError}
    />
  );
}

export default function VenueAdminPage() {
  return (
    <Suspense
      fallback={
        <div className="min-h-screen bg-slate-950 flex items-center justify-center p-6 text-slate-400 text-xs">
          <div className="flex items-center gap-2">
            <div className="w-4 h-4 border-2 border-emerald-500 border-t-transparent rounded-full animate-spin" />
            <span>Verifying administrator credentials...</span>
          </div>
        </div>
      }
    >
      <VenueAdminServerGate />
    </Suspense>
  );
}
