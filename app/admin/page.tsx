import React, { Suspense } from 'react';
import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';

async function AdminRedirectGate(): Promise<React.ReactNode> {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    redirect('/admin/login');
  }

  const { data: profile } = await supabase
    .from('profiles')
    .select('role, venue_id')
    .eq('id', user.id)
    .maybeSingle<{ role: string; venue_id: string | null }>();

  if (profile?.role === 'super_admin') {
    redirect('/admin/super');
  }

  if (profile?.role === 'venue_admin' && profile.venue_id) {
    redirect('/admin/venue');
  }

  redirect('/admin/login');
  return null;
}

export default function AdminIndexPage() {
  return (
    <Suspense
      fallback={
        <div className="min-h-screen bg-slate-950 flex items-center justify-center text-slate-400 text-xs">
          Directing to admin portal...
        </div>
      }
    >
      <AdminRedirectGate />
    </Suspense>
  );
}
