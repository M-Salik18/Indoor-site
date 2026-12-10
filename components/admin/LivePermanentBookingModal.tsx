'use client';

import React, { useEffect, useMemo, useState } from 'react';
import type { Facility, Venue } from '@/types';
import type { PermanentBookingSeriesItem } from '@/lib/supabase/venueAdmin';
import {
  AlertCircle,
  Calendar,
  Clock,
  Loader2,
  Phone,
  Repeat,
  User,
  X,
} from 'lucide-react';

interface LivePermanentBookingModalProps {
  isOpen: boolean;
  onClose: () => void;
  venue: Venue;
  facilities: Facility[];
  isSuperAdmin: boolean;
  onSeriesCreated: (series: PermanentBookingSeriesItem) => Promise<void> | void;
}

const DAY_OPTIONS = [
  { value: 0, label: 'Sunday' },
  { value: 1, label: 'Monday' },
  { value: 2, label: 'Tuesday' },
  { value: 3, label: 'Wednesday' },
  { value: 4, label: 'Thursday' },
  { value: 5, label: 'Friday' },
  { value: 6, label: 'Saturday' },
] as const;

function getColomboTodayDateString(): string {
  return new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Colombo',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).format(new Date());
}

function toMinutes(hhmm: string, isEnd = false): number {
  const [hStr = '0', mStr = '0'] = hhmm.split(':');
  const h = Number(hStr);
  const m = Number(mStr);
  if (isEnd && h === 0 && m === 0) return 1440;
  return h * 60 + m;
}

function minutesToHHMM(totalMinutes: number): string {
  if (totalMinutes >= 1440) return '00:00';
  const h = Math.floor(totalMinutes / 60)
    .toString()
    .padStart(2, '0');
  const m = (totalMinutes % 60).toString().padStart(2, '0');
  return `${h}:${m}`;
}

function formatTimeDisplay(hhmm: string): string {
  if (hhmm === '00:00') return '00:00 (Midnight)';
  return hhmm;
}

function isValidSriLankanMobileInput(raw: string): boolean {
  const cleaned = raw.replace(/[\s\-()]/g, '');
  return /^(?:\+94|94|0)?[1-9]\d{8}$/.test(cleaned);
}

