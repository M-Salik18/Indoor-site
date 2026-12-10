-- Courtly Batch 9B concurrency QA: final assertions and restricted cleanup.
-- SQL Editor compatible. Run only after the concurrency guide's final-state
-- verification has passed. Never deletes Auth users or profiles.

BEGIN;
SET LOCAL statement_timeout = '40s';
SET LOCAL lock_timeout = '20s';

CREATE TEMP TABLE qa_cleanup_targets ON COMMIT DROP AS
SELECT id, slug, name
FROM public.venues
WHERE slug IN (
  'qa-concurrency-venue-20261210-a',
  'qa-concurrency-slug-20261210-a',
  'qa-concurrency-slug-20261210-b'
);
ALTER TABLE qa_cleanup_targets ADD PRIMARY KEY (id);

CREATE TEMP TABLE qa_cleanup_facilities ON COMMIT DROP AS
SELECT f.* FROM public.facilities f WHERE false;
CREATE TEMP TABLE qa_cleanup_pricing_rules ON COMMIT DROP AS
SELECT p.* FROM public.pricing_rules p WHERE false;
CREATE TEMP TABLE qa_cleanup_series ON COMMIT DROP AS
SELECT p.* FROM public.permanent_bookings p WHERE false;
CREATE TEMP TABLE qa_cleanup_releases ON COMMIT DROP AS
SELECT r.* FROM public.permanent_booking_releases r WHERE false;
CREATE TEMP TABLE qa_cleanup_bookings ON COMMIT DROP AS
SELECT b.* FROM public.bookings b WHERE false;
CREATE TEMP TABLE qa_cleanup_payments ON COMMIT DROP AS
SELECT p.* FROM public.booking_payments p WHERE false;
CREATE TEMP TABLE qa_cleanup_pause_rows ON COMMIT DROP AS
SELECT p.* FROM public.permanent_booking_pause_cancellations p WHERE false;
CREATE TEMP TABLE qa_cleanup_audits ON COMMIT DROP AS
SELECT a.* FROM public.audit_logs a WHERE false;

DO $qa$
DECLARE
  v_lifecycle UUID;
  v_facility UUID;
  v_active_series UUID;
  v_paused_series UUID;
  v_release_date DATE;
