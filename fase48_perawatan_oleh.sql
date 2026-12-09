-- ============================================================
-- fase48 — "Perawatan oleh": RAM / USER
--
-- Semua equipment milik Pertamina, tapi sebagian unit di rig dirawat oleh User (operasi), bukan RAM.
-- Unit USER: tidak masuk jadwal/alert/Realisasi PM RAM, breakdown tidak perlu dicatat, tetap tampil di
-- rig & daftar equipment (label 👷 Dirawat User), tetap bisa dipilih di Laporan Harian.
-- PLO & sertifikat TETAP dipantau RAM. (Keputusan Maman 2026-12-09)
--
-- Yang ditandai USER (62 unit, semua basis PLO): PORT-CREW, PORT-FOREMAN, PORT-OFFICE, BOPA, BOPDR,
-- BOPR, LE, MT, PW, SC, SS, BLW, EC, BPM — masing-masing per rig.
--
-- TIDAK mengubah data lain (status, HM, PM, PLO, tag). Aman dijalankan ulang.
-- ============================================================

ALTER TABLE equipment ADD COLUMN IF NOT EXISTS perawatan_oleh text NOT NULL DEFAULT 'RAM';
ALTER TABLE equipment DROP CONSTRAINT IF EXISTS equipment_perawatan_oleh_check;
ALTER TABLE equipment ADD CONSTRAINT equipment_perawatan_oleh_check CHECK (perawatan_oleh IN ('RAM', 'USER'));
COMMENT ON COLUMN equipment.perawatan_oleh IS 'RAM = dirawat tim RAM; USER = dirawat User (tidak masuk jadwal/alert/Realisasi PM RAM; PLO & sertifikat tetap dipantau RAM)';

DO $$
DECLARE v_n int;
BEGIN
  WITH t AS (
    UPDATE equipment SET perawatan_oleh = 'USER'
     WHERE upper(tag_number) ~ '^(PORT-CREW|PORT-FOREMAN|PORT-OFFICE|BOPA|BOPDR|BOPR|LE|MT|PW|SC|SS|BLW|EC|BPM)([-_ .0-9]|$)'
       AND perawatan_oleh <> 'USER'
    RETURNING id, tag_number
  ), log AS (
    INSERT INTO activity_log (user_name, action, entity_type, entity_id, entity_label, details)
    SELECT 'SQL cleanup (Maman)', 'updated', 'equipment', id::text, tag_number,
           jsonb_build_object('alasan', 'fase48: unit dirawat User, bukan RAM (Maman 2026-12-09)',
                              'changes', jsonb_build_object('perawatan_oleh', jsonb_build_object('from', 'RAM', 'to', 'USER')))
      FROM t
    RETURNING 1
  )
  SELECT count(*) INTO v_n FROM log;
  RAISE NOTICE 'fase48: % unit ditandai Dirawat User', v_n;
END $$;

-- CEK: harus 62 unit USER, semuanya PLO
SELECT perawatan_oleh, count(*) AS jumlah, count(*) FILTER (WHERE pm_type = 'plo') AS basis_plo
  FROM equipment GROUP BY 1 ORDER BY 1;
