'use client';

import React, { useEffect, useMemo, useState } from 'react';
import type { DayType, Facility, PricingRule } from '@/types';
import {
  Plus,
  Trash2,
  Edit3,
  Check,
  AlertCircle,
  Sparkles,
  Info,
  Loader2,
} from 'lucide-react';

interface PricingEditorProps {
  venueId: string;
  facilities: Facility[];
  pricingRules: PricingRule[];
  onPricingChanged: () => Promise<unknown> | void;
}

const TIME_OPTIONS = (() => {
  const opts: string[] = [];
  for (let h = 6; h < 24; h += 1) {
    opts.push(`${String(h).padStart(2, '0')}:00`);
    opts.push(`${String(h).padStart(2, '0')}:30`);
  }
  opts.push('00:00');
  return opts;
})();

function toMinutes(hhmm: string): number {
  const [hStr, mStr = '0'] = hhmm.split(':');
  const h = Number(hStr);
  const m = Number(mStr);
  return h === 0 && m === 0 ? 1440 : h * 60 + m;
}

export default function PricingEditor({
  venueId,
  facilities,
  pricingRules,
  onPricingChanged,
}: PricingEditorProps) {
  const [selectedFacilityId, setSelectedFacilityId] = useState<string>(
    facilities[0]?.id ?? ''
  );
  const [dayType, setDayType] = useState<DayType>('all');
  const [startTime, setStartTime] = useState<string>('06:00');
  const [endTime, setEndTime] = useState<string>('23:00');
  const [pricePerHour, setPricePerHour] = useState<number>(2000);

  const [editingRuleId, setEditingRuleId] = useState<string | null>(null);
  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null);
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [deletingId, setDeletingId] = useState<string | null>(null);

  const [formError, setFormError] = useState<string>('');
  const [successMessage, setSuccessMessage] = useState<string>('');
  const [warningMessage, setWarningMessage] = useState<string>('');

  // Keep selectedFacilityId synced when venue switches or facilities load
  useEffect(() => {
    if (
      facilities.length > 0 &&
      !facilities.some((f) => f.id === selectedFacilityId)
    ) {
      setSelectedFacilityId(facilities[0].id);
    } else if (facilities.length === 0) {
      setSelectedFacilityId('');
    }
    setEditingRuleId(null);
    setConfirmDeleteId(null);
  }, [venueId, facilities, selectedFacilityId]);

  const facilityMap = useMemo(
    () => new Map(facilities.map((f) => [f.id, f])),
    [facilities]
  );

  const facilitiesMissingRules = useMemo(
    () =>
      facilities.filter(
        (f) => f.isActive && !pricingRules.some((r) => r.facilityId === f.id)
      ),
    [facilities, pricingRules]
  );

  const handleStartEdit = (rule: PricingRule) => {
    setEditingRuleId(rule.id);
    setSelectedFacilityId(rule.facilityId);
    setDayType(rule.dayType);
    setStartTime(rule.startTime);
    setEndTime(rule.endTime);
    setPricePerHour(rule.pricePerHour);
    setConfirmDeleteId(null);
    setFormError('');
    setSuccessMessage('');
    setWarningMessage('');
  };

  const handleCancelEdit = () => {
    setEditingRuleId(null);
    setFormError('');
    setStartTime('06:00');
    setEndTime('23:00');
    setPricePerHour(2000);
  };

  const handleSaveRule = async (e: React.FormEvent) => {
    e.preventDefault();
    if (isSubmitting) return;

    setFormError('');
    setSuccessMessage('');
    setWarningMessage('');

    if (!selectedFacilityId) {
      setFormError('Please select a facility.');
      return;
    }

    const startMin = toMinutes(startTime);
    const endMin = toMinutes(endTime);

    if (endMin <= startMin) {
      setFormError('End time must be later than start time.');
      return;
    }

    if (
      !Number.isFinite(pricePerHour) ||
      pricePerHour < 500 ||
      pricePerHour > 100000
    ) {
      setFormError('Hourly rate must be between LKR 500 and LKR 100,000.');
      return;
    }

    setIsSubmitting(true);

    try {
      const endpoint = editingRuleId
        ? `/api/admin/pricing/${encodeURIComponent(editingRuleId)}`
        : '/api/admin/pricing';

      const response = await fetch(endpoint, {
        method: editingRuleId ? 'PATCH' : 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          facilityId: selectedFacilityId,
          dayType,
          startTime,
          endTime,
          pricePerHour: Number(pricePerHour),
        }),
      });

      const payload = (await response.json().catch(() => ({}))) as {
        rule?: PricingRule;
        message?: string;
        error?: string;
      };

      if (!response.ok || !payload.rule) {
        setFormError(payload.error || 'Unable to save pricing rule.');
        return;
      }

      setSuccessMessage(
        payload.message ||
          (editingRuleId
            ? 'Pricing rule updated successfully.'
            : 'New hourly pricing rule added successfully.')
      );
      setEditingRuleId(null);

      const refreshed = await Promise.resolve(onPricingChanged()).catch(
        () => null
      );
      if (!refreshed) {
        setWarningMessage(
          'Pricing rule saved, but refreshing the dashboard list failed. Reload to verify latest rules.'
        );
      }
    } catch {
      setFormError('Network error while saving pricing rule.');
    } finally {
      setIsSubmitting(false);
    }
  };

  const handleDeleteRule = async (ruleId: string) => {
    if (deletingId) return;

    setDeletingId(ruleId);
    setConfirmDeleteId(null);
    setFormError('');
    setSuccessMessage('');
    setWarningMessage('');

    try {
      const response = await fetch(
        `/api/admin/pricing/${encodeURIComponent(ruleId)}`,
        {
          method: 'DELETE',
        }
      );

      const payload = (await response.json().catch(() => ({}))) as {
        message?: string;
        error?: string;
      };

      if (!response.ok) {
        setFormError(payload.error || 'Unable to delete pricing rule.');
        return;
      }

      if (editingRuleId === ruleId) {
        handleCancelEdit();
      }
      setSuccessMessage(payload.message || 'Pricing rule deleted successfully.');

      const refreshed = await Promise.resolve(onPricingChanged()).catch(
        () => null
      );
      if (!refreshed) {
        setWarningMessage(
          'Pricing rule deleted, but refreshing the dashboard list failed. Reload to verify.'
        );
      }
    } catch {
      setFormError('Network error while deleting pricing rule.');
    } finally {
      setDeletingId(null);
    }
  };

  return (
    <div className="space-y-8">
      {/* Intro Header */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4 pb-4 border-b border-slate-800">
        <div>
          <span className="text-xs font-bold text-emerald-400 uppercase tracking-widest flex items-center gap-1.5">
            <Sparkles className="w-3.5 h-3.5" />
            Live Hourly Pricing Engine
          </span>
          <h2 className="text-xl sm:text-2xl font-black text-white mt-1">
            Flexible Hourly Pricing Engine
          </h2>
          <p className="text-xs text-slate-400 mt-1 max-w-2xl">
            Configure weekday, weekend, or all-day time-window rates in LKR per facility. Both customer and walk-in booking quotes calculate directly from these Supabase rules.
          </p>
        </div>

        <div className="p-3 rounded-2xl bg-slate-950 border border-slate-800 text-xs text-slate-400 flex items-center gap-2">
          <Info className="w-4 h-4 text-emerald-400 shrink-0" />
          <span>No global fixed rate. Each facility requires configured rules.</span>
        </div>
      </div>

      {facilitiesMissingRules.length > 0 && (
        <div className="p-3.5 rounded-2xl bg-amber-500/10 border border-amber-500/30 text-amber-300 text-xs flex items-start gap-2">
          <AlertCircle className="w-4 h-4 shrink-0 mt-0.5 text-amber-400" />
          <span>
            Active facility{facilitiesMissingRules.length > 1 ? 's' : ''} without pricing rules:{' '}
            <strong className="text-amber-200">
              {facilitiesMissingRules.map((f) => f.name).join(', ')}
            </strong>
            . Bookings for facilities without covering pricing rules will be blocked until a rule is added.
          </span>
        </div>
      )}

      {/* Pricing Rule Form (Add / Edit) */}
      <div className="bg-slate-950 border border-slate-800 rounded-3xl p-6 shadow-xl space-y-5">
        <div className="flex items-center justify-between">
          <h3 className="text-sm font-bold text-white uppercase tracking-wider flex items-center gap-2">
            <span>
              {editingRuleId ? 'Edit Pricing Rule' : 'Create New Pricing Rule'}
            </span>
            {editingRuleId && (
              <span className="text-[10px] bg-blue-500/20 text-blue-300 px-2 py-0.5 rounded">
                Editing mode
              </span>
            )}
          </h3>

          {editingRuleId && (
            <button
              type="button"
              onClick={handleCancelEdit}
              className="text-xs text-slate-400 hover:text-white"
            >
              Cancel Edit
            </button>
          )}
        </div>

        {formError && (
          <div className="p-3 rounded-xl bg-rose-500/10 border border-rose-500/30 text-rose-400 text-xs flex items-center gap-2">
            <AlertCircle className="w-4 h-4 shrink-0" />
            <span>{formError}</span>
          </div>
        )}

        {successMessage && (
          <div className="p-3 rounded-xl bg-emerald-500/10 border border-emerald-500/30 text-emerald-400 text-xs flex items-center gap-2">
            <Check className="w-4 h-4 shrink-0" />
            <span>{successMessage}</span>
          </div>
        )}

        {warningMessage && (
          <div className="p-3 rounded-xl bg-amber-500/10 border border-amber-500/30 text-amber-300 text-xs flex items-center gap-2">
            <AlertCircle className="w-4 h-4 shrink-0" />
            <span>{warningMessage}</span>
          </div>
        )}

        {facilities.length === 0 ? (
          <div className="p-4 rounded-2xl bg-slate-900 border border-slate-800 text-xs text-slate-400">
            Add at least one facility in the Facilities tab before creating pricing rules.
          </div>
        ) : (
          <form
            onSubmit={handleSaveRule}
            className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-4 items-end"
          >
            {/* Facility */}
            <div>
              <label className="block text-xs font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                Target Facility
              </label>
              <select
                value={selectedFacilityId}
                onChange={(e) => setSelectedFacilityId(e.target.value)}
                className="w-full bg-slate-900 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
              >
                {facilities.map((fac) => (
                  <option key={fac.id} value={fac.id}>
                    {fac.name} ({fac.sports.join(', ')})
                    {!fac.isActive ? ' [Inactive]' : ''}
                  </option>
                ))}
              </select>
            </div>

            {/* Day Type */}
            <div>
              <label className="block text-xs font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                Day Schedule
              </label>
              <select
                value={dayType}
                onChange={(e) => setDayType(e.target.value as DayType)}
                className="w-full bg-slate-900 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500"
              >
                <option value="all">All Days (Mon–Sun)</option>
                <option value="weekday">Weekdays (Mon–Fri)</option>
                <option value="weekend">Weekends (Sat–Sun)</option>
              </select>
            </div>

            {/* Start Time */}
            <div>
              <label className="block text-xs font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                Start Time
              </label>
              <select
                value={startTime}
                onChange={(e) => setStartTime(e.target.value)}
                className="w-full bg-slate-900 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500 font-mono"
              >
                {TIME_OPTIONS.slice(0, -1).map((t) => (
                  <option key={t} value={t}>
                    {t}
                  </option>
                ))}
              </select>
            </div>

            {/* End Time */}
            <div>
              <label className="block text-xs font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                End Time
              </label>
              <select
                value={endTime}
                onChange={(e) => setEndTime(e.target.value)}
                className="w-full bg-slate-900 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white focus:outline-none focus:border-emerald-500 font-mono"
              >
                {TIME_OPTIONS.slice(1).map((t) => (
                  <option key={t} value={t}>
                    {t === '00:00' ? '00:00 (Midnight)' : t}
                  </option>
                ))}
              </select>
            </div>

            {/* Price (LKR) */}
            <div>
              <label className="block text-xs font-bold uppercase tracking-wider text-slate-400 mb-1.5">
                Price / Hr (LKR)
              </label>
              <input
                type="number"
                step={100}
                min={500}
                max={100000}
                value={pricePerHour}
                onChange={(e) => setPricePerHour(Number(e.target.value))}
                className="w-full bg-slate-900 border border-slate-800 rounded-xl px-3 py-2.5 text-xs text-white font-mono font-bold focus:outline-none focus:border-emerald-500"
              />
            </div>

            {/* Submit Button */}
            <div className="lg:col-span-5 flex justify-end gap-2 pt-2">
              {editingRuleId && (
                <button
                  type="button"
                  disabled={isSubmitting}
                  onClick={handleCancelEdit}
                  className="px-4 py-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-300 text-xs font-semibold transition-colors disabled:opacity-40"
                >
                  Cancel
                </button>
              )}

              <button
                type="submit"
                disabled={isSubmitting}
                className="px-6 py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold text-xs shadow-md shadow-emerald-500/20 transition-all flex items-center gap-1.5 disabled:opacity-40 cursor-pointer"
              >
                {isSubmitting ? (
                  <Loader2 className="w-4 h-4 animate-spin" />
                ) : (
                  <Plus className="w-4 h-4" />
                )}
                <span>
                  {isSubmitting
                    ? 'Saving...'
                    : editingRuleId
                    ? 'Update Pricing Rule'
                    : 'Save Pricing Rule'}
                </span>
              </button>
            </div>
          </form>
        )}
      </div>

      {/* Rules Schedule Table */}
      <div className="bg-slate-900 border border-slate-800 rounded-3xl overflow-hidden shadow-xl">
        <div className="px-6 py-4 bg-slate-950/80 border-b border-slate-800 flex items-center justify-between">
          <h3 className="text-sm font-bold text-white uppercase tracking-wider">
            Configured Pricing Rules ({pricingRules.length})
          </h3>
          <span className="text-xs text-slate-400">
            Evaluated by Supabase `calculate_booking_price`
          </span>
        </div>

        <div className="overflow-x-auto">
          <table className="w-full text-left text-xs text-slate-300">
            <thead className="bg-slate-950 text-slate-400 uppercase text-[10px] tracking-wider border-b border-slate-800">
              <tr>
                <th className="py-3 px-4">Facility</th>
                <th className="py-3 px-4">Day Type</th>
                <th className="py-3 px-4">Time Window</th>
                <th className="py-3 px-4">Price / Hour</th>
                <th className="py-3 px-4 text-right">Actions</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-slate-800/80">
              {pricingRules.length === 0 ? (
                <tr>
                  <td
                    colSpan={5}
                    className="py-10 px-4 text-center text-xs text-slate-400"
                  >
                    No pricing rules configured for this venue yet. Create a rule above to enable price calculation.
                  </td>
                </tr>
              ) : (
                pricingRules.map((rule) => {
                  const fac = facilityMap.get(rule.facilityId);
                  const isDeleting = deletingId === rule.id;
                  const showDeleteConfirm = confirmDeleteId === rule.id;

                  return (
                    <tr key={rule.id} className="hover:bg-slate-950/40">
                      <td className="py-3.5 px-4 font-bold text-white">
                        <div>{fac?.name || 'Unknown Facility'}</div>
                        {fac && (
                          <div className="text-[10px] font-normal text-slate-400">
                            {fac.sports.join(', ')}
                            {!fac.isActive ? ' • Facility Inactive' : ''}
                          </div>
                        )}
                      </td>
                      <td className="py-3.5 px-4 capitalize">
                        <span
                          className={`px-2 py-0.5 rounded text-[11px] font-semibold ${
                            rule.dayType === 'weekday'
                              ? 'bg-blue-950 text-blue-300 border border-blue-800/40'
                              : rule.dayType === 'weekend'
                              ? 'bg-purple-950 text-purple-300 border border-purple-800/40'
                              : 'bg-slate-800 text-slate-300'
                          }`}
                        >
                          {rule.dayType === 'all' ? 'All Days' : rule.dayType}
                        </span>
                      </td>
                      <td className="py-3.5 px-4 font-mono font-medium text-slate-200">
                        {rule.startTime} –{' '}
                        {rule.endTime === '00:00'
                          ? '00:00 (Midnight)'
                          : rule.endTime}
                      </td>
                      <td className="py-3.5 px-4">
                        <span className="text-sm font-black text-emerald-400 font-mono">
                          LKR {rule.pricePerHour.toLocaleString()}
                        </span>
                      </td>
                      <td className="py-3.5 px-4 text-right">
                        {showDeleteConfirm ? (
                          <div className="inline-flex items-center gap-1.5">
                            <button
                              type="button"
                              disabled={isDeleting}
                              onClick={() => void handleDeleteRule(rule.id)}
                              className="px-2.5 py-1 rounded-lg bg-rose-600 hover:bg-rose-500 text-white text-[11px] font-bold disabled:opacity-40"
                            >
                              {isDeleting ? 'Deleting...' : 'Confirm'}
                            </button>
                            <button
                              type="button"
                              disabled={isDeleting}
                              onClick={() => setConfirmDeleteId(null)}
                              className="px-2 py-1 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-300 text-[11px]"
                            >
                              Back
                            </button>
                          </div>
                        ) : (
                          <div className="flex items-center justify-end gap-1.5">
                            <button
                              type="button"
                              disabled={Boolean(deletingId)}
                              onClick={() => handleStartEdit(rule)}
                              className="p-1.5 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-300 hover:text-white transition-colors disabled:opacity-40 cursor-pointer"
                              title="Edit Rule"
                            >
                              <Edit3 className="w-3.5 h-3.5" />
                            </button>
                            <button
                              type="button"
                              disabled={Boolean(deletingId)}
                              onClick={() => setConfirmDeleteId(rule.id)}
                              className="p-1.5 rounded-lg bg-slate-800 hover:bg-rose-900/60 text-slate-400 hover:text-rose-400 transition-colors disabled:opacity-40 cursor-pointer"
                              title="Delete Rule"
                            >
                              <Trash2 className="w-3.5 h-3.5" />
                            </button>
                          </div>
                        )}
                      </td>
                    </tr>
                  );
                })
              )}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
}
