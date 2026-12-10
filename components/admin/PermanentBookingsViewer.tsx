'use client';

import React, { useCallback, useEffect, useRef, useState } from 'react';
import type { Facility, Venue } from '@/types';
import type {
  PermanentBookingSeriesItem,
  PermanentBookingStatus,
  VenueAdminPermanentBookingsData,
} from '@/lib/supabase/venueAdmin';
import LivePermanentBookingModal from '@/components/admin/LivePermanentBookingModal';
import {
  AlertCircle,
  Ban,
  Calendar,
  CalendarOff,
  CheckCircle2,
  ChevronDown,
  ChevronUp,
  Clock,
  Loader2,
  PauseCircle,
  Phone,
  PlayCircle,
  Plus,
  RefreshCw,
  Repeat,
  RotateCcw,
  User,
} from 'lucide-react';

interface PermanentBookingsViewerProps {
  venue: Venue;
  venueId: string;
  facilities: Facility[];
  isSuperAdmin: boolean;
  onBookingsChanged?: () => Promise<unknown> | void;
}

const DAY_NAMES = [
  'Sunday',
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
] as const;

function formatDayOfWeek(dayOfWeek: number): string {
  return DAY_NAMES[dayOfWeek] ?? `Day ${dayOfWeek}`;
}

function formatTimeLabel(time: string): string {
  return time === '00:00' ? '00:00 (Midnight)' : time;
}

function getSeriesStatusBadgeClass(status: PermanentBookingStatus): string {
  switch (status) {
    case 'active':
      return 'bg-emerald-500/20 text-emerald-300 border-emerald-500/30';
    case 'paused':
      return 'bg-amber-500/20 text-amber-300 border-amber-500/30';
    case 'completed':
      return 'bg-blue-500/20 text-blue-300 border-blue-500/30';
    case 'cancelled':
      return 'bg-rose-500/20 text-rose-300 border-rose-500/30';
  }
}

function getOccurrenceStatusBadgeClass(status: string): string {
  switch (status) {
    case 'confirmed':
      return 'bg-blue-500/20 text-blue-300 border-blue-500/30';
    case 'completed':
      return 'bg-emerald-500/20 text-emerald-300 border-emerald-500/30';
    case 'released':
      return 'bg-amber-500/20 text-amber-300 border-amber-500/30';
    case 'cancelled':
    case 'no-show':
      return 'bg-rose-500/20 text-rose-300 border-rose-500/30';
    default:
      return 'bg-slate-800 text-slate-300 border-slate-700';
  }
}