export default function LivePermanentBookingModal({
  isOpen,
  onClose,
  venue,
  facilities,
  isSuperAdmin,
  onSeriesCreated,
}: LivePermanentBookingModalProps) {
  const activeFacilities = useMemo(
    () => facilities.filter((f) => f.isActive),
    [facilities]
  );

  const todayColombo = useMemo(() => getColomboTodayDateString(), []);

  const [selectedFacilityId, setSelectedFacilityId] = useState<string>('');
  const [sport, setSport] = useState<string>('');
  const [dayOfWeek, setDayOfWeek] = useState<number>(0);
  const [startTime, setStartTime] = useState<string>('');
  const [endTime, setEndTime] = useState<string>('');
  const [effectiveFrom, setEffectiveFrom] = useState<string>(todayColombo);
  const [effectiveUntil, setEffectiveUntil] = useState<string>('');
  const [customerName, setCustomerName] = useState<string>('');
  const [customerMobile, setCustomerMobile] = useState<string>('');
  const [notes, setNotes] = useState<string>('');

  const [isSubmitting, setIsSubmitting] = useState<boolean>(false);
  const [submitError, setSubmitError] = useState<string | null>(null);

  const selectedFacility = useMemo(
    () =>
      activeFacilities.find((f) => f.id === selectedFacilityId) ??
      activeFacilities[0] ??
      null,
    [activeFacilities, selectedFacilityId]
  );

  const openMin = useMemo(
    () => toMinutes(venue.openingTime || '06:00', false),
    [venue.openingTime]
  );
  const closeMin = useMemo(
    () => toMinutes(venue.closingTime || '00:00', true),
    [venue.closingTime]
  );

  const startOptions = useMemo(() => {
    const minDuration = selectedFacility?.slotDurationMinutes ?? 30;
    const list: string[] = [];
    for (let m = openMin; m <= closeMin - minDuration; m += 30) {
      list.push(minutesToHHMM(m));
    }
    return list;
  }, [openMin, closeMin, selectedFacility?.slotDurationMinutes]);

  const endOptions = useMemo(() => {
    if (!startTime) return [];
    const startM = toMinutes(startTime, false);
    const minDuration = selectedFacility?.slotDurationMinutes ?? 30;
    const list: string[] = [];
    for (let m = startM + minDuration; m <= closeMin; m += 30) {
      list.push(minutesToHHMM(m));
    }
    return list;
  }, [startTime, closeMin, selectedFacility?.slotDurationMinutes]);

  useEffect(() => {
    if (!isOpen) return;
    const firstFac = activeFacilities[0] ?? null;
    setSelectedFacilityId(firstFac?.id ?? '');
    setSport(firstFac?.sports[0] ?? '');
    const [y, m, d] = todayColombo.split('-').map(Number);
    const utcDow = new Date(Date.UTC(y, m - 1, d)).getUTCDay();
    setDayOfWeek(utcDow);
    setEffectiveFrom(todayColombo);
    setEffectiveUntil('');
    setCustomerName('');
    setCustomerMobile('');
    setNotes('');
    setSubmitError(null);
  }, [isOpen, venue.id, activeFacilities, todayColombo]);

  useEffect(() => {
    if (!selectedFacility) return;
    if (!selectedFacility.sports.includes(sport as Facility['sports'][number])) {
      setSport(selectedFacility.sports[0] ?? '');
    }
  }, [selectedFacility, sport]);

  useEffect(() => {
    if (startOptions.length === 0) {
      setStartTime('');
      return;
    }
    if (!startOptions.includes(startTime)) {
      setStartTime(startOptions[0]);
    }
  }, [startOptions, startTime]);

  useEffect(() => {
    if (endOptions.length === 0) {
      setEndTime('');
      return;
    }
    if (!endOptions.includes(endTime)) {
      setEndTime(endOptions[0]);
    }
  }, [endOptions, endTime]);

  if (!isOpen) return null;

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (isSubmitting) return;
    setSubmitError(null);

    if (!selectedFacility) {
      setSubmitError('No active facility is available.');
      return;
    }
    if (!customerName.trim()) {
      setSubmitError('Customer full name is required.');
      return;
    }
    if (!isValidSriLankanMobileInput(customerMobile)) {
      setSubmitError(
        'Enter a valid Sri Lankan mobile number (e.g., 0771234567 or +94771234567).'
      );
      return;
    }
    if (!startTime || !endTime) {
      setSubmitError('Select a valid start and end time.');
      return;
    }
    if (!effectiveFrom) {
      setSubmitError('Effective start date is required.');
      return;
    }
    if (effectiveUntil && effectiveUntil < effectiveFrom) {
      setSubmitError('Effective end date cannot be earlier than start date.');
      return;
    }

    setIsSubmitting(true);
    try {
      const response = await fetch('/api/admin/permanent-bookings', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          venueId: isSuperAdmin ? venue.id : undefined,
          facilityId: selectedFacility.id,
          customerName: customerName.trim(),
          customerMobile: customerMobile.trim(),
          sport,
          dayOfWeek,
          startTime,
          endTime,
          effectiveFrom,
          effectiveUntil: effectiveUntil || null,
          notes: notes.trim() || undefined,
        }),
      });

      const payload = (await response.json().catch(() => ({}))) as {
        error?: string;
        series?: PermanentBookingSeriesItem;
      };

      if (!response.ok || !payload.series) {
        setSubmitError(
          payload.error || 'Unable to create recurring booking series.'
        );
        return;
      }

      await onSeriesCreated(payload.series);
      onClose();
    } catch {
      setSubmitError('Network error while creating recurring booking series.');
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/80 backdrop-blur-sm p-4 overflow-y-auto">
      <div className="w-full max-w-2xl bg-slate-900 border border-slate-800 rounded-3xl shadow-2xl overflow-hidden my-8">
        {/* Header */}
        <div className="flex items-center justify-between px-6 py-4 border-b border-slate-800 bg-slate-950/50">
          <div className="flex items-center gap-2.5">
            <div className="w-9 h-9 rounded-xl bg-blue-600/20 border border-blue-500/30 flex items-center justify-center text-blue-400">
              <Repeat className="w-4 h-4" />
            </div>
            <div>
              <h3 className="text-sm font-bold text-white">
                Create Recurring Booking Series
              </h3>
              <p className="text-[11px] text-slate-400">
                {venue.name} • Operating hours {venue.openingTime ?? '06:00'} –{' '}
                {formatTimeDisplay(venue.closingTime ?? '00:00')}
              </p>
            </div>
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={isSubmitting}
            className="p-2 rounded-xl text-slate-400 hover:text-white hover:bg-slate-800 transition-colors"
            aria-label="Close modal"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        <form onSubmit={handleSubmit} className="p-6 space-y-4">
          {submitError && (
            <div className="p-3.5 rounded-2xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-start gap-2">
              <AlertCircle className="w-4 h-4 shrink-0 text-rose-400 mt-0.5" />
              <span>{submitError}</span>
            </div>
          )}

          <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 block mb-1.5">
                Facility
              </label>
              <select
                value={selectedFacility?.id ?? ''}
                onChange={(e) => setSelectedFacilityId(e.target.value)}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              >
                {activeFacilities.map((f) => (
                  <option key={f.id} value={f.id}>
                    {f.name} (Min {f.slotDurationMinutes}m, Buffer{' '}
                    {f.bufferMinutes}m)
                  </option>
                ))}
              </select>
            </div>

            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 block mb-1.5">
                Sport
              </label>
              <select
                value={sport}
                onChange={(e) => setSport(e.target.value)}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              >
                {(selectedFacility?.sports ?? []).map((sp) => (
                  <option key={sp} value={sp}>
                    {sp}
                  </option>
                ))}
              </select>
            </div>
          </div>

          <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 block mb-1.5">
                Weekly Day
              </label>
              <select
                value={dayOfWeek}
                onChange={(e) => setDayOfWeek(Number(e.target.value))}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              >
                {DAY_OPTIONS.map((opt) => (
                  <option key={opt.value} value={opt.value}>
                    Every {opt.label}
                  </option>
                ))}
              </select>
            </div>

            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 flex items-center gap-1 mb-1.5">
                <Clock className="w-3 h-3" />
                <span>Start Time</span>
              </label>
              <select
                value={startTime}
                onChange={(e) => setStartTime(e.target.value)}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              >
                {startOptions.map((t) => (
                  <option key={t} value={t}>
                    {formatTimeDisplay(t)}
                  </option>
                ))}
              </select>
            </div>

            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 flex items-center gap-1 mb-1.5">
                <Clock className="w-3 h-3" />
                <span>End Time</span>
              </label>
              <select
                value={endTime}
                onChange={(e) => setEndTime(e.target.value)}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              >
                {endOptions.map((t) => (
                  <option key={t} value={t}>
                    {formatTimeDisplay(t)}
                  </option>
                ))}
              </select>
            </div>
          </div>

          <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 flex items-center gap-1 mb-1.5">
                <Calendar className="w-3 h-3" />
                <span>Effective From</span>
              </label>
              <input
                type="date"
                required
                min={todayColombo}
                value={effectiveFrom}
                onChange={(e) => setEffectiveFrom(e.target.value)}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              />
            </div>

            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 flex items-center gap-1 mb-1.5">
                <Calendar className="w-3 h-3" />
                <span>Effective Until (Optional)</span>
              </label>
              <input
                type="date"
                min={effectiveFrom || todayColombo}
                value={effectiveUntil}
                onChange={(e) => setEffectiveUntil(e.target.value)}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              />
            </div>
          </div>

          <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 flex items-center gap-1 mb-1.5">
                <User className="w-3 h-3" />
                <span>Customer Name</span>
              </label>
              <input
                type="text"
                required
                maxLength={100}
                placeholder="e.g., Kamal Perera"
                value={customerName}
                onChange={(e) => setCustomerName(e.target.value)}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              />
            </div>

            <div>
              <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 flex items-center gap-1 mb-1.5">
                <Phone className="w-3 h-3" />
                <span>Customer Mobile</span>
              </label>
              <input
                type="tel"
                required
                placeholder="0771234567"
                value={customerMobile}
                onChange={(e) => setCustomerMobile(e.target.value)}
                className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
              />
            </div>
          </div>

          <div>
            <label className="text-[11px] font-bold uppercase tracking-wider text-slate-400 block mb-1.5">
              Notes (Optional)
            </label>
            <input
              type="text"
              maxLength={300}
              placeholder="Team / club details or recurring instructions"
              value={notes}
              onChange={(e) => setNotes(e.target.value)}
              className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-blue-500"
            />
          </div>

          <div className="pt-2 flex items-center justify-end gap-2.5">
            <button
              type="button"
              onClick={onClose}
              disabled={isSubmitting}
              className="px-4 py-2.5 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-200 text-xs font-bold transition-colors"
            >
              Cancel
            </button>
            <button
              type="submit"
              disabled={isSubmitting || activeFacilities.length === 0}
              className="px-5 py-2.5 rounded-xl bg-blue-600 hover:bg-blue-500 text-white text-xs font-bold transition-colors inline-flex items-center gap-2 disabled:opacity-50"
            >
              {isSubmitting && <Loader2 className="w-3.5 h-3.5 animate-spin" />}
              <span>
                {isSubmitting ? 'Creating Series...' : 'Create Recurring Series'}
              </span>
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
