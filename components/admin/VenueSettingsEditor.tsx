'use client';

import React, { useEffect, useState } from 'react';
import type { DistrictType, Venue } from '@/types';
import {
  AlertCircle,
  Check,
  Info,
  Loader2,
  Save,
} from 'lucide-react';

interface VenueSettingsEditorProps {
  venue: Venue;
  isSuperAdmin?: boolean;
  onVenueUpdated: () => Promise<unknown> | void;
}

const DISTRICTS: { value: DistrictType; label: string }[] = [
  { value: 'Kandy', label: 'Kandy (Central)' },
  { value: 'Colombo', label: 'Colombo (Western)' },
  { value: 'Gampaha', label: 'Gampaha (Western)' },
  { value: 'Kurunegala', label: 'Kurunegala (North West)' },
  { value: 'Galle', label: 'Galle (Southern)' },
  { value: 'Matara', label: 'Matara (Southern)' },
  { value: 'Kalutara', label: 'Kalutara (Western)' },
];

const OPENING_TIME_OPTIONS = (() => {
  const opts: string[] = [];
  for (let h = 0; h < 24; h += 1) {
    opts.push(`${String(h).padStart(2, '0')}:00`);
    opts.push(`${String(h).padStart(2, '0')}:30`);
  }
  return opts;
})();

const CLOSING_TIME_OPTIONS = [...OPENING_TIME_OPTIONS.slice(1), '00:00'];

function toMinutes(hhmm: string): number {
  const [hStr, mStr = '0'] = hhmm.split(':');
  const h = Number(hStr);
  const m = Number(mStr);
  return h === 0 && m === 0 ? 1440 : h * 60 + m;
}

