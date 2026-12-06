'use client';

import React, { useCallback, useEffect, useMemo, useState } from 'react';
import type { Facility, SportType, Venue } from '@/types';
import {
  AlertCircle,
  Calendar,
  CheckCircle2,
  Clock,
  Loader2,
  Phone,
  RefreshCw,
  User,
  X,
} from 'lucide-react';

interface LiveAvailabilitySlot {
  slotTime: string;
  endTime: string;
  isAvailable: boolean;
  sessionPrice: number;
}

interface LivePriceResult {
  totalPrice: number;
  effectiveHourlyRate: number;
  durationHours: number;
}

export interface CreatedAdminBookingSummary {
  id: string;
  bookingRef: string;
  bookingDate: string;
  facilityId: string;
  customerName: string;
  startTime: string;
  endTime: string;
  totalPrice: number;
  status: string;
}

interface LiveAdminBookingModalProps {
  isOpen: boolean;
  onClose: () => void;
  venue: Venue;
  facilities: Facility[];
  onBookingCreated: (booking: CreatedAdminBookingSummary) => Promise<void> | void;
}

function getColomboTodayDateString(): string {
  return new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Colombo',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).format(new Date());
}

function formatTimeLabel(hhmm: string): string {
  if (!hhmm) return '';
  const [hStr, mStr = '00'] = hhmm.split(':');
  const h = Number(hStr);
  const m = Number(mStr);
  const period = h >= 12 && h < 24 ? 'PM' : 'AM';
  const displayH = h === 0 || h === 24 ? 12 : h > 12 ? h - 12 : h;
  return `${displayH}:${m.toString().padStart(2, '0')} ${period}`;
}

function isValidSriLankanMobileInput(raw: string): boolean {
  const cleaned = raw.replace(/[\s\-()]/g, '');
  return /^(?:\+94|94|0)?7[01245678]\d{7}$/.test(cleaned);
}