BEGIN
  -- Exact identity checks for all three venues.
  ASSERT (SELECT count(*) FROM qa_cleanup_targets) = 3,
    'Expected exactly three dedicated QA venues';
  ASSERT (SELECT count(*) FROM qa_cleanup_targets
          WHERE slug = 'qa-concurrency-venue-20261210-a'
            AND name = 'Courtly QA Concurrency Venue') = 1,
    'Lifecycle venue identity mismatch';
  ASSERT (SELECT count(*) FROM qa_cleanup_targets
          WHERE slug = 'qa-concurrency-slug-20261210-a'
            AND name = 'QA duplicate slug A') = 1,
    'Duplicate-slug A identity mismatch';
  ASSERT (SELECT count(*) FROM qa_cleanup_targets
          WHERE slug = 'qa-concurrency-slug-20261210-b'
            AND name = 'QA reverse duplicate winner') = 1,
    'Duplicate-slug B identity mismatch';

  SELECT id INTO v_lifecycle FROM qa_cleanup_targets
  WHERE slug = 'qa-concurrency-venue-20261210-a';
  ASSERT v_lifecycle IS NOT NULL, 'Lifecycle venue is missing';
  ASSERT (SELECT is_active FROM public.venues WHERE id = v_lifecycle) = false,
    'Lifecycle venue must be inactive before cleanup';

  -- Duplicate-slug fixtures must have no business dependents of any kind.
  ASSERT NOT EXISTS (SELECT 1 FROM public.facilities f WHERE f.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has facilities';
  ASSERT NOT EXISTS (SELECT 1 FROM public.pricing_rules p WHERE p.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has pricing rules';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_bookings p WHERE p.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has recurring series';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_releases r WHERE r.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has release records';
  ASSERT NOT EXISTS (SELECT 1 FROM public.bookings b WHERE b.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has bookings';
  ASSERT NOT EXISTS (SELECT 1 FROM public.booking_payments p WHERE p.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has booking payments';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_pause_cancellations p WHERE p.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has pause tracking rows';
  ASSERT NOT EXISTS (SELECT 1 FROM public.venue_subscriptions s WHERE s.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has a subscription';
  ASSERT NOT EXISTS (SELECT 1 FROM public.subscription_payments p WHERE p.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has subscription payments';
  ASSERT NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.venue_id IN (
    SELECT id FROM qa_cleanup_targets WHERE slug LIKE 'qa-concurrency-slug-%')),
    'Duplicate-slug venue has an assigned profile';

  SELECT f.id INTO v_facility
  FROM public.facilities f
  WHERE f.venue_id = v_lifecycle
    AND f.name = 'Concurrency QA Futsal Court'
    AND f.sports = ARRAY['Futsal']::TEXT[]
    AND f.slot_duration_minutes = 60
    AND f.buffer_minutes = 0;
  ASSERT v_facility IS NOT NULL, 'Lifecycle facility identity/configuration mismatch';
  ASSERT (SELECT count(*) FROM public.facilities WHERE venue_id = v_lifecycle) = 1,
    'Unexpected lifecycle facility would be deleted';
  ASSERT (SELECT count(*) FROM public.pricing_rules
          WHERE venue_id = v_lifecycle AND facility_id = v_facility) = 2,
    'Expected weekday/weekend pricing fixture is missing or unexpected';
  ASSERT NOT EXISTS (SELECT 1 FROM public.pricing_rules p
                     WHERE p.venue_id = v_lifecycle AND p.facility_id <> v_facility),
    'Pricing rule references an unexpected lifecycle facility';

  SELECT id INTO v_active_series
  FROM public.permanent_bookings
  WHERE venue_id = v_lifecycle AND facility_id = v_facility
    AND notes = 'Concurrency QA active fixture' AND status = 'active';
  SELECT id INTO v_paused_series
  FROM public.permanent_bookings
  WHERE venue_id = v_lifecycle AND facility_id = v_facility
    AND notes = 'Concurrency QA paused fixture' AND status = 'paused';
  ASSERT v_active_series IS NOT NULL, 'Active series fixture mismatch';
  ASSERT v_paused_series IS NOT NULL, 'Paused series fixture mismatch';
  ASSERT (SELECT count(*) FROM public.permanent_bookings WHERE venue_id = v_lifecycle) = 2,
    'Lifecycle venue must have exactly two expected series';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_bookings p
                     WHERE p.venue_id = v_lifecycle
                       AND p.notes NOT IN ('Concurrency QA active fixture','Concurrency QA paused fixture')),
    'Unexpected lifecycle series would be deleted';

  SELECT b.booking_date INTO v_release_date
  FROM public.bookings b
  WHERE b.venue_id = v_lifecycle
    AND b.permanent_booking_id = v_active_series
    AND b.status = 'released'
  ORDER BY b.booking_date
  LIMIT 1;
  ASSERT v_release_date IS NOT NULL, 'Released booking fixture is missing';
  ASSERT (SELECT count(*) FROM public.bookings
          WHERE venue_id = v_lifecycle AND status = 'released') = 1,
    'Lifecycle venue must have exactly one released booking';
  ASSERT (SELECT count(*) FROM public.permanent_booking_releases
          WHERE venue_id = v_lifecycle) = 1,
    'Lifecycle venue must have exactly one release record';
  ASSERT EXISTS (SELECT 1 FROM public.permanent_booking_releases r
                 WHERE r.venue_id = v_lifecycle
                   AND r.permanent_booking_id = v_active_series
                   AND r.release_date = v_release_date),
    'Release record does not match the released booking';
  ASSERT NOT EXISTS (SELECT 1 FROM public.bookings b
                     WHERE b.venue_id = v_lifecycle
                       AND (b.permanent_booking_id IS NULL
                            OR b.facility_id <> v_facility
                            OR b.status NOT IN ('confirmed','cancelled','released'))),
    'Unexpected lifecycle booking would be deleted';
  ASSERT NOT EXISTS (SELECT 1 FROM public.booking_payments p
                     WHERE p.venue_id = v_lifecycle),
    'Lifecycle venue must have no booking payments';
  ASSERT NOT EXISTS (SELECT 1 FROM public.venue_subscriptions s
                     WHERE s.venue_id = v_lifecycle),
    'Lifecycle venue has an unexpected subscription';
  ASSERT NOT EXISTS (SELECT 1 FROM public.subscription_payments p
                     WHERE p.venue_id = v_lifecycle),
    'Lifecycle venue has an unexpected subscription payment';
  ASSERT NOT EXISTS (SELECT 1 FROM public.profiles p
                     WHERE p.venue_id = v_lifecycle),
    'Lifecycle venue has an unexpected assigned profile';
END
$qa$;

-- Capture exact UUID sets before any deletion. All later predicates use these
-- captured sets, never a broad venue cascade.
INSERT INTO qa_cleanup_facilities
SELECT f.* FROM public.facilities f
WHERE f.venue_id IN (SELECT id FROM qa_cleanup_targets);
INSERT INTO qa_cleanup_pricing_rules
SELECT p.* FROM public.pricing_rules p
WHERE p.venue_id IN (SELECT id FROM qa_cleanup_targets);
INSERT INTO qa_cleanup_series
SELECT p.* FROM public.permanent_bookings p
WHERE p.venue_id IN (SELECT id FROM qa_cleanup_targets);
INSERT INTO qa_cleanup_releases
SELECT r.* FROM public.permanent_booking_releases r
WHERE r.venue_id IN (SELECT id FROM qa_cleanup_targets);
INSERT INTO qa_cleanup_bookings
SELECT b.* FROM public.bookings b
WHERE b.venue_id IN (SELECT id FROM qa_cleanup_targets);
INSERT INTO qa_cleanup_payments
SELECT p.* FROM public.booking_payments p
WHERE p.venue_id IN (SELECT id FROM qa_cleanup_targets);
INSERT INTO qa_cleanup_pause_rows
SELECT p.* FROM public.permanent_booking_pause_cancellations p
WHERE p.venue_id IN (SELECT id FROM qa_cleanup_targets);
INSERT INTO qa_cleanup_audits
SELECT a.* FROM public.audit_logs a
WHERE a.venue_id IN (SELECT id FROM qa_cleanup_targets)
   OR a.target_id IN (
     SELECT id FROM qa_cleanup_targets
     UNION ALL SELECT id FROM qa_cleanup_facilities
     UNION ALL SELECT id FROM qa_cleanup_series
     UNION ALL SELECT id FROM qa_cleanup_releases
     UNION ALL SELECT id FROM qa_cleanup_bookings
   );

-- Confirm every direct-dependent row is represented in the captured sets.
DO $qa$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM public.facilities f
                     WHERE f.venue_id IN (SELECT id FROM qa_cleanup_targets)
                       AND NOT EXISTS (SELECT 1 FROM qa_cleanup_facilities q WHERE q.id = f.id)),
    'Facility capture is incomplete';
  ASSERT NOT EXISTS (SELECT 1 FROM public.pricing_rules p
                     WHERE p.venue_id IN (SELECT id FROM qa_cleanup_targets)
                       AND NOT EXISTS (SELECT 1 FROM qa_cleanup_pricing_rules q WHERE q.id = p.id)),
    'Pricing capture is incomplete';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_bookings p
                     WHERE p.venue_id IN (SELECT id FROM qa_cleanup_targets)
                       AND NOT EXISTS (SELECT 1 FROM qa_cleanup_series q WHERE q.id = p.id)),
    'Series capture is incomplete';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_releases r
                     WHERE r.venue_id IN (SELECT id FROM qa_cleanup_targets)
                       AND NOT EXISTS (SELECT 1 FROM qa_cleanup_releases q WHERE q.id = r.id)),
    'Release capture is incomplete';
  ASSERT NOT EXISTS (SELECT 1 FROM public.bookings b
                     WHERE b.venue_id IN (SELECT id FROM qa_cleanup_targets)
                       AND NOT EXISTS (SELECT 1 FROM qa_cleanup_bookings q WHERE q.id = b.id)),
    'Booking capture is incomplete';
  ASSERT NOT EXISTS (SELECT 1 FROM public.booking_payments p
                     WHERE p.venue_id IN (SELECT id FROM qa_cleanup_targets)
                       AND NOT EXISTS (SELECT 1 FROM qa_cleanup_payments q WHERE q.id = p.id)),
    'Payment capture is incomplete';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_pause_cancellations p
                     WHERE p.venue_id IN (SELECT id FROM qa_cleanup_targets)
                       AND NOT EXISTS (SELECT 1 FROM qa_cleanup_pause_rows q WHERE q.booking_id = p.booking_id)),
    'Pause-row capture is incomplete';
