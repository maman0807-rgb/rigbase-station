-- ============================================================
-- fase49 — WO dari Microsoft Planner (lewat Gmail robot eramhoist.wo)
--
-- Alur: Planner kirim email "… assigned you a task" ke Outlook kantor
--       → aturan Outlook forward ke Gmail robot
--       → Google Apps Script (apps_script/planner_wo_gmail.gs) baca judul task
--         "BUCKET_Jenis Equipment_Lokasi_ No.WO"
--       → panggil fungsi planner_wo_masuk() di bawah (pakai token rahasia).
--
-- Email pengingat "You have upcoming tasks due" TIDAK dipakai (keputusan Maman 2026-12-10).
-- Tabel work_orders TIDAK disentuh (itu milik aplikasi Logbook).
-- Hanya membuat tabel & fungsi baru. Aman dijalankan ulang.
-- ============================================================

-- 1. Tabel WO Planner
CREATE TABLE IF NOT EXISTS planner_wo (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  nomor_wo         text NOT NULL UNIQUE CHECK (nomor_wo ~ '^[0-9]{6,15}$'),
  judul_task       text NOT NULL,
  bucket           text,
  jenis_equipment  text,
  lokasi           text,
  penugas          text,
  tgl_email        timestamptz,
  gmail_msg_id     text,
  -- dilengkapi manual di eRAMHoist (tidak ada di email):
  uraian           text,
  equipment_id     uuid REFERENCES equipment(id) ON DELETE SET NULL,
  status           text NOT NULL DEFAULT 'perlu_dilengkapi'
                   CHECK (status IN ('perlu_dilengkapi', 'lengkap', 'selesai', 'batal')),
  catatan          text,
  updated_by       uuid,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_planner_wo_status ON planner_wo (status, tgl_email DESC);

ALTER TABLE planner_wo ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS planner_wo_read ON planner_wo;
CREATE POLICY planner_wo_read ON planner_wo FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS planner_wo_update ON planner_wo;
CREATE POLICY planner_wo_update ON planner_wo FOR UPDATE TO authenticated USING (is_sr_mekanik_or_above()) WITH CHECK (is_sr_mekanik_or_above());
DROP POLICY IF EXISTS planner_wo_delete ON planner_wo;
CREATE POLICY planner_wo_delete ON planner_wo FOR DELETE TO authenticated USING (is_admin());
-- Sengaja TIDAK ada policy INSERT: data baru hanya masuk lewat planner_wo_masuk().

DROP TRIGGER IF EXISTS trg_planner_wo_updated_at ON planner_wo;
CREATE TRIGGER trg_planner_wo_updated_at BEFORE UPDATE ON planner_wo
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- 2. Token rahasia untuk robot (1 baris). RLS aktif tanpa policy = tidak bisa dibaca dari aplikasi/anon.
CREATE TABLE IF NOT EXISTS planner_wo_config (
  id     integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  token  text NOT NULL
);
ALTER TABLE planner_wo_config ENABLE ROW LEVEL SECURITY;
INSERT INTO planner_wo_config (id, token)
VALUES (1, replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''))
ON CONFLICT (id) DO NOTHING;

-- 3. Fungsi penerima dari robot.
--    p_items = [{nomor_wo, judul_task, bucket, jenis_equipment, lokasi, penugas, tgl_email, gmail_msg_id}, ...]
--    No WO yang sudah ada → dilewati (tidak menimpa data yang sudah dilengkapi).
CREATE OR REPLACE FUNCTION planner_wo_masuk(p_token text, p_items jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_item  jsonb;
  v_masuk int := 0;
  v_ada   int := 0;
  v_no    text;
  v_baru  text[] := '{}';
BEGIN
  IF p_token IS NULL OR NOT EXISTS (SELECT 1 FROM planner_wo_config WHERE id = 1 AND token = p_token) THEN
    RAISE EXCEPTION 'token salah';
  END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) > 50 THEN
    RAISE EXCEPTION 'p_items harus array, maks 50';
  END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_no := trim(v_item->>'nomor_wo');
    IF v_no IS NULL OR v_no !~ '^[0-9]{6,15}$' THEN CONTINUE; END IF;

    INSERT INTO planner_wo (nomor_wo, judul_task, bucket, jenis_equipment, lokasi, penugas, tgl_email, gmail_msg_id)
    VALUES (
      v_no,
      left(coalesce(nullif(trim(v_item->>'judul_task'), ''), v_no), 300),
      left(nullif(trim(v_item->>'bucket'), ''), 100),
      left(nullif(trim(v_item->>'jenis_equipment'), ''), 100),
      left(nullif(trim(v_item->>'lokasi'), ''), 100),
      left(nullif(trim(v_item->>'penugas'), ''), 100),
      nullif(v_item->>'tgl_email', '')::timestamptz,
      left(nullif(v_item->>'gmail_msg_id', ''), 100)
    )
    ON CONFLICT (nomor_wo) DO NOTHING;

    IF FOUND THEN v_masuk := v_masuk + 1; v_baru := v_baru || v_no;
    ELSE v_ada := v_ada + 1; END IF;
  END LOOP;

  RETURN jsonb_build_object('masuk', v_masuk, 'sudah_ada', v_ada, 'wo_baru', to_jsonb(v_baru));
END $$;

REVOKE ALL ON FUNCTION planner_wo_masuk(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION planner_wo_masuk(text, jsonb) TO anon, authenticated;

-- 4. Ambil token untuk ditempel di Apps Script (Script Properties → PLANNER_TOKEN).
--    Jangan dibagikan ke siapa pun.
SELECT token AS planner_token FROM planner_wo_config WHERE id = 1;
