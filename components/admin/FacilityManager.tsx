'use client';

import React, { useState } from 'react';
import type { Facility, SportType } from '@/types';
import {
  Plus,
  Edit3,
  Power,
  Check,
  AlertCircle,
  CheckCircle2,
  Layers,
  Loader2,
} from 'lucide-react';

interface FacilityManagerProps {
  venueId: string;
  facilities: Facility[];
  isSuperAdmin?: boolean;
  onFacilitiesChanged: () => Promise<unknown> | void;
}

const ALL_SPORTS: SportType[] = [
  'Football',
  'Futsal',
  'Badminton',
  'Basketball',
  'Snooker',
  '8-Ball Pool',
  'Cricket Nets',
  'Table Tennis',
];

export default function FacilityManager({
  venueId,
  facilities,
  isSuperAdmin = false,
  onFacilitiesChanged,
}: FacilityManagerProps) {
  // Modal / Form state
  const [isFormOpen, setIsFormOpen] = useState(false);
  const [editingFacilityId, setEditingFacilityId] = useState<string | null>(null);

  const [name, setName] = useState('');
  const [selectedSports, setSelectedSports] = useState<SportType[]>(['Futsal']);
  const [slotDuration, setSlotDuration] = useState<number>(60);
  const [bufferMinutes, setBufferMinutes] = useState<number>(0);
  const [surfaceType, setSurfaceType] = useState('');
  const [featuresStr, setFeaturesStr] = useState('');

  const [isSubmitting, setIsSubmitting] = useState(false);
  const [togglingId, setTogglingId] = useState<string | null>(null);
  const [confirmDeactivateId, setConfirmDeactivateId] = useState<string | null>(null);

  const [errorMsg, setErrorMsg] = useState('');
  const [bannerError, setBannerError] = useState<string | null>(null);
  const [bannerSuccess, setBannerSuccess] = useState<string | null>(null);
  const [bannerWarning, setBannerWarning] = useState<string | null>(null);

  const handleOpenAdd = () => {
    setEditingFacilityId(null);
    setName('');
    setSelectedSports(['Futsal']);
    setSlotDuration(60);
    setBufferMinutes(0);
    setSurfaceType('');
    setFeaturesStr('');
    setErrorMsg('');
    setBannerError(null);
    setBannerSuccess(null);
    setBannerWarning(null);
    setIsFormOpen(true);
  };

  const handleOpenEdit = (fac: Facility) => {
    setEditingFacilityId(fac.id);
    setName(fac.name);
    setSelectedSports(fac.sports.length > 0 ? fac.sports : ['Futsal']);
    setSlotDuration(fac.slotDurationMinutes);
    setBufferMinutes(fac.bufferMinutes);
    setSurfaceType(fac.surfaceType || '');
    setFeaturesStr(fac.features.join(', '));
    setErrorMsg('');
    setBannerError(null);
    setBannerSuccess(null);
    setBannerWarning(null);
    setIsFormOpen(true);
  };

  const toggleSport = (sport: SportType) => {
    if (selectedSports.includes(sport)) {
      if (selectedSports.length > 1) {
        setSelectedSports(selectedSports.filter((s) => s !== sport));
      }
    } else {
      setSelectedSports([...selectedSports, sport]);
    }
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (isSubmitting) return;

    if (!name.trim()) {
      setErrorMsg('Please specify facility name (e.g. Main Futsal Court)');
      return;
    }
    if (selectedSports.length === 0) {
      setErrorMsg('Please choose at least one supported sport');
      return;
    }

    const features = featuresStr
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean);

    setIsSubmitting(true);
    setErrorMsg('');
    setBannerError(null);
    setBannerSuccess(null);
    setBannerWarning(null);

    try {
      const endpoint = editingFacilityId
        ? `/api/admin/facilities/${encodeURIComponent(editingFacilityId)}`
        : '/api/admin/facilities';

      const bodyPayload: Record<string, unknown> = {
        name: name.trim(),
        sports: selectedSports,
        slotDurationMinutes: slotDuration,
        bufferMinutes,
        surfaceType: surfaceType.trim(),
        features,
      };

      if (!editingFacilityId && isSuperAdmin && venueId) {
        bodyPayload.venueId = venueId;
      }

      const response = await fetch(endpoint, {
        method: editingFacilityId ? 'PATCH' : 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(bodyPayload),
      });

      const payload = (await response.json().catch(() => ({}))) as {
        facility?: Facility;
        message?: string;
        error?: string;
      };

      if (!response.ok || !payload.facility) {
        setErrorMsg(payload.error || 'Unable to save facility.');
        return;
      }

      setIsFormOpen(false);
      setBannerSuccess(
        payload.message ||
          `Facility "${payload.facility.name}" saved successfully.`
      );

      const refreshed = await Promise.resolve(onFacilitiesChanged()).catch(
        () => null
      );
      if (!refreshed) {
        setBannerWarning(
          'Facility saved, but refreshing the dashboard list failed. Reload the page to verify latest data.'
        );
      }
    } catch {
      setErrorMsg('Network error while saving facility.');
    } finally {
      setIsSubmitting(false);
    }
  };

  const handleToggleActive = async (fac: Facility, nextActive: boolean) => {
    if (togglingId) return;

    setTogglingId(fac.id);
    setConfirmDeactivateId(null);
    setBannerError(null);
    setBannerSuccess(null);
    setBannerWarning(null);

    try {
      const response = await fetch(
        `/api/admin/facilities/${encodeURIComponent(fac.id)}`,
        {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ isActive: nextActive }),
        }
      );

      const payload = (await response.json().catch(() => ({}))) as {
        facility?: Facility;
        message?: string;
        error?: string;
      };

      if (!response.ok || !payload.facility) {
        setBannerError(payload.error || 'Unable to update facility status.');
        return;
      }

      setBannerSuccess(
        payload.message ||
          `Facility "${payload.facility.name}" is now ${
            payload.facility.isActive ? 'active' : 'deactivated'
          }.`
      );

      const refreshed = await Promise.resolve(onFacilitiesChanged()).catch(
        () => null
      );
      if (!refreshed) {
        setBannerWarning(
          'Facility status updated, but refreshing the dashboard list failed. Reload the page to see latest status.'
        );
      }
    } catch {
      setBannerError('Network error while updating facility status.');
    } finally {
      setTogglingId(null);
    }
  };

  return (
    <div className="space-y-8">
      {/* Header */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4 pb-4 border-b border-slate-800">
        <div>
          <span className="text-xs font-bold text-emerald-400 uppercase tracking-widest">
            Inventory & Court Management
          </span>
          <h2 className="text-xl sm:text-2xl font-black text-white mt-1">
            Facilities, Pitches & Tables
          </h2>
          <p className="text-xs text-slate-400 mt-1">
            Manage individual pitches, courts, duration rules, and supported sports for this venue.
          </p>
        </div>

        <button
          type="button"
          onClick={handleOpenAdd}
          className="px-4 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold text-xs shadow-md shadow-emerald-500/20 transition-all flex items-center gap-1.5 self-start sm:self-auto cursor-pointer"
        >
          <Plus className="w-4 h-4" />
          <span>Add New Facility</span>
        </button>
      </div>

      {/* Status Banners */}
      {bannerError && (
        <div className="p-3.5 rounded-2xl bg-rose-500/10 border border-rose-500/30 text-rose-300 text-xs flex items-center gap-2">
          <AlertCircle className="w-4 h-4 shrink-0 text-rose-400" />
          <span>{bannerError}</span>
        </div>
      )}

      {bannerSuccess && (
        <div className="p-3.5 rounded-2xl bg-emerald-500/10 border border-emerald-500/30 text-emerald-300 text-xs flex items-center gap-2">
          <CheckCircle2 className="w-4 h-4 shrink-0 text-emerald-400" />
          <span>{bannerSuccess}</span>
        </div>
      )}

      {bannerWarning && (
        <div className="p-3.5 rounded-2xl bg-amber-500/10 border border-amber-500/30 text-amber-300 text-xs flex items-center gap-2">
          <AlertCircle className="w-4 h-4 shrink-0 text-amber-400" />
          <span>{bannerWarning}</span>
        </div>
      )}

      {/* Facilities Cards Grid */}
      {facilities.length === 0 ? (
        <div className="p-10 rounded-3xl bg-slate-900 border border-slate-800 text-center space-y-3">
          <Layers className="w-8 h-8 text-slate-500 mx-auto" />
          <p className="text-sm font-semibold text-slate-200">
            No facilities configured for this venue yet.
          </p>
          <p className="text-xs text-slate-400">
            Click &quot;Add New Facility&quot; to create your first court, pitch, or table.
          </p>
        </div>
      ) : (
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4">
          {facilities.map((fac) => {
            const isToggling = togglingId === fac.id;
            const showDeactivateConfirm = confirmDeactivateId === fac.id;

            return (
              <div
                key={fac.id}
                className={`rounded-2xl border p-5 flex flex-col justify-between transition-all ${
                  fac.isActive
                    ? 'bg-slate-900 border-slate-800'
                    : 'bg-slate-950/60 border-slate-900 opacity-75'
                }`}
              >
                <div>
                  <div className="flex items-center justify-between mb-3">
                    <span
                      className={`px-2 py-0.5 rounded text-[10px] font-bold uppercase tracking-wider ${
                        fac.isActive
                          ? 'bg-emerald-500/20 text-emerald-400 border border-emerald-500/30'
                          : 'bg-slate-800 text-slate-400 border border-slate-700'
                      }`}
                    >
                      {fac.isActive ? 'Active' : 'Inactive'}
                    </span>

                    <button
                      type="button"
                      disabled={Boolean(togglingId)}
                      onClick={() => {
                        if (fac.isActive) {
                          setConfirmDeactivateId(fac.id);
                        } else {
                          void handleToggleActive(fac, true);
                        }
                      }}
                      className={`p-1.5 rounded-lg text-xs font-semibold transition-colors disabled:opacity-40 cursor-pointer ${
                        fac.isActive
                          ? 'text-slate-400 hover:text-rose-400 hover:bg-rose-950/30'
                          : 'text-slate-400 hover:text-emerald-400 hover:bg-emerald-950/30'
                      }`}
                      title={
                        fac.isActive ? 'Deactivate facility' : 'Activate facility'
                      }
                    >
                      {isToggling ? (
                        <Loader2 className="w-3.5 h-3.5 animate-spin" />
                      ) : (
                        <Power className="w-3.5 h-3.5" />
                      )}
                    </button>
                  </div>

                  <h3 className="text-base font-bold text-white mb-1">
                    {fac.name}
                  </h3>

                  <div className="flex flex-wrap gap-1 mb-2">
                    {fac.sports.map((s) => (
                      <span
                        key={s}
                        className="text-[10px] px-1.5 py-0.5 rounded bg-slate-800 text-slate-300"
                      >
                        {s}
                      </span>
                    ))}
                  </div>

                  {fac.surfaceType && (
                    <p className="text-xs text-slate-400 mb-2">
                      <span className="text-slate-500">Surface:</span>{' '}
                      {fac.surfaceType}
                    </p>
                  )}

                  {fac.features.length > 0 && (
                    <p className="text-[11px] text-slate-400 mb-2">
                      <span className="text-slate-500">Features:</span>{' '}
                      {fac.features.join(', ')}
                    </p>
                  )}

                  <div className="text-xs text-slate-400 space-y-1 pt-2 border-t border-slate-800/80">
                    <div className="flex items-center justify-between">
                      <span>Slot Duration:</span>
                      <strong className="text-slate-200">
                        {fac.slotDurationMinutes} mins
                      </strong>
                    </div>
                    <div className="flex items-center justify-between">
                      <span>Buffer Interval:</span>
                      <strong className="text-slate-200">
                        {fac.bufferMinutes} mins
                      </strong>
                    </div>
                  </div>
                </div>

                {showDeactivateConfirm ? (
                  <div className="mt-4 p-3 rounded-xl bg-rose-950/30 border border-rose-500/30 space-y-2">
                    <p className="text-[11px] text-rose-200 leading-relaxed">
                      Deactivating blocks new bookings while preserving existing reservations. Continue?
                    </p>
                    <div className="flex items-center gap-2">
                      <button
                        type="button"
                        disabled={isToggling}
                        onClick={() => void handleToggleActive(fac, false)}
                        className="flex-1 py-1.5 px-2 rounded-lg bg-rose-600 hover:bg-rose-500 text-white text-[11px] font-bold disabled:opacity-40"
                      >
                        {isToggling ? 'Deactivating...' : 'Confirm'}
                      </button>
                      <button
                        type="button"
                        disabled={isToggling}
                        onClick={() => setConfirmDeactivateId(null)}
                        className="py-1.5 px-2.5 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-300 text-[11px]"
                      >
                        Back
                      </button>
                    </div>
                  </div>
                ) : (
                  <div className="pt-4 mt-4 border-t border-slate-800/80 flex items-center justify-end">
                    <button
                      type="button"
                      onClick={() => handleOpenEdit(fac)}
                      className="px-3 py-1.5 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-300 hover:text-white text-xs font-semibold transition-colors flex items-center gap-1.5 cursor-pointer"
                    >
                      <Edit3 className="w-3.5 h-3.5" />
                      <span>Edit Specs</span>
                    </button>
                  </div>
                )}
              </div>
            );
          })}
        </div>
      )}

      {/* Add / Edit Facility Modal Dialog */}
      {isFormOpen && (
        <div className="fixed inset-0 z-50 bg-slate-950/80 backdrop-blur-sm flex items-center justify-center p-4">
          <div className="w-full max-w-md bg-slate-900 border border-slate-800 rounded-3xl p-6 shadow-2xl space-y-5 animate-in zoom-in-95 duration-150">
            <div>
              <h3 className="text-base font-bold text-white">
                {editingFacilityId
                  ? 'Edit Facility Specs'
                  : 'Add New Pitch / Court'}
              </h3>
              <p className="text-xs text-slate-400 mt-0.5">
                Configure facility naming, sport tags, and booking duration.
              </p>
            </div>

            {errorMsg && (
              <div className="p-3 rounded-xl bg-rose-500/10 border border-rose-500/30 text-rose-400 text-xs flex items-center gap-2">
                <AlertCircle className="w-4 h-4 shrink-0" />
                <span>{errorMsg}</span>
              </div>
            )}

            <form onSubmit={handleSubmit} className="space-y-4 text-xs">
              <div>
                <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1">
                  Facility Name *
                </label>
                <input
                  type="text"
                  maxLength={100}
                  placeholder="e.g. Turf Pitch 3, Badminton Court 2"
                  value={name}
                  onChange={(e) => setName(e.target.value)}
                  className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
                />
              </div>

              <div>
                <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                  Supported Sports (Multi-Select) *
                </label>
                <div className="grid grid-cols-2 gap-1.5">
                  {ALL_SPORTS.map((sport) => {
                    const isSelected = selectedSports.includes(sport);
                    return (
                      <button
                        key={sport}
                        type="button"
                        onClick={() => toggleSport(sport)}
                        className={`p-2 rounded-lg border text-left transition-colors flex items-center justify-between ${
                          isSelected
                            ? 'bg-emerald-950/40 border-emerald-500 text-emerald-300 font-semibold'
                            : 'bg-slate-950 border-slate-800 text-slate-400'
                        }`}
                      >
                        <span>{sport}</span>
                        {isSelected && (
                          <Check className="w-3.5 h-3.5 text-emerald-400" />
                        )}
                      </button>
                    );
                  })}
                </div>
              </div>

              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1">
                    Slot Duration
                  </label>
                  <select
                    value={slotDuration}
                    onChange={(e) => setSlotDuration(Number(e.target.value))}
                    className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-emerald-500"
                  >
                    <option value={30}>30 minutes</option>
                    <option value={60}>60 minutes (Standard)</option>
                    <option value={90}>90 minutes</option>
                    <option value={120}>120 minutes</option>
                  </select>
                </div>

                <div>
                  <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1">
                    Buffer Between Slots
                  </label>
                  <select
                    value={bufferMinutes}
                    onChange={(e) => setBufferMinutes(Number(e.target.value))}
                    className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-emerald-500"
                  >
                    <option value={0}>0 mins (Consecutive)</option>
                    <option value={15}>15 mins transition</option>
                    <option value={30}>30 mins transition</option>
                  </select>
                </div>
              </div>

              <div>
                <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1">
                  Surface Specification
                </label>
                <input
                  type="text"
                  maxLength={120}
                  placeholder="e.g. FIFA Quality Pro Synthetic Grass 50mm"
                  value={surfaceType}
                  onChange={(e) => setSurfaceType(e.target.value)}
                  className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-emerald-500"
                />
              </div>

              <div>
                <label className="block font-bold uppercase tracking-wider text-slate-400 mb-1">
                  Key Features (Comma-Separated)
                </label>
                <input
                  type="text"
                  placeholder="Floodlights, Scoreboard, Perimeter Nets"
                  value={featuresStr}
                  onChange={(e) => setFeaturesStr(e.target.value)}
                  className="w-full bg-slate-950 border border-slate-800 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-emerald-500"
                />
              </div>

              <div className="pt-3 border-t border-slate-800 flex items-center justify-end gap-2">
                <button
                  type="button"
                  disabled={isSubmitting}
                  onClick={() => setIsFormOpen(false)}
                  className="px-4 py-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-300 font-semibold disabled:opacity-40"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  disabled={isSubmitting}
                  className="px-5 py-2 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold shadow-md shadow-emerald-500/20 flex items-center gap-1.5 disabled:opacity-40"
                >
                  {isSubmitting && <Loader2 className="w-3.5 h-3.5 animate-spin" />}
                  <span>{isSubmitting ? 'Saving...' : 'Save Facility'}</span>
                </button>
              </div>
            </form>
          </div>
        </div>
      )}
    </div>
  );
}