END
$qa$;

-- Actual schema guards for the columns and FK relationships used above.
DO $qa$
BEGIN
  ASSERT (SELECT count(*) FROM information_schema.columns
          WHERE table_schema='public' AND table_name='venues'
            AND column_name IN ('id','slug','name','is_active')) = 4,
    'venues schema mismatch';
  ASSERT (SELECT count(*) FROM information_schema.columns
          WHERE table_schema='public' AND table_name='facilities'
            AND column_name IN ('id','venue_id','name','sports','slot_duration_minutes','buffer_minutes')) = 6,
    'facilities schema mismatch';
  ASSERT (SELECT count(*) FROM information_schema.columns
          WHERE table_schema='public' AND table_name='bookings'
            AND column_name IN ('id','venue_id','facility_id','permanent_booking_id','status')) = 5,
    'bookings schema mismatch';
  ASSERT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='fk_pricing_facility_venue' AND contype='f'),
    'pricing FK missing';
  ASSERT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='fk_permanent_facility_venue' AND contype='f'),
    'series FK missing';
  ASSERT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='fk_booking_facility_venue' AND contype='f'),
    'booking FK missing';
  ASSERT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='fk_booking_payment_booking' AND contype='f'),
    'payment FK missing';
  ASSERT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.permanent_booking_releases'::regclass
      AND confrelid = 'public.permanent_bookings'::regclass
      AND contype = 'f'
  ), 'release-to-series FK missing';
  ASSERT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.permanent_booking_pause_cancellations'::regclass
      AND confrelid = 'public.bookings'::regclass
      AND contype = 'f'
  ), 'pause-to-booking FK missing';
