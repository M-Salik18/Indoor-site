'use client';

import React, { useEffect } from 'react';
import { useRouter } from 'next/navigation';
import { useDemo } from '@/context/DemoContext';
import VenueAdminView from '@/components/admin/VenueAdminView';
import { ShieldAlert, ArrowLeft } from 'lucide-react';

export default function VenueAdminPage() {
  const router = useRouter();
  const { currentAdmin, isHydrated } = useDemo();

  useEffect(() => {
    if (isHydrated && !currentAdmin) {
      router.push('/admin/login');
    }
  }, [isHydrated, currentAdmin, router]);

  // Loading state while hydration completes
  if (!isHydrated || !currentAdmin) {
    return (
      <div className="min-h-screen bg-slate-950 flex items-center justify-center p-6 text-slate-400 text-xs">
        <div className="flex items-center gap-2">
          <div className="w-4 h-4 border-2 border-emerald-500 border-t-transparent rounded-full animate-spin" />
          <span>Verifying administrator credentials...</span>
        </div>
      </div>
    );
  }

  // If role is neither venue_admin nor super_admin, block access
  if (currentAdmin.role !== 'venue_admin' && currentAdmin.role !== 'super_admin') {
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
          <button
            onClick={() => router.push('/admin/login')}
            className="w-full py-3 rounded-xl bg-slate-800 hover:bg-slate-700 text-white font-bold text-xs transition-colors flex items-center justify-center gap-2"
          >
            <ArrowLeft className="w-4 h-4" />
            <span>Return to Login</span>
          </button>
        </div>
      </div>
    );
  }

  return <VenueAdminView />;
}