export default function VenueSettingsEditor({
  venue,
  isSuperAdmin = false,
  onVenueUpdated,
}: VenueSettingsEditorProps) {
  const [name, setName] = useState(venue.name);
  const [district, setDistrict] = useState<DistrictType>(venue.district);
  const [city, setCity] = useState(venue.city);
  const [address, setAddress] = useState(venue.address);
  const [phone, setPhone] = useState(venue.phone);
  const [email, setEmail] = useState(venue.email);
  const [openingTime, setOpeningTime] = useState(venue.openingTime || '06:00');
  const [closingTime, setClosingTime] = useState(venue.closingTime || '00:00');
  const [description, setDescription] = useState(venue.description);

  const [isDirty, setIsDirty] = useState(false);
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const [savedMessage, setSavedMessage] = useState<string | null>(null);
  const [warningMessage, setWarningMessage] = useState<string | null>(null);

  // Sync form when switching to a different venue
  useEffect(() => {
    setName(venue.name);
    setDistrict(venue.district);
    setCity(venue.city);
    setAddress(venue.address);
    setPhone(venue.phone);
    setEmail(venue.email);
    setOpeningTime(venue.openingTime || '06:00');
    setClosingTime(venue.closingTime || '00:00');
    setDescription(venue.description);
    setIsDirty(false);
    setErrorMsg(null);
    setSavedMessage(null);
    setWarningMessage(null);
  }, [venue.id]); // eslint-disable-line react-hooks/exhaustive-deps

  // Sync cleanly from refreshed server data when form has no unsaved edits
  useEffect(() => {
    if (isDirty) return;
    setName(venue.name);
    setDistrict(venue.district);
    setCity(venue.city);
    setAddress(venue.address);
    setPhone(venue.phone);
    setEmail(venue.email);
    setOpeningTime(venue.openingTime || '06:00');
    setClosingTime(venue.closingTime || '00:00');
    setDescription(venue.description);
  }, [venue, isDirty]);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (isSubmitting) return;

    setErrorMsg(null);
    setSavedMessage(null);
    setWarningMessage(null);

    if (name.trim().length < 2) {
      setErrorMsg('Venue business name must be at least 2 characters.');
      return;
    }
    if (city.trim().length < 2) {
      setErrorMsg('City / town is required.');
      return;
    }
    if (address.trim().length < 5) {
      setErrorMsg('Full physical address is required.');
      return;
    }
    if (phone.trim().length < 7) {
      setErrorMsg('Valid contact phone is required.');
      return;
    }
    if (!email.trim().includes('@')) {
      setErrorMsg('Valid contact email is required.');
      return;
    }

    const openMin = toMinutes(openingTime);
    const closeMin = toMinutes(closingTime);
    if (closeMin <= openMin) {
      setErrorMsg('Closing time must be later than opening time.');
      return;
    }

    setIsSubmitting(true);

    try {
      const bodyPayload: Record<string, unknown> = {
        name: name.trim(),
        district,
        city: city.trim(),
        address: address.trim(),
        phone: phone.trim(),
        email: email.trim(),
        description: description.trim(),
        openingTime,
        closingTime,
      };

      if (isSuperAdmin) {
        bodyPayload.venueId = venue.id;
      }

      const response = await fetch('/api/admin/venue-settings', {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(bodyPayload),
      });

      const payload = (await response.json().catch(() => ({}))) as {
        venue?: Venue;
        message?: string;
        error?: string;
      };

      if (!response.ok || !payload.venue) {
        setErrorMsg(payload.error || 'Unable to save venue settings.');
        return;
      }

      setIsDirty(false);
      setSavedMessage(payload.message || 'Venue settings updated successfully.');

      const refreshed = await Promise.resolve(onVenueUpdated()).catch(
        () => null
      );
      if (!refreshed) {
        setWarningMessage(
          'Settings saved, but refreshing the dashboard failed. Reload to see updated venue details.'
        );
      }
    } catch {
      setErrorMsg('Network error while saving venue settings.');
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <div className="space-y-8 max-w-4xl">
      {/* Header */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4 pb-4 border-b border-slate-800">
        <div>
          <span className="text-xs font-bold text-emerald-400 uppercase tracking-widest">
            Profile & Operating Hours
          </span>
          <h2 className="text-xl sm:text-2xl font-black text-white mt-1">
            Venue Settings & Information
          </h2>
          <p className="text-xs text-slate-400 mt-1">
            Updates to this profile and daily operating hours reflect live on the public marketplace and booking availability.
          </p>
        </div>

        {savedMessage && (
          <div className="p-2.5 rounded-xl bg-emerald-500/20 border border-emerald-500/40 text-emerald-400 text-xs font-bold flex items-center gap-2">
            <Check className="w-4 h-4 shrink-0" />
            <span>{savedMessage}</span>
          </div>
        )}
      </div>

      {errorMsg && (
        <div className="p-3.5 rounded-2xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-start gap-2">
          <AlertCircle className="w-4 h-4 shrink-0 mt-0.5 text-rose-400" />
          <span>{errorMsg}</span>
        </div>
      )}

      {warningMessage && (
        <div className="p-3.5 rounded-2xl bg-amber-500/10 border border-amber-500/30 text-amber-300 text-xs flex items-start gap-2">
          <AlertCircle className="w-4 h-4 shrink-0 mt-0.5 text-amber-400" />
          <span>{warningMessage}</span>
        </div>
      )}

      {/* Settings Form */}
      <form
        onSubmit={handleSubmit}
        className="bg-slate-900 border border-slate-800 rounded-3xl p-6 sm:p-8 space-y-6 shadow-xl text-xs"
      >
        <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
          <div>
            <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
              Venue Business Name *
            </label>
            <input
              type="text"
              maxLength={120}
              value={name}
              onChange={(e) => {
                setName(e.target.value);
                setIsDirty(true);
              }}
              className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3.5 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
            />
          </div>

          <div>
            <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
              District *
            </label>
            <select
              value={district}
              onChange={(e) => {
                setDistrict(e.target.value as DistrictType);
                setIsDirty(true);
              }}
              className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3.5 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
            >
              {DISTRICTS.map((d) => (
                <option key={d.value} value={d.value}>
                  {d.label}
                </option>
              ))}
            </select>
          </div>
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
          <div>
            <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
              Town / City *
            </label>
            <input
              type="text"
              maxLength={80}
              value={city}
              onChange={(e) => {
                setCity(e.target.value);
                setIsDirty(true);
              }}
              className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3.5 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
            />
          </div>

          <div>
            <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
              Public Contact Hotline (Visible on Bookings) *
            </label>
            <input
              type="text"
              maxLength={30}
              value={phone}
              onChange={(e) => {
                setPhone(e.target.value);
                setIsDirty(true);
              }}
              className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3.5 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
            />
          </div>
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
          <div>
            <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
              Full Physical Address *
            </label>
            <input
              type="text"
              maxLength={250}
              value={address}
              onChange={(e) => {
                setAddress(e.target.value);
                setIsDirty(true);
              }}
              className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3.5 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
            />
          </div>

          <div>
            <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
              Contact Email *
            </label>
            <input
              type="email"
              maxLength={120}
              value={email}
              onChange={(e) => {
                setEmail(e.target.value);
                setIsDirty(true);
              }}
              className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3.5 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
            />
          </div>
        </div>

        {/* Daily Operating Hours */}
        <div className="p-4 rounded-2xl bg-slate-950 border border-slate-800 space-y-3">
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
            <div>
              <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                Daily Opening Time (Asia/Colombo)
              </label>
              <select
                value={openingTime}
                onChange={(e) => {
                  setOpeningTime(e.target.value);
                  setIsDirty(true);
                }}
                className="w-full bg-slate-900 border border-slate-800 rounded-xl px-3.5 py-2.5 text-xs text-white font-mono focus:outline-none focus:border-emerald-500"
              >
                {OPENING_TIME_OPTIONS.map((t) => (
                  <option key={t} value={t}>
                    {t}
                  </option>
                ))}
              </select>
            </div>

            <div>
              <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                Daily Closing Time (Asia/Colombo)
              </label>
              <select
                value={closingTime}
                onChange={(e) => {
                  setClosingTime(e.target.value);
                  setIsDirty(true);
                }}
                className="w-full bg-slate-900 border border-slate-800 rounded-xl px-3.5 py-2.5 text-xs text-white font-mono focus:outline-none focus:border-emerald-500"
              >
                {CLOSING_TIME_OPTIONS.map((t) => (
                  <option key={t} value={t}>
                    {t === '00:00' ? '00:00 (Midnight)' : t}
                  </option>
                ))}
              </select>
            </div>
          </div>

          <div className="flex items-start gap-2 text-[11px] text-slate-400 pt-1">
            <Info className="w-3.5 h-3.5 text-blue-400 shrink-0 mt-0.5" />
            <span>
              Courtly applies one daily opening and closing schedule across all days of the week. Shrinking hours across existing future confirmed or recurring bookings is blocked automatically.
            </span>
          </div>
        </div>

        <div>
          <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
            Public Venue Overview & Description
          </label>
          <textarea
            rows={4}
            maxLength={1500}
            value={description}
            onChange={(e) => {
              setDescription(e.target.value);
              setIsDirty(true);
            }}
            className="w-full bg-slate-950 border border-slate-800 rounded-xl p-3.5 text-xs text-white leading-relaxed focus:outline-none focus:border-emerald-500"
          />
        </div>

        <div className="pt-4 border-t border-slate-800 flex justify-end">
          <button
            type="submit"
            disabled={isSubmitting}
            className="px-6 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold text-xs shadow-md shadow-emerald-500/20 transition-all flex items-center gap-2 disabled:opacity-40 cursor-pointer"
          >
            {isSubmitting ? (
              <Loader2 className="w-4 h-4 animate-spin" />
            ) : (
              <Save className="w-4 h-4" />
            )}
            <span>{isSubmitting ? 'Saving...' : 'Save Settings'}</span>
          </button>
        </div>
      </form>
    </div>
  );
}