END
$qa$;

-- Delete only captured UUIDs, in actual FK order.
DELETE FROM public.booking_payments p
WHERE p.id IN (SELECT id FROM qa_cleanup_payments);
DELETE FROM public.permanent_booking_pause_cancellations p
WHERE p.booking_id IN (SELECT booking_id FROM qa_cleanup_pause_rows);
DELETE FROM public.permanent_booking_releases r
WHERE r.id IN (SELECT id FROM qa_cleanup_releases);
DELETE FROM public.bookings b
WHERE b.id IN (SELECT id FROM qa_cleanup_bookings);
DELETE FROM public.permanent_bookings p
WHERE p.id IN (SELECT id FROM qa_cleanup_series);
DELETE FROM public.pricing_rules p
WHERE p.id IN (SELECT id FROM qa_cleanup_pricing_rules);
DELETE FROM public.facilities f
WHERE f.id IN (SELECT id FROM qa_cleanup_facilities);
DELETE FROM public.audit_logs a
WHERE a.id IN (SELECT id FROM qa_cleanup_audits);
DELETE FROM public.venues v
WHERE v.id IN (SELECT id FROM qa_cleanup_targets);

-- Post-cleanup verification while captured UUIDs and the transaction are still
-- available. Any failure aborts the transaction before COMMIT.
DO $qa$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM public.venues v
                     WHERE v.id IN (SELECT id FROM qa_cleanup_targets)),
    'Captured QA venues remain';
  ASSERT NOT EXISTS (SELECT 1 FROM public.facilities f
                     WHERE f.id IN (SELECT id FROM qa_cleanup_facilities)),
    'Captured QA facilities remain';
  ASSERT NOT EXISTS (SELECT 1 FROM public.pricing_rules p
                     WHERE p.id IN (SELECT id FROM qa_cleanup_pricing_rules)),
    'Captured QA pricing rules remain';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_bookings p
                     WHERE p.id IN (SELECT id FROM qa_cleanup_series)),
    'Captured QA series remain';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_releases r
                     WHERE r.id IN (SELECT id FROM qa_cleanup_releases)),
    'Captured QA releases remain';
  ASSERT NOT EXISTS (SELECT 1 FROM public.bookings b
                     WHERE b.id IN (SELECT id FROM qa_cleanup_bookings)),
    'Captured QA bookings remain';
  ASSERT NOT EXISTS (SELECT 1 FROM public.booking_payments p
                     WHERE p.id IN (SELECT id FROM qa_cleanup_payments)),
    'Captured QA payments remain';
  ASSERT NOT EXISTS (SELECT 1 FROM public.permanent_booking_pause_cancellations p
                     WHERE p.booking_id IN (SELECT booking_id FROM qa_cleanup_pause_rows)),
    'Captured QA pause rows remain';
  ASSERT NOT EXISTS (SELECT 1 FROM public.audit_logs a
                     WHERE a.id IN (SELECT id FROM qa_cleanup_audits)),
    'Captured QA audit rows remain';
END
$qa$;

COMMIT;

-- Post-commit read-only confirmation. The captured-UUID assertions above are
-- the authoritative dependent-record check; this confirms the exact slugs are
-- also absent after commit.
SELECT 'venues' AS table_name, count(*) AS remaining
FROM public.venues
WHERE slug IN ('qa-concurrency-venue-20261210-a','qa-concurrency-slug-20261210-a','qa-concurrency-slug-20261210-b')
;