export default function LiveAdminBookingModal({
  isOpen,
  onClose,
  venue,
  facilities,
  onBookingCreated,
}: LiveAdminBookingModalProps) {
  const activeFacilities = useMemo(
    () => facilities.filter((f) => f.isActive),
    [facilities]
  );

  const [selectedFacilityId, setSelectedFacilityId] = useState<string>('');
  const [selectedSport, setSelectedSport] = useState<string>('');
  const [bookingDate, setBookingDate] = useState<string>(() =>
    getColomboTodayDateString()
  );

  const [slots, setSlots] = useState<LiveAvailabilitySlot[]>([]);
  const [loadingSlots, setLoadingSlots] = useState(false);
  const [slotsError, setSlotsError] = useState<string | null>(null);

  const [selectedSlotIndices, setSelectedSlotIndices] = useState<number[]>([]);
  const [priceInfo, setPriceInfo] = useState<LivePriceResult | null>(null);
  const [loadingPrice, setLoadingPrice] = useState(false);
  const [priceError, setPriceError] = useState<string | null>(null);

  const [bookingSource, setBookingSource] = useState<
    'venue_admin_walkin' | 'venue_admin_phone'
  >('venue_admin_walkin');
  const [customerName, setCustomerName] = useState('');
  const [customerMobile, setCustomerMobile] = useState('');
  const [notes, setNotes] = useState('');

  const [isSubmitting, setIsSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [createdBooking, setCreatedBooking] =
    useState<CreatedAdminBookingSummary | null>(null);

  const todayColombo = useMemo(() => getColomboTodayDateString(), []);

  const selectedFacility = useMemo(
    () =>
      activeFacilities.find((f) => f.id === selectedFacilityId) ??
      activeFacilities[0] ??
      null,
    [activeFacilities, selectedFacilityId]
  );

  // Reset modal state only when opening or switching venues
  useEffect(() => {
    if (!isOpen) return;
    setSelectedFacilityId('');
    setSelectedSport('');
    setBookingDate(getColomboTodayDateString());
    setSelectedSlotIndices([]);
    setPriceInfo(null);
    setPriceError(null);
    setBookingSource('venue_admin_walkin');
    setCustomerName('');
    setCustomerMobile('');
    setNotes('');
    setSubmitError(null);
    setCreatedBooking(null);
  }, [isOpen, venue.id]);

  // Auto-select first active facility if none (or invalid) is selected
  useEffect(() => {
    if (!isOpen || activeFacilities.length === 0) return;
    if (
      !selectedFacilityId ||
      !activeFacilities.some((f) => f.id === selectedFacilityId)
    ) {
      const firstFacility = activeFacilities[0];
      setSelectedFacilityId(firstFacility.id);
      setSelectedSport(firstFacility.sports[0] ?? '');
    }
  }, [isOpen, activeFacilities, selectedFacilityId]);

  // Keep sport synced with selected facility
  useEffect(() => {
    if (!selectedFacility) return;
    if (!selectedFacility.sports.includes(selectedSport as SportType)) {
      setSelectedSport(selectedFacility.sports[0] ?? '');
    }
  }, [selectedFacility, selectedSport]);

  const fetchAvailability = useCallback(async () => {
    if (!isOpen || !selectedFacility?.id || !bookingDate) return;

    setLoadingSlots(true);
    setSlotsError(null);
    setSelectedSlotIndices([]);
    setPriceInfo(null);
    setPriceError(null);

    try {
      const params = new URLSearchParams({
        facilityId: selectedFacility.id,
        date: bookingDate,
      });
      const response = await fetch(
        `/api/bookings/availability?${params.toString()}`,
        { cache: 'no-store' }
      );
      const data = (await response.json().catch(() => ({}))) as {
        slots?: LiveAvailabilitySlot[];
        error?: string;
      };

      if (!response.ok) {
        setSlots([]);
        setSlotsError(data.error || 'Unable to load available slots.');
        return;
      }

      setSlots(data.slots ?? []);
    } catch {
      setSlots([]);
      setSlotsError('Network error while loading availability.');
    } finally {
      setLoadingSlots(false);
    }
  }, [isOpen, selectedFacility?.id, bookingDate]);

  useEffect(() => {
    void fetchAvailability();
  }, [fetchAvailability]);

  const minRequiredSlots = useMemo(() => {
    const mins = selectedFacility?.slotDurationMinutes ?? 60;
    return Math.max(1, Math.round(mins / 30));
  }, [selectedFacility?.slotDurationMinutes]);

  const selectedStartTime =
    selectedSlotIndices.length > 0
      ? slots[selectedSlotIndices[0]]?.slotTime ?? ''
      : '';
  const selectedEndTime =
    selectedSlotIndices.length > 0
      ? slots[selectedSlotIndices[selectedSlotIndices.length - 1]]?.endTime ?? ''
      : '';
  const hasValidSlotCount = selectedSlotIndices.length >= minRequiredSlots;

  // Fetch authoritative server-side price whenever contiguous slot selection is valid
  useEffect(() => {
    if (
      !isOpen ||
      !selectedFacility?.id ||
      !bookingDate ||
      !hasValidSlotCount ||
      !selectedStartTime ||
      !selectedEndTime
    ) {
      setPriceInfo(null);
      setPriceError(null);
      return;
    }

    let cancelled = false;
    const loadPrice = async () => {
      setLoadingPrice(true);
      setPriceError(null);
      try {
        const response = await fetch('/api/bookings/price', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            facilityId: selectedFacility.id,
            bookingDate,
            startTime: selectedStartTime,
            endTime: selectedEndTime,
          }),
          cache: 'no-store',
        });
        const data = (await response.json().catch(() => ({}))) as
          | (LivePriceResult & { error?: string })
          | undefined;

        if (cancelled) return;

        if (!response.ok || !data || typeof data.totalPrice !== 'number') {
          setPriceInfo(null);
          setPriceError(data?.error || 'Unable to calculate booking price.');
          return;
        }

        setPriceInfo({
          totalPrice: data.totalPrice,
          effectiveHourlyRate: data.effectiveHourlyRate,
          durationHours: data.durationHours,
        });
      } catch {
        if (!cancelled) {
          setPriceInfo(null);
          setPriceError('Network error while calculating price.');
        }
      } finally {
        if (!cancelled) {
          setLoadingPrice(false);
        }
      }
    };

    void loadPrice();
    return () => {
      cancelled = true;
    };
  }, [
    isOpen,
    selectedFacility?.id,
    bookingDate,
    hasValidSlotCount,
    selectedStartTime,
    selectedEndTime,
  ]);

  const handleSlotClick = (index: number) => {
    const clicked = slots[index];
    if (!clicked || !clicked.isAvailable) return;
    setSubmitError(null);

    if (selectedSlotIndices.length === 0) {
      setSelectedSlotIndices([index]);
      return;
    }

    const first = selectedSlotIndices[0];
    const last = selectedSlotIndices[selectedSlotIndices.length - 1];

    // Clicking an already-selected boundary shrinks or resets
    if (selectedSlotIndices.length === 1 && index === first) {
      setSelectedSlotIndices([]);
      return;
    }

    if (index === last + 1) {
      setSelectedSlotIndices([...selectedSlotIndices, index]);
      return;
    }

    if (index === first - 1) {
      setSelectedSlotIndices([index, ...selectedSlotIndices]);
      return;
    }

    // Check if clicking inside/across forms a contiguous available range from `first`
    const start = Math.min(first, index);
    const end = Math.max(first, index);
    const range: number[] = [];
    let allOpen = true;
    for (let i = start; i <= end; i += 1) {
      if (!slots[i]?.isAvailable) {
        allOpen = false;
        break;
      }
      range.push(i);
    }

    if (allOpen && index !== first) {
      setSelectedSlotIndices(range);
    } else {
      setSelectedSlotIndices([index]);
    }
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (isSubmitting) return;

    setSubmitError(null);

    if (!selectedFacility) {
      setSubmitError('Please select an active facility.');
      return;
    }
    if (!selectedSport) {
      setSubmitError('Please select a sport.');
      return;
    }
    if (!hasValidSlotCount || !selectedStartTime || !selectedEndTime) {
      setSubmitError(
        `Please select at least ${selectedFacility.slotDurationMinutes} minutes (${minRequiredSlots} contiguous slots).`
      );
      return;
    }
    if (!customerName.trim()) {
      setSubmitError('Customer full name is required.');
      return;
    }
    if (!isValidSriLankanMobileInput(customerMobile)) {
      setSubmitError(
        'Enter a valid Sri Lankan mobile number (e.g., 0771234567).'
      );
      return;
    }

    setIsSubmitting(true);

    try {
      const response = await fetch('/api/admin/bookings', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          facilityId: selectedFacility.id,
          customerName: customerName.trim(),
          customerMobile: customerMobile.trim(),
          sport: selectedSport,
          bookingDate,
          startTime: selectedStartTime,
          endTime: selectedEndTime,
          bookingSource,
          notes: notes.trim() || undefined,
        }),
      });

      const payload = (await response.json().catch(() => ({}))) as {
        booking?: CreatedAdminBookingSummary;
        error?: string;
      };

      if (!response.ok || !payload.booking) {
        setSubmitError(payload.error || 'Unable to create booking.');
        if (response.status === 409) {
          void fetchAvailability();
        }
        return;
      }

      setCreatedBooking(payload.booking);
      await onBookingCreated(payload.booking);
    } catch {
      setSubmitError('Network error while creating the booking.');
    } finally {
      setIsSubmitting(false);
    }
  };

  if (!isOpen) return null;

  return (
    <div className="fixed inset-0 z-50 overflow-y-auto bg-slate-950/80 backdrop-blur-sm flex items-center justify-center p-4">
      <div className="w-full max-w-2xl bg-slate-900 border border-slate-800 rounded-3xl shadow-2xl overflow-hidden my-6">
        {/* Header */}
        <div className="px-6 py-4 bg-slate-950/90 border-b border-slate-800 flex items-center justify-between">
          <div>
            <span className="text-[10px] font-bold uppercase tracking-widest text-emerald-400">
              Admin Walk-In / Phone Reservation
            </span>
            <h2 className="text-lg font-bold text-white">{venue.name}</h2>
          </div>
          <button
            type="button"
            onClick={onClose}
            aria-label="Close booking modal"
            className="p-2 rounded-xl text-slate-400 hover:text-white hover:bg-slate-800 transition-colors"
          >
            <X className="w-5 h-5" />
          </button>
        </div>

        {/* Body */}
        {createdBooking ? (
          <div className="p-6 space-y-5 text-center">
            <div className="w-14 h-14 rounded-2xl bg-emerald-500/15 border border-emerald-500/30 mx-auto flex items-center justify-center text-emerald-400">
              <CheckCircle2 className="w-8 h-8" />
            </div>
            <div>
              <span className="text-xs font-bold uppercase tracking-wider text-emerald-400">
                Booking Confirmed
              </span>
              <h3 className="text-2xl font-mono font-black text-white mt-1">
                {createdBooking.bookingRef}
              </h3>
              <p className="text-xs text-slate-400 mt-1">
                Saved to Supabase and recorded in the bookings ledger.
              </p>
            </div>

            <div className="grid grid-cols-2 gap-3 p-4 rounded-2xl bg-slate-950 border border-slate-800 text-left text-xs">
              <div>
                <span className="text-slate-500 block">Customer</span>
                <strong className="text-white">{createdBooking.customerName}</strong>
              </div>
              <div>
                <span className="text-slate-500 block">Date</span>
                <strong className="text-white">{createdBooking.bookingDate}</strong>
              </div>
              <div>
                <span className="text-slate-500 block">Time</span>
                <strong className="text-white">
                  {formatTimeLabel(createdBooking.startTime)} –{' '}
                  {formatTimeLabel(createdBooking.endTime)}
                </strong>
              </div>
              <div>
                <span className="text-slate-500 block">Total (Pay at Venue)</span>
                <strong className="text-emerald-400">
                  LKR {createdBooking.totalPrice.toLocaleString()}
                </strong>
              </div>
            </div>

            <button
              type="button"
              onClick={onClose}
              className="w-full py-3 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold text-xs transition-colors"
            >
              Done
            </button>
          </div>
        ) : activeFacilities.length === 0 ? (
          <div className="p-6 text-center space-y-4">
            <AlertCircle className="w-10 h-10 text-amber-400 mx-auto" />
            <p className="text-sm text-slate-300">
              This venue has no active facilities available for booking.
            </p>
            <button
              type="button"
              onClick={onClose}
              className="px-5 py-2.5 rounded-xl bg-slate-800 hover:bg-slate-700 text-white text-xs font-semibold"
            >
              Close
            </button>
          </div>
        ) : (
          <form onSubmit={handleSubmit} className="p-6 space-y-5 max-h-[82vh] overflow-y-auto">
            {submitError && (
              <div className="p-3 rounded-xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-start gap-2">
                <AlertCircle className="w-4 h-4 shrink-0 mt-0.5" />
                <span>{submitError}</span>
              </div>
            )}

            {/* Facility, Sport, Date */}
            <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
              <div>
                <label className="block text-[11px] font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                  Facility / Court
                </label>
                <select
                  value={selectedFacility?.id ?? ''}
                  onChange={(e) => setSelectedFacilityId(e.target.value)}
                  className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-emerald-500"
                >
                  {activeFacilities.map((f) => (
                    <option key={f.id} value={f.id}>
                      {f.name}
                    </option>
                  ))}
                </select>
              </div>

              <div>
                <label className="block text-[11px] font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                  Sport
                </label>
                <select
                  value={selectedSport}
                  onChange={(e) => setSelectedSport(e.target.value)}
                  className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-emerald-500"
                >
                  {(selectedFacility?.sports ?? []).map((s) => (
                    <option key={s} value={s}>
                      {s}
                    </option>
                  ))}
                </select>
              </div>

              <div>
                <label className="block text-[11px] font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                  Date (Asia/Colombo)
                </label>
                <div className="relative">
                  <Calendar className="w-3.5 h-3.5 text-slate-500 absolute left-3 top-1/2 -translate-y-1/2 pointer-events-none" />
                  <input
                    type="date"
                    min={todayColombo}
                    value={bookingDate}
                    onChange={(e) => setBookingDate(e.target.value)}
                    className="w-full bg-slate-950 border border-slate-800 rounded-xl pl-8 pr-3 py-2 text-xs text-white focus:outline-none focus:border-emerald-500"
                  />
                </div>
              </div>
            </div>

            {/* Available Slots */}
            <div className="space-y-2">
              <div className="flex items-center justify-between">
                <span className="text-[11px] font-bold uppercase tracking-wider text-slate-400 flex items-center gap-1.5">
                  <Clock className="w-3.5 h-3.5 text-emerald-400" />
                  Select Contiguous Time Slots (Min {selectedFacility?.slotDurationMinutes ?? 60} mins)
                </span>
                <button
                  type="button"
                  disabled={loadingSlots}
                  onClick={() => void fetchAvailability()}
                  className="text-[11px] text-slate-400 hover:text-white flex items-center gap-1 disabled:opacity-50"
                >
                  <RefreshCw className={`w-3 h-3 ${loadingSlots ? 'animate-spin' : ''}`} />
                  <span>Refresh</span>
                </button>
              </div>

              {loadingSlots ? (
                <div className="py-6 flex items-center justify-center gap-2 text-xs text-slate-400 bg-slate-950 border border-slate-800 rounded-2xl">
                  <Loader2 className="w-4 h-4 animate-spin text-emerald-400" />
                  <span>Loading live availability...</span>
                </div>
              ) : slotsError ? (
                <div className="p-3 rounded-xl bg-rose-500/10 border border-rose-500/30 text-xs text-rose-300">
                  {slotsError}
                </div>
              ) : slots.length === 0 ? (
                <div className="py-5 text-center text-xs text-slate-400 bg-slate-950 border border-slate-800 rounded-2xl">
                  No slots configured for this date.
                </div>
              ) : (
                <div className="grid grid-cols-3 sm:grid-cols-4 md:grid-cols-6 gap-2 max-h-48 overflow-y-auto p-2 bg-slate-950 border border-slate-800 rounded-2xl">
                  {slots.map((slot, idx) => {
                    const isSelected = selectedSlotIndices.includes(idx);
                    return (
                      <button
                        key={slot.slotTime}
                        type="button"
                        disabled={!slot.isAvailable || isSubmitting}
                        onClick={() => handleSlotClick(idx)}
                        className={`py-2 px-1.5 rounded-xl text-[11px] font-semibold border transition-all ${
                          !slot.isAvailable
                            ? 'bg-slate-900/50 border-slate-800/60 text-slate-600 line-through cursor-not-allowed'
                            : isSelected
                            ? 'bg-emerald-500 text-slate-950 border-emerald-400 font-bold shadow-sm'
                            : 'bg-slate-900 border-slate-800 text-slate-200 hover:border-emerald-500/60'
                        }`}
                      >
                        {formatTimeLabel(slot.slotTime)}
                      </button>
                    );
                  })}
                </div>
              )}

              {selectedSlotIndices.length > 0 && !hasValidSlotCount && (
                <p className="text-[11px] text-amber-400">
                  Select {minRequiredSlots - selectedSlotIndices.length} more contiguous 30-minute slot(s) to meet the {selectedFacility?.slotDurationMinutes}-minute minimum.
                </p>
              )}
            </div>

            {/* Customer Details */}
            <div className="space-y-3 pt-2 border-t border-slate-800">
              <div className="flex items-center gap-2">
                <span className="text-[11px] font-bold uppercase tracking-wider text-slate-400">
                  Booking Channel:
                </span>
                <button
                  type="button"
                  onClick={() => setBookingSource('venue_admin_walkin')}
                  className={`px-3 py-1 rounded-lg text-xs font-semibold border ${
                    bookingSource === 'venue_admin_walkin'
                      ? 'bg-blue-600/20 border-blue-500 text-blue-300'
                      : 'bg-slate-950 border-slate-800 text-slate-400'
                  }`}
                >
                  Walk-in
                </button>
                <button
                  type="button"
                  onClick={() => setBookingSource('venue_admin_phone')}
                  className={`px-3 py-1 rounded-lg text-xs font-semibold border ${
                    bookingSource === 'venue_admin_phone'
                      ? 'bg-blue-600/20 border-blue-500 text-blue-300'
                      : 'bg-slate-950 border-slate-800 text-slate-400'
                  }`}
                >
                  Phone Call
                </button>
              </div>

              <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                <div>
                  <label className="block text-[11px] font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                    Customer Full Name
                  </label>
                  <div className="relative">
                    <User className="w-3.5 h-3.5 text-slate-500 absolute left-3 top-1/2 -translate-y-1/2" />
                    <input
                      type="text"
                      maxLength={120}
                      required
                      value={customerName}
                      onChange={(e) => setCustomerName(e.target.value)}
                      placeholder="Customer full name"
                      className="w-full bg-slate-950 border border-slate-800 rounded-xl pl-8 pr-3 py-2 text-xs text-white placeholder:text-slate-600 focus:outline-none focus:border-emerald-500"
                    />
                  </div>
                </div>

                <div>
                  <label className="block text-[11px] font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                    Sri Lankan Mobile Number
                  </label>
                  <div className="relative">
                    <Phone className="w-3.5 h-3.5 text-slate-500 absolute left-3 top-1/2 -translate-y-1/2" />
                    <input
                      type="tel"
                      required
                      value={customerMobile}
                      onChange={(e) => setCustomerMobile(e.target.value)}
                      placeholder="0771234567"
                      className="w-full bg-slate-950 border border-slate-800 rounded-xl pl-8 pr-3 py-2 text-xs text-white placeholder:text-slate-600 focus:outline-none focus:border-emerald-500"
                    />
                  </div>
                </div>
              </div>

              <div>
                <label className="block text-[11px] font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                  Notes (Optional)
                </label>
                <input
                  type="text"
                  maxLength={500}
                  value={notes}
                  onChange={(e) => setNotes(e.target.value)}
                  placeholder="Optional walk-in or phone booking note"
                  className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white placeholder:text-slate-600 focus:outline-none focus:border-emerald-500"
                />
              </div>
            </div>

            {/* Price Review & Submit */}
            <div className="p-4 rounded-2xl bg-slate-950 border border-slate-800 flex flex-col sm:flex-row sm:items-center justify-between gap-3">
              <div className="text-xs space-y-0.5">
                <span className="text-slate-400 block">
                  {hasValidSlotCount
                    ? `${formatTimeLabel(selectedStartTime)} – ${formatTimeLabel(selectedEndTime)} (${priceInfo?.durationHours ?? (selectedSlotIndices.length * 0.5)} hr)`
                    : 'Select available time slots to calculate price'}
                </span>
                {loadingPrice ? (
                  <span className="text-slate-400 flex items-center gap-1.5">
                    <Loader2 className="w-3.5 h-3.5 animate-spin" />
                    Calculating server price...
                  </span>
                ) : priceError ? (
                  <span className="text-rose-400">{priceError}</span>
                ) : priceInfo ? (
                  <strong className="text-base text-emerald-400">
                    LKR {priceInfo.totalPrice.toLocaleString()}
                  </strong>
                ) : null}
              </div>

              <button
                type="submit"
                disabled={isSubmitting || !hasValidSlotCount || loadingPrice || Boolean(priceError)}
                className="px-5 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold text-xs shadow-md shadow-emerald-500/20 transition-all flex items-center justify-center gap-2 disabled:opacity-40 disabled:cursor-not-allowed"
              >
                {isSubmitting && <Loader2 className="w-4 h-4 animate-spin" />}
                <span>{isSubmitting ? 'Creating Booking...' : 'Confirm & Create Booking'}</span>
              </button>
            </div>
          </form>
        )}
      </div>
    </div>
  );
}
