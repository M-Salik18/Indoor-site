BEGIN;

ALTER FUNCTION public.fn_cascade_facility_buffer_change() SECURITY DEFINER;
ALTER FUNCTION public.fn_handle_new_auth_user() SECURITY DEFINER;

INSERT INTO public.schema_migrations (version)
VALUES ('20261205_000005_courtly_trigger_security_definer_fix')
ON CONFLICT (version) DO NOTHING;

COMMIT;