export default function PermanentBookingsViewer({
  venue,
  venueId,
  facilities,
  isSuperAdmin,
  onBookingsChanged,
}: PermanentBookingsViewerProps) {
  const [data, setData] = useState<VenueAdminPermanentBookingsData | null>(
    null
  );
  const [isLoading, setIsLoading] = useState<boolean>(true);
  const [error, setError] = useState<string | null>(null);

  const [isCreateModalOpen, setIsCreateModalOpen] = useState<boolean>(false);
  const [mutatingSeriesId, setMutatingSeriesId] = useState<string | null>(null);
  const [confirmAction, setConfirmAction] = useState<{
    seriesId: string;
    action: 'pause' | 'cancel';
  } | null>(null);
  const [actionReason, setActionReason] = useState<string>('');
  const [mutatingOccurrenceKey, setMutatingOccurrenceKey] = useState<
    string | null
  >(null);
  const [confirmOccurrenceAction, setConfirmOccurrenceAction] = useState<{
    seriesId: string;
    releaseDate: string;
    action: 'release' | 'unrelease';
  } | null>(null);
  const [occurrenceReason, setOccurrenceReason] = useState<string>('');
  const [mutationError, setMutationError] = useState<string | null>(null);
  const [mutationSuccess, setMutationSuccess] = useState<string | null>(null);

  const [statusFilter, setStatusFilter] = useState<string>('all');
  const [facilitySelection, setFacilitySelection] = useState<{
    venueId: string;
    value: string;
  }>({ venueId, value: 'all' });
  const facilityFilter =
    facilitySelection.venueId === venueId ? facilitySelection.value : 'all';

  const [expandedSeriesIds, setExpandedSeriesIds] = useState<
    Record<string, boolean>
  >({});

  const requestSeqRef = useRef(0);
  const abortControllerRef = useRef<AbortController | null>(null);

  const fetchPermanentBookings = useCallback(async () => {
    abortControllerRef.current?.abort();
    const controller = new AbortController();
    abortControllerRef.current = controller;
    const requestSeq = ++requestSeqRef.current;

    setIsLoading(true);
    setError(null);

    try {
      const params = new URLSearchParams();
      if (isSuperAdmin && venueId) {
        params.set('venueId', venueId);
      }
      if (statusFilter !== 'all') {
        params.set('status', statusFilter);
      }
      if (facilityFilter !== 'all') {
        params.set('facilityId', facilityFilter);
      }

      const qs = params.toString();
      const response = await fetch(
        `/api/admin/permanent-bookings${qs ? `?${qs}` : ''}`,
        { cache: 'no-store', signal: controller.signal }
      );

      const payload = (await response.json().catch(() => ({}))) as
        | VenueAdminPermanentBookingsData
        | { error?: string };

      if (controller.signal.aborted || requestSeq !== requestSeqRef.current) {
        return;
      }

      if (!response.ok) {
        const message =
          'error' in payload && payload.error
            ? payload.error
            : 'Unable to load recurring bookings.';
        setError(message);
        setData(null);
        return;
      }

      setData(payload as VenueAdminPermanentBookingsData);
    } catch (err: unknown) {
      if (
        controller.signal.aborted ||
        requestSeq !== requestSeqRef.current ||
        (err instanceof DOMException && err.name === 'AbortError')
      ) {
        return;
      }
      setError('Network error while loading recurring bookings.');
      setData(null);
    } finally {
      if (!controller.signal.aborted && requestSeq === requestSeqRef.current) {
        setIsLoading(false);
      }
    }
  }, [venueId, isSuperAdmin, statusFilter, facilityFilter]);

  useEffect(() => {
    setConfirmAction(null);
    setConfirmOccurrenceAction(null);
    setActionReason('');
    setOccurrenceReason('');
    setMutationError(null);
    setMutationSuccess(null);
  }, [venueId]);

  useEffect(() => {
    void fetchPermanentBookings();
    return () => {
      abortControllerRef.current?.abort();
    };
  }, [fetchPermanentBookings]);

  const toggleExpanded = (seriesId: string) => {
    setExpandedSeriesIds((prev) => ({
      ...prev,
      [seriesId]: !prev[seriesId],
    }));
  };

  const handleLifecycleMutation = async (
    seriesId: string,
    action: 'pause' | 'resume' | 'cancel',
    reason?: string
  ) => {
    if (mutatingSeriesId) return;
    setMutatingSeriesId(seriesId);
    setMutationError(null);
    setMutationSuccess(null);

    try {
      const response = await fetch(
        `/api/admin/permanent-bookings/${encodeURIComponent(seriesId)}/${action}`,
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body:
            action === 'resume'
              ? undefined
              : JSON.stringify({ reason: reason?.trim() || undefined }),
        }
      );

      const payload = (await response.json().catch(() => ({}))) as {
        error?: string;
        message?: string;
      };

      if (!response.ok) {
        setMutationError(
          payload.error || `Unable to ${action} recurring series.`
        );
        return;
      }

      setConfirmAction(null);
      setActionReason('');
      setMutationSuccess(
        payload.message || `Recurring series ${action}d successfully.`
      );
      await Promise.all([
        fetchPermanentBookings(),
        Promise.resolve(onBookingsChanged?.()).catch(() => null),
      ]);
    } catch {
      setMutationError(`Network error while trying to ${action} series.`);
    } finally {
      setMutatingSeriesId(null);
    }
  };

  const handleOccurrenceMutation = async (
    seriesId: string,
    releaseDate: string,
    action: 'release' | 'unrelease',
    reason?: string
  ) => {
    const opKey = `${seriesId}:${releaseDate}`;
    if (mutatingOccurrenceKey || mutatingSeriesId) return;
    setMutatingOccurrenceKey(opKey);
    setMutationError(null);
    setMutationSuccess(null);

    try {
      const response = await fetch(
        `/api/admin/permanent-bookings/${encodeURIComponent(seriesId)}/${action}`,
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(
            action === 'release'
              ? { releaseDate, reason: reason?.trim() || undefined }
              : { releaseDate }
          ),
        }
      );

      const payload = (await response.json().catch(() => ({}))) as {
        error?: string;
        message?: string;
      };

      if (!response.ok) {
        setMutationError(
          payload.error ||
            `Unable to ${action === 'release' ? 'release' : 'restore'} occurrence on ${releaseDate}.`
        );
        return;
      }

      setConfirmOccurrenceAction(null);
      setOccurrenceReason('');
      setMutationSuccess(
        payload.message ||
          (action === 'release'
            ? `Occurrence on ${releaseDate} released.`
            : `Occurrence on ${releaseDate} restored.`)
      );
      await Promise.all([
        fetchPermanentBookings(),
        Promise.resolve(onBookingsChanged?.()).catch(() => null),
      ]);
    } catch {
      setMutationError(
        `Network error while trying to ${action === 'release' ? 'release' : 'restore'} occurrence.`
      );
    } finally {
      setMutatingOccurrenceKey(null);
    }
  };

  const activeFacilities = facilities.filter((f) => f.isActive);
  const seriesList: PermanentBookingSeriesItem[] = data?.series ?? [];
  const activeCount = seriesList.filter((s) => s.status === 'active').length;
  const totalUpcomingOccurrences = seriesList.reduce(
    (sum, s) => sum + s.upcomingOccurrences.length,
    0
  );
  const totalReleasedDates = seriesList.reduce(
    (sum, s) => sum + s.releasedDates.length,
    0
  );

  return (
    <div className="space-y-6">
      {/* Header & Filters */}
      <div className="bg-slate-900 border border-slate-800 rounded-3xl p-6 space-y-5">
        <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
          <div>
            <div className="flex items-center gap-2">
              <Repeat className="w-5 h-5 text-blue-400" />
              <h2 className="text-lg font-bold text-white">
                Recurring / Permanent Bookings
              </h2>
            </div>
            <p className="text-xs text-slate-400 mt-1">
              Manage weekly recurring court reservations, pause or resume
              active series, and inspect upcoming materialized occurrences.
            </p>
          </div>

          <div className="flex items-center gap-2.5 flex-wrap">
            <button
              type="button"
              onClick={() => {
                setMutationError(null);
                setMutationSuccess(null);
                setIsCreateModalOpen(true);
              }}
              disabled={!venue.isActive || activeFacilities.length === 0}
              className="px-3.5 py-2 rounded-xl bg-blue-600 hover:bg-blue-500 text-white text-xs font-bold transition-colors inline-flex items-center gap-1.5 disabled:opacity-50"
            >
              <Plus className="w-3.5 h-3.5" />
              <span>New Recurring Series</span>
            </button>

            <select
              aria-label="Filter by series status"
              value={statusFilter}
              onChange={(e) => setStatusFilter(e.target.value)}
              className="bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-blue-500"
            >
              <option value="all">All Statuses</option>
              <option value="active">Active</option>
              <option value="paused">Paused</option>
              <option value="completed">Completed</option>
              <option value="cancelled">Cancelled</option>
            </select>

            <select
              aria-label="Filter by facility"
              value={facilityFilter}
              onChange={(e) =>
                setFacilitySelection({ venueId, value: e.target.value })
              }
              className="bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-blue-500"
            >
              <option value="all">All Facilities</option>
              {facilities.map((f) => (
                <option key={f.id} value={f.id}>
                  {f.name}
                </option>
              ))}
            </select>

            <button
              type="button"
              onClick={() => void fetchPermanentBookings()}
              disabled={isLoading}
              className="px-3 py-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-200 text-xs font-semibold transition-colors inline-flex items-center gap-1.5 disabled:opacity-50"
            >
              <RefreshCw
                className={`w-3.5 h-3.5 ${isLoading ? 'animate-spin' : ''}`}
              />
              <span>Refresh</span>
            </button>
          </div>
        </div>

        {/* Summary Strip */}
        <div className="grid grid-cols-2 sm:grid-cols-4 gap-3">
          <div className="p-3.5 rounded-2xl bg-slate-950/70 border border-slate-800/80">
            <span className="text-[10px] font-bold uppercase tracking-wider text-slate-400 block">
              Series Shown
            </span>
            <span className="text-xl font-black text-white mt-0.5 block">
              {seriesList.length}
            </span>
          </div>
          <div className="p-3.5 rounded-2xl bg-slate-950/70 border border-slate-800/80">
            <span className="text-[10px] font-bold uppercase tracking-wider text-emerald-400 block">
              Active Series
            </span>
            <span className="text-xl font-black text-emerald-300 mt-0.5 block">
              {activeCount}
            </span>
          </div>
          <div className="p-3.5 rounded-2xl bg-slate-950/70 border border-slate-800/80">
            <span className="text-[10px] font-bold uppercase tracking-wider text-blue-400 block">
              Upcoming Occurrences
            </span>
            <span className="text-xl font-black text-blue-300 mt-0.5 block">
              {totalUpcomingOccurrences}
            </span>
          </div>
          <div className="p-3.5 rounded-2xl bg-slate-950/70 border border-slate-800/80">
            <span className="text-[10px] font-bold uppercase tracking-wider text-amber-400 block">
              Upcoming Releases
            </span>
            <span className="text-xl font-black text-amber-300 mt-0.5 block">
              {totalReleasedDates}
            </span>
          </div>
        </div>
      </div>

      {/* Mutation Feedback Banners */}
      {mutationError && (
        <div className="p-3.5 rounded-2xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-center gap-2">
          <AlertCircle className="w-4 h-4 shrink-0 text-rose-400" />
          <span>{mutationError}</span>
        </div>
      )}
      {mutationSuccess && (
        <div className="p-3.5 rounded-2xl bg-emerald-500/10 border border-emerald-500/30 text-emerald-300 text-xs flex items-center gap-2">
          <CheckCircle2 className="w-4 h-4 shrink-0 text-emerald-400" />
          <span>{mutationSuccess}</span>
        </div>
      )}

      {/* Loading State */}
      {isLoading && (
        <div className="bg-slate-900 border border-slate-800 rounded-3xl p-12 flex flex-col items-center justify-center text-center gap-3">
          <Loader2 className="w-7 h-7 animate-spin text-blue-400" />
          <p className="text-xs text-slate-400">
            Loading recurring booking series...
          </p>
        </div>
      )}

      {/* Error State */}
      {!isLoading && error && (
        <div className="bg-slate-900 border border-rose-500/30 rounded-3xl p-6 flex flex-col sm:flex-row sm:items-center justify-between gap-4">
          <div className="flex items-start gap-3">
            <AlertCircle className="w-5 h-5 text-rose-400 shrink-0 mt-0.5" />
            <div>
              <h3 className="text-sm font-bold text-rose-300">
                Unable to Load Recurring Bookings
              </h3>
              <p className="text-xs text-slate-400 mt-1">{error}</p>
            </div>
          </div>
          <button
            type="button"
            onClick={() => void fetchPermanentBookings()}
            className="px-4 py-2 rounded-xl bg-rose-500/20 hover:bg-rose-500/30 text-rose-200 border border-rose-500/30 text-xs font-bold transition-colors shrink-0"
          >
            Retry
          </button>
        </div>
      )}

      {/* Empty State */}
      {!isLoading && !error && seriesList.length === 0 && (
        <div className="bg-slate-900 border border-slate-800 rounded-3xl p-12 text-center space-y-2">
          <Repeat className="w-8 h-8 text-slate-600 mx-auto" />
          <h3 className="text-sm font-bold text-white">
            No Recurring Booking Series Found
          </h3>
          <p className="text-xs text-slate-400 max-w-md mx-auto">
            {statusFilter !== 'all' || facilityFilter !== 'all'
              ? 'No permanent booking series match the selected filters.'
              : 'This venue does not currently have any permanent or recurring weekly booking series.'}
          </p>
        </div>
      )}

      {/* Series List */}
      {!isLoading && !error && seriesList.length > 0 && (
        <div className="space-y-4">
          {seriesList.map((series) => {
            const isExpanded = Boolean(expandedSeriesIds[series.id]);
            return (
              <div
                key={series.id}
                className="bg-slate-900 border border-slate-800 rounded-3xl p-5 sm:p-6 space-y-4"
              >
                <div className="flex flex-col lg:flex-row lg:items-center justify-between gap-4">
                  {/* Left: Series Identity & Schedule */}
                  <div className="space-y-2">
                    <div className="flex items-center gap-2 flex-wrap">
                      <span className="font-mono text-xs font-bold text-blue-300 bg-blue-950/60 border border-blue-800/40 px-2.5 py-0.5 rounded-lg">
                        {series.seriesRef}
                      </span>
                      <span
                        className={`px-2.5 py-0.5 rounded-full text-[10px] font-bold uppercase tracking-wider border ${getSeriesStatusBadgeClass(
                          series.status
                        )}`}
                      >
                        {series.status}
                      </span>
                      <span className="text-xs font-semibold text-slate-300 bg-slate-800 px-2.5 py-0.5 rounded-lg">
                        {series.sport}
                      </span>
                      <span className="text-xs text-slate-400">
                        {series.facilityName}
                      </span>
                    </div>

                    <div className="flex items-center gap-4 flex-wrap text-xs text-slate-300">
                      <span className="inline-flex items-center gap-1.5 font-semibold text-white">
                        <Calendar className="w-3.5 h-3.5 text-blue-400" />
                        Every {formatDayOfWeek(series.dayOfWeek)}
                      </span>
                      <span className="inline-flex items-center gap-1.5">
                        <Clock className="w-3.5 h-3.5 text-slate-400" />
                        {formatTimeLabel(series.startTime)} –{' '}
                        {formatTimeLabel(series.endTime)} ({series.durationHours}{' '}
                        hrs)
                      </span>
                      <span className="text-slate-400">
                        Effective: {series.effectiveFrom} →{' '}
                        {series.effectiveUntil ?? 'Ongoing'}
                      </span>
                    </div>
                  </div>

                  {/* Right: Customer & Pricing */}
                  <div className="flex flex-col sm:flex-row sm:items-center gap-4 lg:gap-6">
                    <div className="space-y-1 text-xs">
                      <div className="flex items-center gap-1.5 font-semibold text-white">
                        <User className="w-3.5 h-3.5 text-slate-400" />
                        <span>{series.customerName}</span>
                      </div>
                      <div className="flex items-center gap-1.5 text-slate-400">
                        <Phone className="w-3.5 h-3.5 text-slate-500" />
                        <span>{series.customerMobile}</span>
                      </div>
                    </div>

                    <div className="text-left sm:text-right">
                      <div className="text-sm font-black text-emerald-400">
                        LKR {series.pricePerOccurrence.toLocaleString()}
                      </div>
                      <div className="text-[11px] text-slate-400">
                        LKR {series.hourlyRate.toLocaleString()}/hr • per
                        session
                      </div>
                    </div>

                    <div className="flex items-center gap-2 flex-wrap">
                      {series.status === 'active' && (
                        <button
                          type="button"
                          disabled={mutatingSeriesId === series.id}
                          onClick={() => {
                            setActionReason('');
                            setConfirmAction({
                              seriesId: series.id,
                              action: 'pause',
                            });
                          }}
                          className="px-2.5 py-2 rounded-xl bg-amber-500/15 hover:bg-amber-500/25 text-amber-300 border border-amber-500/30 text-xs font-semibold transition-colors inline-flex items-center gap-1 disabled:opacity-50"
                        >
                          <PauseCircle className="w-3.5 h-3.5" />
                          <span>Pause</span>
                        </button>
                      )}

                      {series.status === 'paused' && (
                        <button
                          type="button"
                          disabled={mutatingSeriesId === series.id}
                          onClick={() =>
                            void handleLifecycleMutation(series.id, 'resume')
                          }
                          className="px-2.5 py-2 rounded-xl bg-emerald-500/15 hover:bg-emerald-500/25 text-emerald-300 border border-emerald-500/30 text-xs font-semibold transition-colors inline-flex items-center gap-1 disabled:opacity-50"
                        >
                          {mutatingSeriesId === series.id ? (
                            <Loader2 className="w-3.5 h-3.5 animate-spin" />
                          ) : (
                            <PlayCircle className="w-3.5 h-3.5" />
                          )}
                          <span>Resume</span>
                        </button>
                      )}

                      {(series.status === 'active' ||
                        series.status === 'paused') && (
                        <button
                          type="button"
                          disabled={mutatingSeriesId === series.id}
                          onClick={() => {
                            setActionReason('');
                            setConfirmAction({
                              seriesId: series.id,
                              action: 'cancel',
                            });
                          }}
                          className="px-2.5 py-2 rounded-xl bg-rose-500/15 hover:bg-rose-500/25 text-rose-300 border border-rose-500/30 text-xs font-semibold transition-colors inline-flex items-center gap-1 disabled:opacity-50"
                        >
                          <Ban className="w-3.5 h-3.5" />
                          <span>Cancel Series</span>
                        </button>
                      )}

                      <button
                        type="button"
                        onClick={() => toggleExpanded(series.id)}
                        className="px-3 py-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-200 text-xs font-semibold transition-colors inline-flex items-center gap-1.5"
                      >
                        <span>
                          Occurrences ({series.upcomingOccurrences.length})
                        </span>
                        {isExpanded ? (
                          <ChevronUp className="w-3.5 h-3.5" />
                        ) : (
                          <ChevronDown className="w-3.5 h-3.5" />
                        )}
                      </button>
                    </div>
                  </div>
                </div>

                {confirmAction?.seriesId === series.id && (
                  <div className="p-4 rounded-2xl bg-slate-950/90 border border-slate-700 space-y-3">
                    <p className="text-xs text-slate-200 font-medium">
                      {confirmAction.action === 'pause'
                        ? 'Pause this recurring series? Future unstarted confirmed occurrences will be cancelled (released slots remain preserved) until resumed.'
                        : 'Cancel this recurring series permanently? Future unstarted confirmed occurrences will be cancelled, while released or historical bookings remain preserved.'}
                    </p>
                    <div className="flex flex-col sm:flex-row gap-2">
                      <input
                        type="text"
                        maxLength={250}
                        placeholder="Optional reason (shown on cancelled future occurrences)"
                        value={actionReason}
                        onChange={(e) => setActionReason(e.target.value)}
                        className="flex-1 bg-slate-900 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-blue-500"
                      />
                      <div className="flex items-center gap-2">
                        <button
                          type="button"
                          disabled={mutatingSeriesId === series.id}
                          onClick={() =>
                            void handleLifecycleMutation(
                              series.id,
                              confirmAction.action,
                              actionReason
                            )
                          }
                          className={`px-3.5 py-2 rounded-xl text-xs font-bold text-white transition-colors inline-flex items-center gap-1.5 disabled:opacity-50 ${
                            confirmAction.action === 'pause'
                              ? 'bg-amber-600 hover:bg-amber-500'
                              : 'bg-rose-600 hover:bg-rose-500'
                          }`}
                        >
                          {mutatingSeriesId === series.id && (
                            <Loader2 className="w-3.5 h-3.5 animate-spin" />
                          )}
                          <span>
                            Confirm{' '}
                            {confirmAction.action === 'pause'
                              ? 'Pause'
                              : 'Cancel'}
                          </span>
                        </button>
                        <button
                          type="button"
                          disabled={mutatingSeriesId === series.id}
                          onClick={() => {
                            setConfirmAction(null);
                            setActionReason('');
                          }}
                          className="px-3 py-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-300 text-xs font-semibold"
                        >
                          Dismiss
                        </button>
                      </div>
                    </div>
                  </div>
                )}

                {series.notes && (
                  <p className="text-xs text-slate-400 bg-slate-950/60 border border-slate-800/80 rounded-xl px-3.5 py-2">
                    Notes: {series.notes}
                  </p>
                )}

                {/* Expanded Upcoming Occurrences & Releases */}
                {isExpanded && (
                  <div className="pt-3 border-t border-slate-800 space-y-4">
                    {confirmOccurrenceAction?.seriesId === series.id && (
                      <div className="p-4 rounded-2xl bg-slate-950/90 border border-slate-700 space-y-3">
                        <p className="text-xs text-slate-200 font-medium">
                          {confirmOccurrenceAction.action === 'release'
                            ? `Release occurrence on ${confirmOccurrenceAction.releaseDate}? This opens the slot for customer bookings while keeping the rest of the series active.`
                            : `Restore occurrence on ${confirmOccurrenceAction.releaseDate}? This reclaims the slot if no customer has booked it.`}
                        </p>
                        <div className="flex flex-col sm:flex-row gap-2">
                          {confirmOccurrenceAction.action === 'release' && (
                            <input
                              type="text"
                              maxLength={250}
                              placeholder="Optional release reason (e.g., Team travelling)"
                              value={occurrenceReason}
                              onChange={(e) =>
                                setOccurrenceReason(e.target.value)
                              }
                              className="flex-1 bg-slate-900 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-blue-500"
                            />
                          )}
                          <div className="flex items-center gap-2">
                            <button
                              type="button"
                              disabled={
                                mutatingOccurrenceKey ===
                                `${series.id}:${confirmOccurrenceAction.releaseDate}`
                              }
                              onClick={() =>
                                void handleOccurrenceMutation(
                                  series.id,
                                  confirmOccurrenceAction.releaseDate,
                                  confirmOccurrenceAction.action,
                                  occurrenceReason
                                )
                              }
                              className={`px-3.5 py-2 rounded-xl text-xs font-bold text-white transition-colors inline-flex items-center gap-1.5 disabled:opacity-50 ${
                                confirmOccurrenceAction.action === 'release'
                                  ? 'bg-amber-600 hover:bg-amber-500'
                                  : 'bg-emerald-600 hover:bg-emerald-500'
                              }`}
                            >
                              {mutatingOccurrenceKey ===
                                `${series.id}:${confirmOccurrenceAction.releaseDate}` && (
                                <Loader2 className="w-3.5 h-3.5 animate-spin" />
                              )}
                              <span>
                                Confirm{' '}
                                {confirmOccurrenceAction.action === 'release'
                                  ? 'Release'
                                  : 'Restore'}
                              </span>
                            </button>
                            <button
                              type="button"
                              disabled={
                                mutatingOccurrenceKey ===
                                `${series.id}:${confirmOccurrenceAction.releaseDate}`
                              }
                              onClick={() => {
                                setConfirmOccurrenceAction(null);
                                setOccurrenceReason('');
                              }}
                              className="px-3 py-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-300 text-xs font-semibold"
                            >
                              Dismiss
                            </button>
                          </div>
                        </div>
                      </div>
                    )}

                    <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
                    <div className="lg:col-span-2 space-y-2">
                      <h4 className="text-xs font-bold uppercase tracking-wider text-slate-400">
                        Upcoming Materialized Occurrences (
                        {series.upcomingOccurrences.length})
                      </h4>
                      {series.upcomingOccurrences.length === 0 ? (
                        <p className="text-xs text-slate-500 py-2">
                          No upcoming materialized occurrences from{' '}
                          {data?.todayDate ?? 'today'}.
                        </p>
                      ) : (
                        <div className="overflow-x-auto rounded-2xl border border-slate-800">
                          <table className="w-full text-left text-xs">
                            <thead className="bg-slate-950/80 text-slate-400 uppercase text-[10px]">
                              <tr>
                                <th className="py-2.5 px-3">Date</th>
                                <th className="py-2.5 px-3">Ref</th>
                                <th className="py-2.5 px-3">Time</th>
                                <th className="py-2.5 px-3">Status</th>
                                <th className="py-2.5 px-3">Payment</th>
                                <th className="py-2.5 px-3 text-right">
                                  Total
                                </th>
                                <th className="py-2.5 px-3 text-right">
                                  Action
                                </th>
                              </tr>
                            </thead>
                            <tbody className="divide-y divide-slate-800/70">
                              {series.upcomingOccurrences.map((occ) => {
                                const occKey = `${series.id}:${occ.date}`;
                                const isOccMutating =
                                  mutatingOccurrenceKey === occKey;
                                const canRelease =
                                  series.status === 'active' &&
                                  occ.status === 'confirmed';
                                const canRestore =
                                  series.status === 'active' &&
                                  occ.status === 'released';
                                return (
                                  <tr
                                    key={occ.id}
                                    className="hover:bg-slate-800/30"
                                  >
                                    <td className="py-2 px-3 font-medium text-white">
                                      {occ.date}
                                    </td>
                                    <td className="py-2 px-3 font-mono text-slate-300">
                                      {occ.bookingRef}
                                    </td>
                                    <td className="py-2 px-3 text-slate-300">
                                      {formatTimeLabel(occ.startTime)} –{' '}
                                      {formatTimeLabel(occ.endTime)}
                                    </td>
                                    <td className="py-2 px-3">
                                      <span
                                        className={`px-2 py-0.5 rounded text-[10px] font-semibold border ${getOccurrenceStatusBadgeClass(
                                          occ.status
                                        )}`}
                                      >
                                        {occ.status}
                                      </span>
                                    </td>
                                    <td className="py-2 px-3 text-slate-300">
                                      {occ.paymentStatus === 'collected_at_venue'
                                        ? 'Collected'
                                        : 'Pending'}
                                    </td>
                                    <td className="py-2 px-3 text-right font-semibold text-emerald-300">
                                      LKR {occ.totalPrice.toLocaleString()}
                                    </td>
                                    <td className="py-2 px-3 text-right">
                                      {canRelease && (
                                        <button
                                          type="button"
                                          disabled={
                                            isOccMutating ||
                                            Boolean(mutatingSeriesId)
                                          }
                                          onClick={() => {
                                            setOccurrenceReason('');
                                            setConfirmOccurrenceAction({
                                              seriesId: series.id,
                                              releaseDate: occ.date,
                                              action: 'release',
                                            });
                                          }}
                                          className="px-2 py-1 rounded-lg bg-amber-500/15 hover:bg-amber-500/25 text-amber-300 border border-amber-500/30 text-[11px] font-semibold transition-colors inline-flex items-center gap-1 disabled:opacity-50"
                                        >
                                          <CalendarOff className="w-3 h-3" />
                                          <span>Release</span>
                                        </button>
                                      )}
                                      {canRestore && (
                                        <button
                                          type="button"
                                          disabled={
                                            isOccMutating ||
                                            Boolean(mutatingSeriesId)
                                          }
                                          onClick={() => {
                                            setOccurrenceReason('');
                                            setConfirmOccurrenceAction({
                                              seriesId: series.id,
                                              releaseDate: occ.date,
                                              action: 'unrelease',
                                            });
                                          }}
                                          className="px-2 py-1 rounded-lg bg-emerald-500/15 hover:bg-emerald-500/25 text-emerald-300 border border-emerald-500/30 text-[11px] font-semibold transition-colors inline-flex items-center gap-1 disabled:opacity-50"
                                        >
                                          <RotateCcw className="w-3 h-3" />
                                          <span>Restore</span>
                                        </button>
                                      )}
                                    </td>
                                  </tr>
                                );
                              })}
                            </tbody>
                          </table>
                        </div>
                      )}
                    </div>

                    <div className="space-y-2">
                      <h4 className="text-xs font-bold uppercase tracking-wider text-slate-400 flex items-center gap-1.5">
                        <CalendarOff className="w-3.5 h-3.5 text-amber-400" />
                        <span>
                          Released Dates ({series.releasedDates.length})
                        </span>
                      </h4>
                      {series.releasedDates.length === 0 ? (
                        <p className="text-xs text-slate-500 py-2">
                          No upcoming released dates.
                        </p>
                      ) : (
                        <div className="space-y-2">
                          {series.releasedDates.map((rel) => (
                            <div
                              key={rel.id}
                              className="p-3 rounded-2xl bg-amber-500/10 border border-amber-500/20 text-xs flex items-start justify-between gap-2"
                            >
                              <div className="space-y-1">
                                <div className="font-bold text-amber-300">
                                  {rel.releaseDate}
                                </div>
                                {rel.reason && (
                                  <div className="text-slate-300">
                                    {rel.reason}
                                  </div>
                                )}
                              </div>
                              {series.status === 'active' && (
                                <button
                                  type="button"
                                  disabled={
                                    mutatingOccurrenceKey ===
                                      `${series.id}:${rel.releaseDate}` ||
                                    Boolean(mutatingSeriesId)
                                  }
                                  onClick={() => {
                                    setOccurrenceReason('');
                                    setConfirmOccurrenceAction({
                                      seriesId: series.id,
                                      releaseDate: rel.releaseDate,
                                      action: 'unrelease',
                                    });
                                  }}
                                  className="px-2 py-1 rounded-lg bg-emerald-500/15 hover:bg-emerald-500/25 text-emerald-300 border border-emerald-500/30 text-[11px] font-semibold transition-colors inline-flex items-center gap-1 shrink-0 disabled:opacity-50"
                                >
                                  <RotateCcw className="w-3 h-3" />
                                  <span>Restore</span>
                                </button>
                              )}
                            </div>
                          ))}
                        </div>
                      )}
                    </div>
                    </div>
                  </div>
                )}
              </div>
            );
          })}
        </div>
      )}
      <LivePermanentBookingModal
        isOpen={isCreateModalOpen}
        onClose={() => setIsCreateModalOpen(false)}
        venue={venue}
        facilities={facilities}
        isSuperAdmin={isSuperAdmin}
        onSeriesCreated={async (created) => {
          setMutationSuccess(
            `Recurring series ${created.seriesRef} created for ${created.customerName}.`
          );
          await Promise.all([
            fetchPermanentBookings(),
            Promise.resolve(onBookingsChanged?.()).catch(() => null),
          ]);
        }}
      />
    </div>
  );
}

