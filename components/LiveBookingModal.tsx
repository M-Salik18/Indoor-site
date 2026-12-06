'use client';

import React, { useCallback, useEffect, useMemo, useState } from 'react';
import type { Facility, Venue } from '@/types';
import {
  AlertCircle,
  Calendar,
  Check,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  Clock,
  CreditCard,
  Loader2,
  MapPin,
  Phone,
  RefreshCw,
  ShieldCheck,
  Sparkles,
  Trophy,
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

interface LiveBookingConfirmation {
  id: string;
  bookingRef: string;
  venueId: string;
  facilityId: string;
  customerName: string;
  customerMobile: string;
  sport: string;
  bookingDate: string;
  startTime: string;
  endTime: string;
  durationHours: number;
  hourlyRate: number;
  totalPrice: number;
  status: string;
  paymentStatus: string;
  createdAt: string;
}

interface LiveBookingModalProps {
  isOpen: boolean;
  onClose: () => void;
  venue: Venue;
  facilities: Facility[];
  initialFacilityId?: string;
}

const STEP_LABELS = [
  'Facility',
  'Date',
  'Time Slots',
  'Price',
  'Details',
  'Verify OTP',
  'Confirm',
] as const;

function getColomboTodayDateString(): string {
  return new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Colombo',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).format(new Date());
}

function addDaysToDateString(dateStr: string, days: number): string {
  const [y, m, d] = dateStr.split('-').map(Number);
  const utc = new Date(Date.UTC(y, m - 1, d + days));
  return utc.toISOString().slice(0, 10);
}

function formatDisplayDate(dateStr: string): string {
  if (!dateStr) return '';
  const [y, m, d] = dateStr.split('-').map(Number);
  const utc = new Date(Date.UTC(y, m - 1, d));
  return utc.toLocaleDateString('en-US', {
    weekday: 'short',
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    timeZone: 'UTC',
  });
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

export default function LiveBookingModal({
  isOpen,
  onClose,
  venue,
  facilities,
  initialFacilityId,
}: LiveBookingModalProps) {
  const activeFacilities = useMemo(
    () => facilities.filter((f) => f.venueId === venue.id && f.isActive),
    [facilities, venue.id]
  );

  const colomboToday = useMemo(() => getColomboTodayDateString(), []);
  const quickDates = useMemo(() => {
    return Array.from({ length: 7 }, (_, i) => {
      const dateStr = addDaysToDateString(colomboToday, i);
      const [y, m, d] = dateStr.split('-').map(Number);
      const utc = new Date(Date.UTC(y, m - 1, d));
      const dayName =
        i === 0
          ? 'Today'
          : i === 1
            ? 'Tomorrow'
            : utc.toLocaleDateString('en-US', {
                weekday: 'short',
                timeZone: 'UTC',
              });
      const dayNum = utc.toLocaleDateString('en-US', {
        month: 'short',
        day: 'numeric',
        timeZone: 'UTC',
      });
      return { dateStr, dayName, dayNum };
    });
  }, [colomboToday]);

  const [currentStep, setCurrentStep] = useState<number>(1);
  const [selectedFacilityId, setSelectedFacilityId] = useState<string>('');
  const [selectedSport, setSelectedSport] = useState<string>('');
  const [selectedDate, setSelectedDate] = useState<string>(colomboToday);

  // Availability state (Step 3)
  const [slots, setSlots] = useState<LiveAvailabilitySlot[]>([]);
  const [isLoadingSlots, setIsLoadingSlots] = useState<boolean>(false);
  const [slotsError, setSlotsError] = useState<string>('');
  const [selectedSlotTimes, setSelectedSlotTimes] = useState<string[]>([]);
  const [slotHint, setSlotHint] = useState<string>('');

  // Price calculation state (Step 4)
  const [priceResult, setPriceResult] = useState<LivePriceResult | null>(null);
  const [isLoadingPrice, setIsLoadingPrice] = useState<boolean>(false);
  const [priceError, setPriceError] = useState<string>('');

  // Customer details state (Step 5)
  const [customerName, setCustomerName] = useState<string>('');
  const [customerMobile, setCustomerMobile] = useState<string>('');
  const [bookingNotes, setBookingNotes] = useState<string>('');
  const [customerError, setCustomerError] = useState<string>('');

  // OTP state (Step 6)
  const [otpRequested, setOtpRequested] = useState<boolean>(false);
  const [otpStatusMessage, setOtpStatusMessage] = useState<string>('');
  const [otpCode, setOtpCode] = useState<string>('');
  const [otpError, setOtpError] = useState<string>('');
  const [isRequestingOtp, setIsRequestingOtp] = useState<boolean>(false);
  const [isVerifyingOtp, setIsVerifyingOtp] = useState<boolean>(false);
  const [resendCooldown, setResendCooldown] = useState<number>(0);
  const [verificationToken, setVerificationToken] = useState<string>('');

  // Final booking state (Step 7 & Confirmation)
  const [isSubmittingBooking, setIsSubmittingBooking] = useState<boolean>(false);
  const [bookingError, setBookingError] = useState<string>('');
  const [confirmedBooking, setConfirmedBooking] =
    useState<LiveBookingConfirmation | null>(null);

  const currentFacility = useMemo(
    () =>
      activeFacilities.find((f) => f.id === selectedFacilityId) ||
      activeFacilities[0] ||
      null,
    [activeFacilities, selectedFacilityId]
  );

  const minSlotsRequired = useMemo(() => {
    const mins = currentFacility?.slotDurationMinutes ?? 60;
    return Math.max(1, Math.round(mins / 30));
  }, [currentFacility]);

  // Reset modal state whenever opened
  useEffect(() => {
    if (!isOpen) return;

    const defaultFacility =
      (initialFacilityId &&
        activeFacilities.find((f) => f.id === initialFacilityId)) ||
      activeFacilities[0] ||
      null;

    setCurrentStep(1);
    setSelectedFacilityId(defaultFacility?.id ?? '');
    setSelectedSport(defaultFacility?.sports[0] ?? '');
    setSelectedDate(colomboToday);
    setSlots([]);
    setSlotsError('');
    setSelectedSlotTimes([]);
    setSlotHint('');
    setPriceResult(null);
    setPriceError('');
    setCustomerName('');
    setCustomerMobile('');
    setBookingNotes('');
    setCustomerError('');
    setOtpRequested(false);
    setOtpStatusMessage('');
    setOtpCode('');
    setOtpError('');
    setResendCooldown(0);
    setVerificationToken('');
    setBookingError('');
    setConfirmedBooking(null);
  }, [isOpen, initialFacilityId, activeFacilities, colomboToday]);

  // Resend cooldown countdown timer
  useEffect(() => {
    if (resendCooldown <= 0) return;
    const timer = setInterval(() => {
      setResendCooldown((prev) => (prev > 1 ? prev - 1 : 0));
    }, 1000);
    return () => clearInterval(timer);
  }, [resendCooldown]);

  // Load live availability when facility or date changes
  const fetchAvailability = useCallback(async () => {
    if (!isOpen || !selectedFacilityId || !selectedDate) return;

    setIsLoadingSlots(true);
    setSlotsError('');

    try {
      const response = await fetch(
        `/api/bookings/availability?facilityId=${encodeURIComponent(
          selectedFacilityId
        )}&date=${encodeURIComponent(selectedDate)}`,
        { cache: 'no-store' }
      );
      const data = (await response.json().catch(() => null)) as {
        slots?: LiveAvailabilitySlot[];
        error?: string;
      } | null;

      if (!response.ok || !data?.slots) {
        setSlots([]);
        setSlotsError(
          data?.error || 'Unable to load slot availability for this date.'
        );
        return;
      }

      setSlots(data.slots);
      const availableTimes = new Set(
        data.slots.filter((s) => s.isAvailable).map((s) => s.slotTime)
      );
      setSelectedSlotTimes((prev) => {
        const pruned = prev.filter((t) => availableTimes.has(t));
        if (pruned.length === prev.length) return prev;
        setPriceResult(null);
        setPriceError('');
        return pruned;
      });
    } catch {
      setSlots([]);
      setSlotsError('Network error while loading slot availability.');
    } finally {
      setIsLoadingSlots(false);
    }
  }, [isOpen, selectedFacilityId, selectedDate]);

  useEffect(() => {
    if (isOpen && selectedFacilityId && selectedDate) {
      void fetchAvailability();
    }
  }, [isOpen, selectedFacilityId, selectedDate, fetchAvailability]);

  // Derive selected contiguous range in slot list order (available slots only)
  const selectedSlotObjects = useMemo(() => {
    const selectedSet = new Set(selectedSlotTimes);
    return slots.filter((s) => s.isAvailable && selectedSet.has(s.slotTime));
  }, [slots, selectedSlotTimes]);

  const startTime = selectedSlotObjects[0]?.slotTime ?? '';
  const endTime =
    selectedSlotObjects[selectedSlotObjects.length - 1]?.endTime ?? '';

  // Fetch authoritative backend price when time selection changes
  const fetchPrice = useCallback(async () => {
    if (
      !isOpen ||
      !selectedFacilityId ||
      !selectedDate ||
      !startTime ||
      !endTime ||
      selectedSlotObjects.length < minSlotsRequired
    ) {
      setPriceResult(null);
      setPriceError('');
      return;
    }

    setIsLoadingPrice(true);
    setPriceError('');

    try {
      const response = await fetch('/api/bookings/price', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          facilityId: selectedFacilityId,
          bookingDate: selectedDate,
          startTime,
          endTime,
        }),
      });
      const data = (await response.json().catch(() => null)) as
        | (LivePriceResult & { error?: string })
        | null;

      if (!response.ok || !data || typeof data.totalPrice !== 'number') {
        setPriceResult(null);
        setPriceError(
          data?.error || 'Unable to calculate booking price for this slot.'
        );
        return;
      }

      setPriceResult({
        totalPrice: data.totalPrice,
        effectiveHourlyRate: data.effectiveHourlyRate,
        durationHours: data.durationHours,
      });
    } catch {
      setPriceResult(null);
      setPriceError('Network error while calculating booking price.');
    } finally {
      setIsLoadingPrice(false);
    }
  }, [
    isOpen,
    selectedFacilityId,
    selectedDate,
    startTime,
    endTime,
    selectedSlotObjects.length,
    minSlotsRequired,
  ]);

  useEffect(() => {
    void fetchPrice();
  }, [fetchPrice]);

  const isCriticalBusy =
    isRequestingOtp || isVerifyingOtp || isSubmittingBooking;

  const handleSafeClose = useCallback(() => {
    if (isCriticalBusy) return;
    onClose();
  }, [isCriticalBusy, onClose]);

  useEffect(() => {
    if (!isOpen) return;
    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        handleSafeClose();
      }
    };
    window.addEventListener('keydown', handleKeyDown);
    return () => window.removeEventListener('keydown', handleKeyDown);
  }, [isOpen, handleSafeClose]);

  if (!isOpen) return null;

  const handleFacilityChange = (facility: Facility) => {
    setSelectedFacilityId(facility.id);
    setSelectedSport(facility.sports[0] ?? '');
    setSelectedSlotTimes([]);
    setSlotHint('');
    setPriceResult(null);
    setPriceError('');
  };

  const handleDateChange = (nextDate: string) => {
    if (!nextDate || nextDate < colomboToday) return;
    setSelectedDate(nextDate);
    setSelectedSlotTimes([]);
    setSlotHint('');
    setPriceResult(null);
    setPriceError('');
  };

  const handleSlotClick = (clickedSlot: LiveAvailabilitySlot) => {
    if (!clickedSlot.isAvailable) return;
    setSlotHint('');
    setBookingError('');

    const clickedIdx = slots.findIndex(
      (s) => s.slotTime === clickedSlot.slotTime
    );
    if (clickedIdx === -1) return;

    // If nothing selected yet, select minimum contiguous block starting here
    if (selectedSlotTimes.length === 0) {
      const candidate = slots.slice(clickedIdx, clickedIdx + minSlotsRequired);
      if (
        candidate.length < minSlotsRequired ||
        candidate.some((s) => !s.isAvailable)
      ) {
        setSlotHint(
          `This facility requires at least ${currentFacility?.slotDurationMinutes ?? 60} minutes (${minSlotsRequired} contiguous slots).`
        );
        return;
      }
      setSelectedSlotTimes(candidate.map((s) => s.slotTime));
      return;
    }

    const firstSelectedIdx = slots.findIndex(
      (s) => s.slotTime === selectedSlotTimes[0]
    );

    // Clicking the start slot clears the selection
    if (clickedIdx === firstSelectedIdx) {
      setSelectedSlotTimes([]);
      return;
    }

    // Extending forward from the first selected slot
    if (firstSelectedIdx !== -1 && clickedIdx > firstSelectedIdx) {
      const range = slots.slice(firstSelectedIdx, clickedIdx + 1);
      if (range.every((s) => s.isAvailable)) {
        if (range.length < minSlotsRequired) {
          setSlotHint(
            `Please select at least ${minSlotsRequired} contiguous 30-minute slots.`
          );
          return;
        }
        setSelectedSlotTimes(range.map((s) => s.slotTime));
        return;
      }
      setSlotHint(
        'Selected slots must be contiguous without booked slots in between.'
      );
      return;
    }

    // Clicking before the current start resets to a new minimum block here
    const resetRange = slots.slice(clickedIdx, clickedIdx + minSlotsRequired);
    if (
      resetRange.length < minSlotsRequired ||
      resetRange.some((s) => !s.isAvailable)
    ) {
      setSlotHint(
        `This facility requires at least ${currentFacility?.slotDurationMinutes ?? 60} minutes (${minSlotsRequired} contiguous slots).`
      );
      return;
    }
    setSelectedSlotTimes(resetRange.map((s) => s.slotTime));
  };

  const handleProceedFromCustomer = () => {
    const trimmedName = customerName.trim();
    if (trimmedName.length < 2) {
      setCustomerError('Please enter your full name (at least 2 characters).');
      return;
    }
    if (!isValidSriLankanMobileInput(customerMobile)) {
      setCustomerError(
        'Please enter a valid Sri Lankan mobile number (e.g., 077 123 4567 or +94 77 123 4567).'
      );
      return;
    }
    setCustomerError('');
    setCurrentStep(6);
  };

  const handleRequestOtp = async () => {
    if (isRequestingOtp || resendCooldown > 0) return;

    setIsRequestingOtp(true);
    setOtpError('');
    setOtpStatusMessage('');

    try {
      const response = await fetch('/api/bookings/otp/request', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ phone: customerMobile }),
      });
      const data = (await response.json().catch(() => null)) as {
        success?: boolean;
        message?: string;
        error?: string;
      } | null;

      if (!response.ok || !data?.success) {
        setOtpError(
          data?.error || 'Unable to send verification code right now.'
        );
        return;
      }

      setOtpRequested(true);
      setOtpStatusMessage(
        data.message ||
          'Verification code sent via SMS. Please check your phone.'
      );
      setResendCooldown(60);
    } catch {
      setOtpError('Network error while requesting verification code.');
    } finally {
      setIsRequestingOtp(false);
    }
  };

  const handleVerifyOtp = async () => {
    if (isVerifyingOtp) return;
    const trimmedOtp = otpCode.trim();
    if (!/^\d{6}$/.test(trimmedOtp)) {
      setOtpError('Please enter the 6-digit verification code sent to your phone.');
      return;
    }

    setIsVerifyingOtp(true);
    setOtpError('');

    try {
      const response = await fetch('/api/bookings/otp/verify', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          phone: customerMobile,
          otpCode: trimmedOtp,
        }),
      });
      const data = (await response.json().catch(() => null)) as {
        success?: boolean;
        verificationToken?: string;
        error?: string;
        attemptsRemaining?: number;
      } | null;

      if (!response.ok || !data?.success || !data.verificationToken) {
        const attemptsText =
          typeof data?.attemptsRemaining === 'number'
            ? ` (${data.attemptsRemaining} attempt${data.attemptsRemaining === 1 ? '' : 's'} remaining)`
            : '';
        setOtpError(
          `${data?.error || 'Invalid or expired verification code.'}${attemptsText}`
        );
        return;
      }

      setVerificationToken(data.verificationToken);
      setCurrentStep(7);
    } catch {
      setOtpError('Network error while verifying code.');
    } finally {
      setIsVerifyingOtp(false);
    }
  };

  const handleConfirmBooking = async () => {
    if (
      isSubmittingBooking ||
      !verificationToken ||
      !selectedFacilityId ||
      !startTime ||
      !endTime ||
      !priceResult
    ) {
      return;
    }

    setIsSubmittingBooking(true);
    setBookingError('');

    try {
      const response = await fetch('/api/bookings/guest', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          facilityId: selectedFacilityId,
          verificationToken,
          customerName: customerName.trim(),
          customerMobile,
          sport: selectedSport || currentFacility?.sports[0] || '',
          bookingDate: selectedDate,
          startTime,
          endTime,
          notes: bookingNotes.trim() || undefined,
        }),
      });

      const data = (await response.json().catch(() => null)) as {
        success?: boolean;
        booking?: LiveBookingConfirmation;
        error?: string;
      } | null;

      if (response.status === 409) {
        setSelectedSlotTimes([]);
        setPriceResult(null);
        await fetchAvailability();
        setSlotsError(
          data?.error ||
            'This time slot was just booked by another player. Please select another available slot.'
        );
        setCurrentStep(3);
        return;
      }

      if (!response.ok || !data?.success || !data.booking) {
        setBookingError(
          data?.error || 'Unable to complete booking. Please try again.'
        );
        return;
      }

      setConfirmedBooking(data.booking);
    } catch {
      setBookingError('Network error while submitting your booking.');
    } finally {
      setIsSubmittingBooking(false);
    }
  };

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center p-3 sm:p-4 bg-slate-950/80 backdrop-blur-sm overflow-y-auto"
      role="dialog"
      aria-modal="true"
      aria-labelledby="live-booking-modal-title"
      onClick={handleSafeClose}
    >
      <div
        className="w-full max-w-2xl bg-slate-900 border border-slate-800 rounded-3xl shadow-2xl overflow-hidden my-auto"
        onClick={(e) => e.stopPropagation()}
      >
        {/* Header */}
        <div className="px-5 py-4 sm:px-6 sm:py-5 border-b border-slate-800 bg-slate-950/60 flex items-center justify-between gap-3">
          <div>
            <div className="flex items-center gap-1.5 text-[11px] font-bold uppercase tracking-wider text-emerald-400">
              <Sparkles className="w-3.5 h-3.5" />
              <span>{venue.name}</span>
            </div>
            <h2
              id="live-booking-modal-title"
              className="text-lg sm:text-xl font-black text-white mt-0.5"
            >
              {confirmedBooking
                ? 'Booking Confirmed'
                : 'Reserve Court or Pitch'}
            </h2>
          </div>

          <button
            type="button"
            onClick={handleSafeClose}
            disabled={isCriticalBusy}
            aria-label="Close booking dialog"
            className="p-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-400 hover:text-white transition-colors disabled:opacity-40 cursor-pointer"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        {/* Progress Indicator */}
        {!confirmedBooking && (
          <div className="px-5 py-3 border-b border-slate-800/80 bg-slate-950/30">
            <div className="flex items-center justify-between gap-1 overflow-x-auto">
              {STEP_LABELS.map((label, idx) => {
                const stepNum = idx + 1;
                const isActive = stepNum === currentStep;
                const isDone = stepNum < currentStep;
                return (
                  <div
                    key={label}
                    className="flex items-center gap-1.5 shrink-0"
                  >
                    <div
                      className={`w-6 h-6 rounded-full text-[11px] font-bold flex items-center justify-center border ${
                        isDone
                          ? 'bg-emerald-500 border-emerald-500 text-slate-950'
                          : isActive
                            ? 'bg-emerald-500/20 border-emerald-400 text-emerald-300'
                            : 'bg-slate-900 border-slate-700 text-slate-500'
                      }`}
                    >
                      {isDone ? <Check className="w-3.5 h-3.5" /> : stepNum}
                    </div>
                    <span
                      className={`text-[11px] font-semibold hidden sm:inline ${
                        isActive
                          ? 'text-white'
                          : isDone
                            ? 'text-emerald-400'
                            : 'text-slate-500'
                      }`}
                    >
                      {label}
                    </span>
                  </div>
                );
              })}
            </div>
          </div>
        )}

        {/* Body */}
        <div className="p-5 sm:p-6 max-h-[70vh] overflow-y-auto space-y-5">
          {/* CONFIRMATION SCREEN */}
          {confirmedBooking ? (
            <div className="space-y-5 text-center">
              <div className="w-16 h-16 rounded-2xl bg-emerald-500/20 border border-emerald-500/40 mx-auto flex items-center justify-center text-emerald-400">
                <CheckCircle2 className="w-9 h-9" />
              </div>
              <div>
                <span className="text-xs font-bold uppercase tracking-widest text-emerald-400">
                  Reservation Confirmed
                </span>
                <h3 className="text-2xl font-black text-white mt-1">
                  {confirmedBooking.bookingRef}
                </h3>
                <p className="text-xs text-slate-400 mt-1">
                  Please present this booking reference at {venue.name} reception.
                </p>
              </div>

              <div className="bg-slate-950 border border-slate-800 rounded-2xl p-4 text-left text-xs space-y-2.5">
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400">Venue</span>
                  <span className="font-bold text-white text-right">
                    {venue.name}
                  </span>
                </div>
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400">Facility &amp; Sport</span>
                  <span className="font-bold text-white text-right">
                    {currentFacility?.name} ({confirmedBooking.sport})
                  </span>
                </div>
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400">Date</span>
                  <span className="font-bold text-white">
                    {formatDisplayDate(confirmedBooking.bookingDate)}
                  </span>
                </div>
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400">Time</span>
                  <span className="font-bold text-white">
                    {formatTimeLabel(confirmedBooking.startTime)} –{' '}
                    {formatTimeLabel(confirmedBooking.endTime)} (
                    {confirmedBooking.durationHours}h)
                  </span>
                </div>
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400">Customer</span>
                  <span className="font-bold text-white">
                    {confirmedBooking.customerName} (
                    {confirmedBooking.customerMobile})
                  </span>
                </div>
                <div className="pt-2 border-t border-slate-800 flex justify-between items-baseline">
                  <span className="text-slate-400">Total (Pay at Venue)</span>
                  <span className="text-base font-black text-emerald-400">
                    LKR {confirmedBooking.totalPrice.toLocaleString()}
                  </span>
                </div>
              </div>

              <button
                type="button"
                onClick={onClose}
                className="w-full py-3 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-black text-sm transition-colors cursor-pointer"
              >
                Done
              </button>
            </div>
          ) : currentStep === 1 ? (
            /* STEP 1: SELECT FACILITY & SPORT */
            <div className="space-y-4">
              <div>
                <h3 className="text-sm font-bold text-white">
                  1. Select Facility &amp; Sport
                </h3>
                <p className="text-xs text-slate-400 mt-0.5">
                  Choose an active court, pitch, or table at {venue.name}.
                </p>
              </div>

              {activeFacilities.length === 0 ? (
                <div className="p-6 rounded-2xl bg-slate-950 border border-slate-800 text-center text-xs text-slate-400">
                  No active facilities are currently available for booking at
                  this venue.
                </div>
              ) : (
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                  {activeFacilities.map((fac) => {
                    const isSelected = fac.id === currentFacility?.id;
                    return (
                      <button
                        key={fac.id}
                        type="button"
                        onClick={() => handleFacilityChange(fac)}
                        className={`text-left p-4 rounded-2xl border transition-all cursor-pointer ${
                          isSelected
                            ? 'bg-emerald-500/10 border-emerald-500 shadow-md shadow-emerald-500/10'
                            : 'bg-slate-950 border-slate-800 hover:border-slate-700'
                        }`}
                      >
                        <div className="flex items-center justify-between gap-2 mb-1.5">
                          <span className="text-xs font-bold text-white">
                            {fac.name}
                          </span>
                          <span className="text-[10px] px-2 py-0.5 rounded bg-slate-900 border border-slate-800 text-slate-400">
                            Min {fac.slotDurationMinutes}m
                          </span>
                        </div>
                        <p className="text-[11px] text-emerald-400 font-semibold">
                          {fac.sports.join(' • ')}
                        </p>
                        {fac.surfaceType && (
                          <p className="text-[11px] text-slate-500 mt-1">
                            {fac.surfaceType}
                          </p>
                        )}
                      </button>
                    );
                  })}
                </div>
              )}

              {currentFacility && currentFacility.sports.length > 0 && (
                <div className="pt-2">
                  <label className="block text-xs font-bold text-slate-300 mb-2">
                    Select Sport
                  </label>
                  <div className="flex flex-wrap gap-2">
                    {currentFacility.sports.map((sport) => (
                      <button
                        key={sport}
                        type="button"
                        onClick={() => setSelectedSport(sport)}
                        className={`px-3 py-1.5 rounded-xl text-xs font-bold border transition-all flex items-center gap-1.5 cursor-pointer ${
                          selectedSport === sport
                            ? 'bg-emerald-500 text-slate-950 border-emerald-500'
                            : 'bg-slate-950 text-slate-300 border-slate-800 hover:border-slate-700'
                        }`}
                      >
                        <Trophy className="w-3.5 h-3.5" />
                        <span>{sport}</span>
                      </button>
                    ))}
                  </div>
                </div>
              )}
            </div>
          ) : currentStep === 2 ? (
            /* STEP 2: SELECT DATE */
            <div className="space-y-4">
              <div>
                <h3 className="text-sm font-bold text-white">
                  2. Select Booking Date
                </h3>
                <p className="text-xs text-slate-400 mt-0.5">
                  All times and dates follow Sri Lanka time (Asia/Colombo).
                </p>
              </div>

              <div className="grid grid-cols-2 sm:grid-cols-4 gap-2.5">
                {quickDates.map((d) => {
                  const isSelected = selectedDate === d.dateStr;
                  return (
                    <button
                      key={d.dateStr}
                      type="button"
                      onClick={() => handleDateChange(d.dateStr)}
                      className={`p-3 rounded-2xl border text-left transition-all cursor-pointer ${
                        isSelected
                          ? 'bg-emerald-500/15 border-emerald-500 text-white'
                          : 'bg-slate-950 border-slate-800 text-slate-300 hover:border-slate-700'
                      }`}
                    >
                      <span className="text-[11px] font-bold text-emerald-400 block">
                        {d.dayName}
                      </span>
                      <span className="text-xs font-bold">{d.dayNum}</span>
                    </button>
                  );
                })}
              </div>

              <div className="pt-2">
                <label
                  htmlFor="live-booking-date-input"
                  className="block text-xs font-bold text-slate-300 mb-1.5"
                >
                  Or choose another date
                </label>
                <div className="relative max-w-xs">
                  <Calendar className="w-4 h-4 text-emerald-400 absolute left-3 top-1/2 -translate-y-1/2 pointer-events-none" />
                  <input
                    id="live-booking-date-input"
                    type="date"
                    min={colomboToday}
                    value={selectedDate}
                    onChange={(e) => handleDateChange(e.target.value)}
                    className="w-full bg-slate-950 border border-slate-800 rounded-xl pl-9 pr-3 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
                  />
                </div>
              </div>
            </div>
          ) : currentStep === 3 ? (
            /* STEP 3: SELECT AVAILABLE TIME SLOTS */
            <div className="space-y-4">
              <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-2">
                <div>
                  <h3 className="text-sm font-bold text-white">
                    3. Select Contiguous Time Slots
                  </h3>
                  <p className="text-xs text-slate-400 mt-0.5">
                    {currentFacility?.name} • {formatDisplayDate(selectedDate)}{' '}
                    (min {currentFacility?.slotDurationMinutes ?? 60} mins)
                  </p>
                </div>

                <button
                  type="button"
                  onClick={() => void fetchAvailability()}
                  disabled={isLoadingSlots}
                  className="text-xs text-emerald-400 hover:text-emerald-300 flex items-center gap-1 self-start sm:self-auto cursor-pointer disabled:opacity-50"
                >
                  <RefreshCw
                    className={`w-3.5 h-3.5 ${isLoadingSlots ? 'animate-spin' : ''}`}
                  />
                  <span>Refresh</span>
                </button>
              </div>

              {slotsError && (
                <div className="p-3 rounded-xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-center gap-2">
                  <AlertCircle className="w-4 h-4 shrink-0 text-rose-400" />
                  <span>{slotsError}</span>
                </div>
              )}

              {slotHint && (
                <div className="p-3 rounded-xl bg-amber-500/10 border border-amber-500/30 text-amber-300 text-xs flex items-center gap-2">
                  <AlertCircle className="w-4 h-4 shrink-0 text-amber-400" />
                  <span>{slotHint}</span>
                </div>
              )}

              {isLoadingSlots ? (
                <div className="py-10 flex flex-col items-center justify-center gap-2 text-xs text-slate-400">
                  <Loader2 className="w-6 h-6 animate-spin text-emerald-400" />
                  <span>Checking live availability...</span>
                </div>
              ) : slots.length === 0 ? (
                <div className="p-8 rounded-2xl bg-slate-950 border border-slate-800 text-center text-xs text-slate-400">
                  No time slots available for this facility and date.
                </div>
              ) : (
                <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-2">
                  {slots.map((slot) => {
                    const isSelected = selectedSlotTimes.includes(slot.slotTime);
                    return (
                      <button
                        key={slot.slotTime}
                        type="button"
                        disabled={!slot.isAvailable}
                        onClick={() => handleSlotClick(slot)}
                        className={`p-2.5 rounded-xl border text-left transition-all ${
                          !slot.isAvailable
                            ? 'bg-slate-950/40 border-slate-800/60 text-slate-600 cursor-not-allowed line-through'
                            : isSelected
                              ? 'bg-emerald-500 text-slate-950 border-emerald-400 font-bold shadow-md shadow-emerald-500/20 cursor-pointer'
                              : 'bg-slate-950 border-slate-800 text-slate-200 hover:border-emerald-500/50 cursor-pointer'
                        }`}
                      >
                        <div className="text-xs font-bold flex items-center justify-between">
                          <span>{formatTimeLabel(slot.slotTime)}</span>
                        </div>
                        <div
                          className={`text-[10px] mt-0.5 ${
                            !slot.isAvailable
                              ? 'text-slate-600'
                              : isSelected
                                ? 'text-slate-900 font-semibold'
                                : 'text-emerald-400'
                          }`}
                        >
                          {slot.isAvailable
                            ? `LKR ${slot.sessionPrice.toLocaleString()}`
                            : 'Unavailable'}
                        </div>
                      </button>
                    );
                  })}
                </div>
              )}

              {selectedSlotObjects.length >= minSlotsRequired && (
                <div className="p-3 rounded-xl bg-emerald-500/10 border border-emerald-500/30 flex items-center justify-between text-xs">
                  <span className="text-emerald-300 font-semibold flex items-center gap-1.5">
                    <Clock className="w-4 h-4" />
                    Selected: {formatTimeLabel(startTime)} –{' '}
                    {formatTimeLabel(endTime)}
                  </span>
                  <span className="text-white font-bold">
                    {selectedSlotObjects.length * 0.5} hrs
                  </span>
                </div>
              )}
            </div>
          ) : currentStep === 4 ? (
            /* STEP 4: PRICE CALCULATION */
            <div className="space-y-4">
              <div>
                <h3 className="text-sm font-bold text-white">
                  4. Review Slot &amp; Live Price
                </h3>
                <p className="text-xs text-slate-400 mt-0.5">
                  Pricing is calculated directly from the venue&apos;s live
                  schedule.
                </p>
              </div>

              {isLoadingPrice ? (
                <div className="py-10 flex flex-col items-center justify-center gap-2 text-xs text-slate-400">
                  <Loader2 className="w-6 h-6 animate-spin text-emerald-400" />
                  <span>Calculating live session price...</span>
                </div>
              ) : priceError ? (
                <div className="p-4 rounded-2xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-center gap-2">
                  <AlertCircle className="w-4 h-4 shrink-0 text-rose-400" />
                  <span>{priceError}</span>
                </div>
              ) : priceResult ? (
                <div className="bg-slate-950 border border-slate-800 rounded-2xl p-5 space-y-3 text-xs">
                  <div className="flex justify-between gap-2">
                    <span className="text-slate-400">Facility</span>
                    <span className="font-bold text-white">
                      {currentFacility?.name} ({selectedSport})
                    </span>
                  </div>
                  <div className="flex justify-between gap-2">
                    <span className="text-slate-400">Date</span>
                    <span className="font-bold text-white">
                      {formatDisplayDate(selectedDate)}
                    </span>
                  </div>
                  <div className="flex justify-between gap-2">
                    <span className="text-slate-400">Time Window</span>
                    <span className="font-bold text-white">
                      {formatTimeLabel(startTime)} – {formatTimeLabel(endTime)}
                    </span>
                  </div>
                  <div className="flex justify-between gap-2">
                    <span className="text-slate-400">Duration</span>
                    <span className="font-bold text-white">
                      {priceResult.durationHours} hours
                    </span>
                  </div>
                  <div className="flex justify-between gap-2">
                    <span className="text-slate-400">Effective Rate</span>
                    <span className="font-semibold text-slate-300">
                      LKR {priceResult.effectiveHourlyRate.toLocaleString()} / hr
                    </span>
                  </div>
                  <div className="pt-3 border-t border-slate-800 flex justify-between items-baseline">
                    <span className="text-slate-300 font-semibold">
                      Total Payable at Venue
                    </span>
                    <span className="text-xl font-black text-emerald-400">
                      LKR {priceResult.totalPrice.toLocaleString()}
                    </span>
                  </div>
                </div>
              ) : null}
            </div>
          ) : currentStep === 5 ? (
            /* STEP 5: CUSTOMER DETAILS */
            <div className="space-y-4">
              <div>
                <h3 className="text-sm font-bold text-white">
                  5. Your Contact Details
                </h3>
                <p className="text-xs text-slate-400 mt-0.5">
                  No account required. We&apos;ll verify your Sri Lankan mobile
                  number via SMS OTP.
                </p>
              </div>

              {customerError && (
                <div className="p-3 rounded-xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-center gap-2">
                  <AlertCircle className="w-4 h-4 shrink-0 text-rose-400" />
                  <span>{customerError}</span>
                </div>
              )}

              <div className="space-y-3">
                <div>
                  <label
                    htmlFor="live-booking-name"
                    className="block text-xs font-bold text-slate-300 mb-1.5"
                  >
                    Full Name
                  </label>
                  <div className="relative">
                    <User className="w-4 h-4 text-slate-500 absolute left-3.5 top-1/2 -translate-y-1/2" />
                    <input
                      id="live-booking-name"
                      type="text"
                      value={customerName}
                      onChange={(e) => setCustomerName(e.target.value)}
                      placeholder="e.g. Kavindu Perera"
                      className="w-full bg-slate-950 border border-slate-800 rounded-xl pl-10 pr-3 py-2.5 text-sm text-white placeholder:text-slate-600 focus:outline-none focus:border-emerald-500"
                    />
                  </div>
                </div>

                <div>
                  <label
                    htmlFor="live-booking-mobile"
                    className="block text-xs font-bold text-slate-300 mb-1.5"
                  >
                    Sri Lankan Mobile Number
                  </label>
                  <div className="relative">
                    <Phone className="w-4 h-4 text-slate-500 absolute left-3.5 top-1/2 -translate-y-1/2" />
                    <input
                      id="live-booking-mobile"
                      type="tel"
                      value={customerMobile}
                      onChange={(e) => {
                        setCustomerMobile(e.target.value);
                        // Reset OTP verification if the mobile number changes
                        setVerificationToken('');
                        setOtpRequested(false);
                        setOtpCode('');
                        setOtpStatusMessage('');
                        setOtpError('');
                      }}
                      placeholder="077 123 4567 or +94 77 123 4567"
                      className="w-full bg-slate-950 border border-slate-800 rounded-xl pl-10 pr-3 py-2.5 text-sm text-white placeholder:text-slate-600 focus:outline-none focus:border-emerald-500"
                    />
                  </div>
                </div>

                <div>
                  <label
                    htmlFor="live-booking-notes"
                    className="block text-xs font-bold text-slate-300 mb-1.5"
                  >
                    Notes (Optional)
                  </label>
                  <input
                    id="live-booking-notes"
                    type="text"
                    maxLength={200}
                    value={bookingNotes}
                    onChange={(e) => setBookingNotes(e.target.value)}
                    placeholder="e.g. Need bibs or extra shuttlecocks"
                    className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3.5 py-2.5 text-sm text-white placeholder:text-slate-600 focus:outline-none focus:border-emerald-500"
                  />
                </div>
              </div>
            </div>
          ) : currentStep === 6 ? (
            /* STEP 6: OTP VERIFICATION */
            <div className="space-y-4">
              <div>
                <h3 className="text-sm font-bold text-white">
                  6. Verify Mobile Number
                </h3>
                <p className="text-xs text-slate-400 mt-0.5">
                  Request a 6-digit SMS verification code for{' '}
                  <strong className="text-white">{customerMobile}</strong>.
                </p>
              </div>

              {otpError && (
                <div className="p-3 rounded-xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-start gap-2">
                  <AlertCircle className="w-4 h-4 shrink-0 mt-0.5 text-rose-400" />
                  <span>{otpError}</span>
                </div>
              )}

              {otpStatusMessage && (
                <div className="p-3 rounded-xl bg-emerald-500/10 border border-emerald-500/30 text-emerald-300 text-xs flex items-start gap-2">
                  <ShieldCheck className="w-4 h-4 shrink-0 mt-0.5 text-emerald-400" />
                  <span>{otpStatusMessage}</span>
                </div>
              )}

              <div className="flex flex-col sm:flex-row gap-3">
                <button
                  type="button"
                  onClick={() => void handleRequestOtp()}
                  disabled={isRequestingOtp || resendCooldown > 0}
                  className="px-4 py-2.5 rounded-xl bg-slate-800 hover:bg-slate-700 text-white font-bold text-xs border border-slate-700 transition-colors disabled:opacity-50 flex items-center justify-center gap-2 cursor-pointer"
                >
                  {isRequestingOtp ? (
                    <>
                      <Loader2 className="w-3.5 h-3.5 animate-spin" />
                      <span>Sending SMS...</span>
                    </>
                  ) : resendCooldown > 0 ? (
                    <span>Resend Code in {resendCooldown}s</span>
                  ) : (
                    <span>
                      {otpRequested ? 'Resend Code' : 'Send Verification Code'}
                    </span>
                  )}
                </button>
              </div>

              {otpRequested && (
                <div className="pt-2 space-y-3">
                  <div>
                    <label
                      htmlFor="live-booking-otp-input"
                      className="block text-xs font-bold text-slate-300 mb-1.5"
                    >
                      Enter 6-Digit OTP Code
                    </label>
                    <input
                      id="live-booking-otp-input"
                      type="text"
                      inputMode="numeric"
                      maxLength={6}
                      value={otpCode}
                      onChange={(e) =>
                        setOtpCode(e.target.value.replace(/\D/g, '').slice(0, 6))
                      }
                      placeholder="6-digit code"
                      className="w-full max-w-xs bg-slate-950 border border-slate-800 rounded-xl px-4 py-3 text-base tracking-[0.35em] font-mono text-white placeholder:tracking-normal placeholder:text-sm placeholder:text-slate-600 focus:outline-none focus:border-emerald-500"
                    />
                  </div>

                  <button
                    type="button"
                    onClick={() => void handleVerifyOtp()}
                    disabled={isVerifyingOtp || otpCode.length !== 6}
                    className="px-5 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-black text-xs transition-colors disabled:opacity-50 flex items-center gap-2 cursor-pointer"
                  >
                    {isVerifyingOtp ? (
                      <>
                        <Loader2 className="w-3.5 h-3.5 animate-spin" />
                        <span>Verifying...</span>
                      </>
                    ) : (
                      <>
                        <ShieldCheck className="w-4 h-4" />
                        <span>Verify Code &amp; Continue</span>
                      </>
                    )}
                  </button>
                </div>
              )}
            </div>
          ) : (
            /* STEP 7: FINAL CONFIRMATION */
            <div className="space-y-4">
              <div>
                <h3 className="text-sm font-bold text-white">
                  7. Confirm Your Reservation
                </h3>
                <p className="text-xs text-slate-400 mt-0.5">
                  Your mobile number is verified. Confirm below to lock in your
                  slot.
                </p>
              </div>

              {bookingError && (
                <div className="p-3 rounded-xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-start gap-2">
                  <AlertCircle className="w-4 h-4 shrink-0 mt-0.5 text-rose-400" />
                  <span>{bookingError}</span>
                </div>
              )}

              <div className="bg-slate-950 border border-slate-800 rounded-2xl p-4 space-y-2.5 text-xs">
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400 flex items-center gap-1">
                    <MapPin className="w-3.5 h-3.5 text-emerald-400" />
                    Venue
                  </span>
                  <span className="font-bold text-white">{venue.name}</span>
                </div>
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400">Facility &amp; Sport</span>
                  <span className="font-bold text-white">
                    {currentFacility?.name} ({selectedSport})
                  </span>
                </div>
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400">Date &amp; Time</span>
                  <span className="font-bold text-white">
                    {formatDisplayDate(selectedDate)} •{' '}
                    {formatTimeLabel(startTime)} – {formatTimeLabel(endTime)}
                  </span>
                </div>
                <div className="flex justify-between gap-2">
                  <span className="text-slate-400">Player</span>
                  <span className="font-bold text-white">
                    {customerName.trim()} ({customerMobile})
                  </span>
                </div>
                <div className="pt-2 border-t border-slate-800 flex justify-between items-baseline">
                  <span className="text-slate-300 font-semibold flex items-center gap-1">
                    <CreditCard className="w-3.5 h-3.5 text-emerald-400" />
                    Pay at Venue
                  </span>
                  <span className="text-lg font-black text-emerald-400">
                    LKR {priceResult?.totalPrice.toLocaleString()}
                  </span>
                </div>
              </div>
            </div>
          )}
        </div>

        {/* Footer Navigation */}
        {!confirmedBooking && (
          <div className="px-5 py-4 sm:px-6 border-t border-slate-800 bg-slate-950/60 flex items-center justify-between gap-3">
            <button
              type="button"
              disabled={currentStep === 1 || isCriticalBusy}
              onClick={() => setCurrentStep((prev) => Math.max(1, prev - 1))}
              className="px-4 py-2.5 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-200 font-bold text-xs transition-colors disabled:opacity-40 flex items-center gap-1.5 cursor-pointer"
            >
              <ChevronLeft className="w-4 h-4" />
              <span>Back</span>
            </button>

            {currentStep === 1 && (
              <button
                type="button"
                disabled={!currentFacility || !selectedSport}
                onClick={() => setCurrentStep(2)}
                className="px-5 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-black text-xs transition-colors disabled:opacity-40 flex items-center gap-1.5 cursor-pointer"
              >
                <span>Next: Date</span>
                <ChevronRight className="w-4 h-4" />
              </button>
            )}

            {currentStep === 2 && (
              <button
                type="button"
                disabled={!selectedDate || selectedDate < colomboToday}
                onClick={() => setCurrentStep(3)}
                className="px-5 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-black text-xs transition-colors disabled:opacity-40 flex items-center gap-1.5 cursor-pointer"
              >
                <span>Next: Time Slots</span>
                <ChevronRight className="w-4 h-4" />
              </button>
            )}

            {currentStep === 3 && (
              <button
                type="button"
                disabled={
                  isLoadingSlots ||
                  selectedSlotObjects.length < minSlotsRequired
                }
                onClick={() => setCurrentStep(4)}
                className="px-5 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-black text-xs transition-colors disabled:opacity-40 flex items-center gap-1.5 cursor-pointer"
              >
                <span>Next: Price</span>
                <ChevronRight className="w-4 h-4" />
              </button>
            )}

            {currentStep === 4 && (
              <button
                type="button"
                disabled={isLoadingPrice || !priceResult || Boolean(priceError)}
                onClick={() => setCurrentStep(5)}
                className="px-5 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-black text-xs transition-colors disabled:opacity-40 flex items-center gap-1.5 cursor-pointer"
              >
                <span>Next: Details</span>
                <ChevronRight className="w-4 h-4" />
              </button>
            )}

            {currentStep === 5 && (
              <button
                type="button"
                onClick={handleProceedFromCustomer}
                className="px-5 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-black text-xs transition-colors flex items-center gap-1.5 cursor-pointer"
              >
                <span>Next: Verify Phone</span>
                <ChevronRight className="w-4 h-4" />
              </button>
            )}

            {currentStep === 6 && (
              <button
                type="button"
                disabled={!verificationToken}
                onClick={() => setCurrentStep(7)}
                className="px-5 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-black text-xs transition-colors disabled:opacity-40 flex items-center gap-1.5 cursor-pointer"
              >
                <span>Next: Confirm</span>
                <ChevronRight className="w-4 h-4" />
              </button>
            )}

            {currentStep === 7 && (
              <button
                type="button"
                disabled={
                  isSubmittingBooking || !verificationToken || !priceResult
                }
                onClick={() => void handleConfirmBooking()}
                className="px-5 py-2.5 rounded-xl bg-gradient-to-r from-emerald-500 to-lime-500 text-slate-950 font-black text-xs shadow-lg shadow-emerald-500/20 transition-all disabled:opacity-50 flex items-center gap-1.5 cursor-pointer"
              >
                {isSubmittingBooking ? (
                  <>
                    <Loader2 className="w-4 h-4 animate-spin" />
                    <span>Confirming Booking...</span>
                  </>
                ) : (
                  <>
                    <CheckCircle2 className="w-4 h-4" />
                    <span>Confirm Booking</span>
                  </>
                )}
              </button>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

