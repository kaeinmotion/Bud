-- Migration: delta sync support + marketplace publish flag
-- Apply via: supabase db push  OR  Supabase SQL editor

-- ── Delta sync column ─────────────────────────────────────────────────────────

ALTER TABLE public.buds
  ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now();

-- Back-fill existing rows so delta queries have a valid baseline.
UPDATE public.buds SET updated_at = created_at;

-- ── Marketplace visibility flag ───────────────────────────────────────────────

ALTER TABLE public.buds
  ADD COLUMN IF NOT EXISTS is_published bool NOT NULL DEFAULT true;

-- ── Auto-update trigger ───────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER buds_set_updated_at
  BEFORE UPDATE ON public.buds
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── Indexes ───────────────────────────────────────────────────────────────────

CREATE INDEX IF NOT EXISTS buds_updated_at_idx  ON public.buds (updated_at);
CREATE INDEX IF NOT EXISTS buds_published_idx   ON public.buds (is_published);

-- ── RLS policies ─────────────────────────────────────────────────────────────

-- Only published buds are visible to clients.
DROP POLICY IF EXISTS "buds_public_read" ON public.buds;
CREATE POLICY "buds_public_read"
  ON public.buds FOR SELECT
  USING (is_published = true);

-- Allow anon clients to insert (community marketplace).
DROP POLICY IF EXISTS "buds_anon_insert" ON public.buds;
CREATE POLICY "buds_anon_insert"
  ON public.buds FOR INSERT
  WITH CHECK (true);
