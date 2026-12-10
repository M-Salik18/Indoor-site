import React, { Suspense } from 'react';
import Link from 'next/link';
import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import { getSuperAdminDashboard, type SuperAdminDashboardData } from '@/lib/supabase/superAdminDashboard';
import SuperAdminView from '@/components/admin/SuperAdminView';
import { ShieldAlert, ArrowLeft, Building2 } from 'lucide-react';

async function SuperAdminServerGate() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    redirect('/admin/login');
  }

  const { data: profile } = await supabase
    .from('profiles')
    .select('id, full_name, role, venue_id')
    .eq('id', user.id)
    .maybeSingle<{ id: string; full_name: string | null; role: string; venue_id: string | null }>();

  if (profile?.role === 'venue_admin') {
    return (
      <div className="min-h-screen bg-slate-950 flex flex-col items-center justify-center p-6 text-center text-slate-200">
        <div className="max-w-md w-full bg-slate-900 border border-slate-800 rounded-3xl p-8 space-y-5 shadow-2xl">
          <div className="w-16 h-16 rounded-2xl bg-amber-500/10 border border-amber-500/30 mx-auto flex items-center justify-center text-amber-400">
            <ShieldAlert className="w-8 h-8" />
          </div>
          <div>
            <span className="text-[10px] font-bold uppercase tracking-widest text-amber-400 bg-amber-950 px-2.5 py-0.5 rounded-full border border-amber-800/40">
              Access Restricted
            </span>
            <h1 className="text-xl font-bold text-white mt-2">
              Super Admin Access Only
            </h1>
            <p className="text-xs text-slate-400 mt-2 leading-relaxed">
              You are signed in as <strong className="text-white">{profile.full_name}</strong>. Venue accounts are strictly restricted to their own indoor facility management.
            </p>
          </div>

          <Link
            href="/admin/venue"
            className="w-full py-3 rounded-xl bg-blue-600 hover:bg-blue-500 text-white font-bold text-xs transition-colors flex items-center justify-center gap-2 shadow-lg shadow-blue-600/30"
          >
            <Building2 className="w-4 h-4" />
            <span>Return to Venue Dashboard</span>
          </Link>
        </div>
      </div>
    );
  }

  if (!profile || profile.role !== 'super_admin') {
    return (
      <div className="min-h-screen bg-slate-950 flex flex-col items-center justify-center p-6 text-center text-slate-200">
        <div className="max-w-md w-full bg-slate-900 border border-slate-800 rounded-3xl p-8 space-y-5 shadow-2xl">
          <div className="w-16 h-16 rounded-2xl bg-rose-500/10 border border-rose-500/30 mx-auto flex items-center justify-center text-rose-400">
            <ShieldAlert className="w-8 h-8" />
          </div>
          <div>
            <h1 className="text-xl font-bold text-white mt-2">
              Unauthorized
            </h1>
            <p className="text-xs text-slate-400 mt-2 leading-relaxed">
              Super administrator privileges required to view this portal.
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

  let dashboard: SuperAdminDashboardData | null = null;
  let dashboardError = '';
  try {
    dashboard = await getSuperAdminDashboard(supabase);
  } catch (error) {
    dashboardError = error instanceof Error ? error.message : 'Unable to load the live dashboard.';
  }

  return <SuperAdminView liveDashboard={dashboard} dashboardError={dashboardError} />;
}

export default function SuperAdminPage() {
  return (
    <Suspense
      fallback={
        <div className="min-h-screen bg-slate-950 flex items-center justify-center p-6 text-slate-400 text-xs">
          <div className="flex items-center gap-2">
            <div className="w-4 h-4 border-2 border-purple-500 border-t-transparent rounded-full animate-spin" />
            <span>Verifying platform authority...</span>
          </div>
        </div>
      }
    >
      <SuperAdminServerGate />
    </Suspense>
  );
}
