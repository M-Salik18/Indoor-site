'use client';

import { useCallback, useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import { Building2, Check, ChevronLeft, ChevronRight, Edit3, Loader2, Plus, RefreshCw, Search, X } from 'lucide-react';
import type { DistrictType } from '@/types';
import type { SuperAdminVenue } from '@/lib/supabase/superAdminVenues';

const districts: DistrictType[] = ['Kandy', 'Colombo', 'Gampaha', 'Kurunegala', 'Galle', 'Matara', 'Kalutara'];
const emptyForm = {
  name: '', slug: '', district: 'Colombo' as DistrictType, city: '', address: '', phone: '', email: '', description: '',
  openingTime: '06:00', closingTime: '00:00', startingPricePerHour: '2000', sportsOffered: 'Football, Badminton', amenities: '', heroImage: '', galleryImages: '',
};
type VenueForm = typeof emptyForm;

function formFromVenue(venue: SuperAdminVenue): VenueForm {
  return {
    name: venue.name, slug: venue.slug, district: venue.district, city: venue.city, address: venue.address, phone: venue.phone, email: venue.email,
    description: venue.description, openingTime: venue.openingTime ?? '06:00', closingTime: venue.closingTime ?? '00:00', startingPricePerHour: String(venue.startingPricePerHour),
    sportsOffered: venue.sportsOffered.join(', '), amenities: venue.amenities.join(', '), heroImage: venue.heroImage, galleryImages: venue.galleryImages.join(', '),
  };
}

function payloadFromForm(form: VenueForm) {
  return {
    ...form,
    startingPricePerHour: Number(form.startingPricePerHour),
    sportsOffered: form.sportsOffered.split(',').map((item) => item.trim()).filter(Boolean),
    amenities: form.amenities.split(',').map((item) => item.trim()).filter(Boolean),
    galleryImages: form.galleryImages.split(',').map((item) => item.trim()).filter(Boolean),
  };
}

export default function LiveSuperAdminVenues() {
  const router = useRouter();
  const [venues, setVenues] = useState<SuperAdminVenue[]>([]);
  const [total, setTotal] = useState(0);
  const [page, setPage] = useState(1);
  const [search, setSearch] = useState('');
  const [active, setActive] = useState('all');
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [editing, setEditing] = useState<SuperAdminVenue | null>(null);
  const [isFormOpen, setIsFormOpen] = useState(false);
  const [form, setForm] = useState<VenueForm>(emptyForm);
  const [confirmVenue, setConfirmVenue] = useState<SuperAdminVenue | null>(null);
  const [confirmTarget, setConfirmTarget] = useState(false);
  const pageSize = 10;
  const pageCount = Math.max(1, Math.ceil(total / pageSize));

  const loadVenues = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      const params = new URLSearchParams({ search, active, page: String(page), pageSize: String(pageSize) });
      const response = await fetch(`/api/admin/super/venues?${params.toString()}`, { credentials: 'same-origin', cache: 'no-store' });
      const result = await response.json() as { venues?: SuperAdminVenue[]; total?: number; error?: string };
      if (!response.ok) throw new Error(result.error ?? 'Unable to load live venues.');
      setVenues(result.venues ?? []);
      setTotal(result.total ?? 0);
    } catch (loadError) {
      setError(loadError instanceof Error ? loadError.message : 'Unable to load live venues.');
    } finally {
      setLoading(false);
    }
  }, [active, page, search]);

  useEffect(() => { void loadVenues(); }, [loadVenues]);

  const openCreate = () => { setEditing(null); setForm(emptyForm); setNotice(''); setIsFormOpen(true); };
  const openEdit = (venue: SuperAdminVenue) => { setEditing(venue); setForm(formFromVenue(venue)); setNotice(''); setIsFormOpen(true); };
  const closeForm = () => { setEditing(null); setIsFormOpen(false); };

  const submitForm = async (event: React.FormEvent) => {
    event.preventDefault();
    setSaving(true); setError('');
    try {
      const response = await fetch(editing ? `/api/admin/super/venues/${editing.id}` : '/api/admin/super/venues', {
        method: editing ? 'PATCH' : 'POST', headers: { 'Content-Type': 'application/json' }, credentials: 'same-origin', body: JSON.stringify(payloadFromForm(form)),
      });
      const result = await response.json() as { message?: string; error?: string };
      if (!response.ok) throw new Error(result.error ?? 'Unable to save venue.');
      closeForm(); setNotice(result.message ?? 'Venue saved.'); await loadVenues(); router.refresh();
    } catch (saveError) {
      setError(saveError instanceof Error ? saveError.message : 'Unable to save venue.');
    } finally { setSaving(false); }
  };

  const confirmToggle = async () => {
    if (!confirmVenue) return;
    setSaving(true); setError('');
    try {
      const response = await fetch(`/api/admin/super/venues/${confirmVenue.id}`, {
        method: 'PATCH', headers: { 'Content-Type': 'application/json' }, credentials: 'same-origin', body: JSON.stringify({ isActive: confirmTarget }),
      });
      const result = await response.json() as { message?: string; error?: string };
      if (!response.ok) throw new Error(result.error ?? 'Unable to change venue status.');
      setConfirmVenue(null); setNotice(result.message ?? 'Venue status updated.'); await loadVenues(); router.refresh();
    } catch (toggleError) {
      setError(toggleError instanceof Error ? toggleError.message : 'Unable to change venue status.');
    } finally { setSaving(false); }
  };

  const field = (key: keyof VenueForm, label: string, type = 'text') => (
    <label className="block text-xs">
      <span className="block font-bold uppercase tracking-wider text-slate-300 mb-1.5">{label} *</span>
      <input required={key !== 'description' && key !== 'heroImage' && key !== 'galleryImages' && key !== 'amenities'} type={type} value={form[key]} onChange={(event) => setForm((current) => ({ ...current, [key]: event.target.value }))} className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-white focus:outline-none focus:border-purple-500" />
    </label>
  );

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row gap-3 items-stretch sm:items-end justify-between bg-slate-900 border border-slate-800 rounded-2xl p-4">
        <div className="flex flex-col sm:flex-row gap-3 flex-1">
          <label className="flex-1 text-xs"><span className="block text-[10px] font-bold uppercase tracking-wider text-slate-400 mb-1">Search venues</span><span className="relative block"><Search className="w-4 h-4 absolute left-3 top-2.5 text-slate-500" /><input value={search} onChange={(event) => { setPage(1); setSearch(event.target.value); }} placeholder="Name, city, or slug" className="w-full bg-slate-950 border border-slate-800 rounded-xl pl-9 pr-3 py-2.5 text-white text-xs focus:outline-none focus:border-purple-500" /></span></label>
          <label className="w-full sm:w-44 text-xs"><span className="block text-[10px] font-bold uppercase tracking-wider text-slate-400 mb-1">Status</span><select value={active} onChange={(event) => { setPage(1); setActive(event.target.value); }} className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-white text-xs focus:outline-none focus:border-purple-500"><option value="all">All venues</option><option value="true">Active only</option><option value="false">Inactive only</option></select></label>
        </div>
        <div className="flex gap-2"><button onClick={() => void loadVenues()} className="px-3 py-2.5 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-200 text-xs font-bold flex items-center gap-1.5"><RefreshCw className="w-3.5 h-3.5" />Refresh</button><button onClick={openCreate} className="px-3 py-2.5 rounded-xl bg-purple-600 hover:bg-purple-500 text-white text-xs font-bold flex items-center gap-1.5"><Plus className="w-3.5 h-3.5" />Register Venue</button></div>
      </div>
      {notice && <div className="p-3 rounded-xl bg-emerald-950/50 border border-emerald-500/30 text-emerald-200 text-xs">{notice}</div>}
      {error && <div className="p-3 rounded-xl bg-rose-950/50 border border-rose-500/30 text-rose-200 text-xs">{error}</div>}
      <div className="bg-slate-900 border border-slate-800 rounded-3xl overflow-hidden shadow-xl">
        {loading ? <div className="p-12 flex justify-center text-slate-400 text-xs items-center gap-2"><Loader2 className="w-4 h-4 animate-spin" />Loading live venues...</div> : venues.length === 0 ? <div className="p-12 text-center text-slate-500 text-xs"><Building2 className="w-8 h-8 mx-auto mb-3 text-slate-600" />No venues match the current filters.</div> : <div className="overflow-x-auto"><table className="w-full text-left text-xs text-slate-300"><thead className="bg-slate-950 text-slate-400 uppercase text-[10px] tracking-wider border-b border-slate-800"><tr><th className="py-3 px-4">Venue</th><th className="py-3 px-4">Location</th><th className="py-3 px-4">Facilities</th><th className="py-3 px-4">Subscription</th><th className="py-3 px-4">Status</th><th className="py-3 px-4 text-right">Actions</th></tr></thead><tbody className="divide-y divide-slate-800/80">{venues.map((venue) => <tr key={venue.id} className="hover:bg-slate-950/40"><td className="py-3.5 px-4"><div className="font-bold text-white">{venue.name}</div><div className="text-[11px] text-slate-500">/{venue.slug}</div></td><td className="py-3.5 px-4"><div>{venue.city}, {venue.district}</div><div className="text-[11px] text-slate-500 truncate max-w-56">{venue.address}</div></td><td className="py-3.5 px-4 font-mono">{venue.activeFacilityCount} active / {venue.facilityCount} total</td><td className="py-3.5 px-4"><span className="px-2 py-1 rounded-lg bg-slate-800 text-[10px] uppercase">{venue.subscriptionStatus?.replace('_', ' ') ?? 'Not configured'}</span></td><td className="py-3.5 px-4"><span className={`px-2.5 py-1 rounded-full text-[10px] font-bold uppercase ${venue.isActive ? 'bg-emerald-500/20 text-emerald-300' : 'bg-slate-800 text-slate-500'}`}>{venue.isActive ? 'Active' : 'Inactive'}</span></td><td className="py-3.5 px-4"><div className="flex items-center justify-end gap-2"><button onClick={() => openEdit(venue)} className="px-2.5 py-1.5 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-200 font-semibold inline-flex items-center gap-1"><Edit3 className="w-3 h-3" />Details / Edit</button><button onClick={() => { setConfirmVenue(venue); setConfirmTarget(!venue.isActive); }} className={`px-2.5 py-1.5 rounded-lg font-semibold ${venue.isActive ? 'bg-amber-900/50 text-amber-200' : 'bg-emerald-900/50 text-emerald-200'}`}>{venue.isActive ? 'Deactivate' : 'Activate'}</button></div></td></tr>)}</tbody></table></div>}
        {!loading && total > 0 && <div className="flex items-center justify-between border-t border-slate-800 px-4 py-3 text-xs text-slate-400"><span>{total} live venues · page {page} of {pageCount}</span><div className="flex gap-2"><button disabled={page <= 1} onClick={() => setPage((current) => current - 1)} className="p-2 rounded-lg bg-slate-800 disabled:opacity-40"><ChevronLeft className="w-4 h-4" /></button><button disabled={page >= pageCount} onClick={() => setPage((current) => current + 1)} className="p-2 rounded-lg bg-slate-800 disabled:opacity-40"><ChevronRight className="w-4 h-4" /></button></div></div>}
      </div>

      {isFormOpen && <div className="fixed inset-0 z-50 bg-slate-950/80 backdrop-blur-sm flex items-center justify-center p-4"><div className="w-full max-w-3xl max-h-[90vh] overflow-y-auto bg-slate-900 border border-slate-800 rounded-3xl p-6 shadow-2xl"><div className="flex items-center justify-between mb-5"><div><h3 className="text-base font-bold text-white">{editing ? 'Edit Venue Details' : 'Register New Venue'}</h3><p className="text-xs text-slate-400 mt-1">Saved through the authenticated super-admin venue workflow.</p></div><button onClick={closeForm} className="p-2 rounded-lg bg-slate-800 text-slate-400 hover:text-white"><X className="w-4 h-4" /></button></div><form onSubmit={submitForm} className="space-y-4"><div className="grid grid-cols-1 sm:grid-cols-2 gap-3">{field('name', 'Venue name')}{field('slug', 'Unique slug')}<label className="block text-xs"><span className="block font-bold uppercase tracking-wider text-slate-300 mb-1.5">District *</span><select required value={form.district} onChange={(event) => setForm((current) => ({ ...current, district: event.target.value as DistrictType }))} className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-white"><option value="">Select district</option>{districts.map((item) => <option key={item} value={item}>{item}</option>)}</select></label>{field('city', 'City')}{field('address', 'Address')}{field('phone', 'Contact phone', 'tel')}{field('email', 'Contact email', 'email')}{field('openingTime', 'Opening time', 'time')}{field('closingTime', 'Closing time', 'time')}{field('startingPricePerHour', 'Starting price / hour', 'number')}{field('sportsOffered', 'Sports (comma separated)')}{field('amenities', 'Amenities (comma separated)')}</div><label className="block text-xs"><span className="block font-bold uppercase tracking-wider text-slate-300 mb-1.5">Description</span><textarea value={form.description} onChange={(event) => setForm((current) => ({ ...current, description: event.target.value }))} className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-white" rows={3} /></label><div className="pt-3 border-t border-slate-800 flex justify-end gap-2"><button type="button" onClick={closeForm} className="px-4 py-2 rounded-xl bg-slate-800 text-slate-300">Cancel</button><button disabled={saving} type="submit" className="px-5 py-2 rounded-xl bg-purple-600 text-white font-bold flex items-center gap-2">{saving && <Loader2 className="w-4 h-4 animate-spin" />}<Check className="w-4 h-4" />Save Venue</button></div></form></div></div>}
      {confirmVenue && <div className="fixed inset-0 z-50 bg-slate-950/80 backdrop-blur-sm flex items-center justify-center p-4"><div className="w-full max-w-md bg-slate-900 border border-slate-800 rounded-3xl p-6 shadow-2xl"><h3 className="text-base font-bold text-white">{confirmTarget ? 'Activate' : 'Deactivate'} {confirmVenue.name}?</h3><p className="text-xs text-slate-400 mt-2 leading-relaxed">This changes marketplace visibility only. Existing bookings, facilities, and recurring booking records are preserved; no booking is cancelled.</p><div className="flex justify-end gap-2 mt-5"><button onClick={() => setConfirmVenue(null)} className="px-4 py-2 rounded-xl bg-slate-800 text-slate-300">Cancel</button><button disabled={saving} onClick={() => void confirmToggle()} className="px-4 py-2 rounded-xl bg-purple-600 text-white font-bold">Confirm</button></div></div></div>}
    </div>
  );
}
