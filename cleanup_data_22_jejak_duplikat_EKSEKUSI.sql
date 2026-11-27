-- ============================================================
-- Cleanup #22 — Jejak cleanup data duplikat (cek lapangan, Excel Maman 27 Nov 2026)
-- Sheet "Temuan Duplikat" di Master_Unit_HHE_Pola_Maintenance_Tools_v4.xlsx
--
-- Perubahan data equipment SUDAH diterapkan 27 Nov 2026 (backup: backup_equipment_20261127).
-- File ini hanya:
--   1. Koreksi sisa: nama di downtime_events CT-BG8200CE ("BG 9200 CE" -> "BG 8200 CE")
--      dan ejaan brand accumulator "JIANGSY" -> "JIANGSU" (3 unit _NEW)
--   2. Catat ke activity_log 1 entri per equipment (7), format sama dengan form edit app:
--      details = {alasan, changes:{kolom:{from,to}}} — nilai dihitung otomatis dari backup vs sekarang.
--
-- TIDAK menyentuh: running_hours / last_pm_* / HM, start_at/end_at downtime (availability),
-- pemasangan, mutation_log. Trigger HM (trg_cascade_hm) hanya jalan kalau running_hours berubah;
-- trigger RCA downtime hanya jalan kalau failure_mode/category/start_at/equipment_id berubah.
--
-- Satu blok DO = satu transaksi (SQL Editor mengabaikan BEGIN/COMMIT).
-- Aman dijalankan ulang: kalau entri cleanup ini sudah ada, blok berhenti tanpa mengubah apa pun.
-- ============================================================

DO $$
DECLARE
  v_alasan text := 'Cleanup data duplikat: hasil cek lapangan (Excel Maman 27 Nov 2026)';
  v_n int;
BEGIN
  IF EXISTS (SELECT 1 FROM activity_log WHERE user_name = 'SQL cleanup (Maman)' AND details->>'alasan' = v_alasan) THEN
    RAISE NOTICE 'Cleanup #22 sudah pernah dijalankan — tidak ada yang diubah.';
    RETURN;
  END IF;

  -- 1a. Nama equipment di data downtime ikut tag baru (hanya kolom nama)
  UPDATE downtime_events
     SET equipment_name = 'Crane Truck Foco BG 8200 CE'
   WHERE id = '74a3a648-3689-4c3e-b2c0-5cee9b579280'
     AND equipment_name = 'Crane Truck Foco BG 9200 CE';

  -- 1b. Ejaan brand accumulator (usulan baris 1 Excel)
  UPDATE equipment
     SET brand = 'JIANGSU SAN YI PETROLEUM EQUIPMENT CO.,LTD'
   WHERE id IN ('7317a17f-0ac8-494d-9a0b-bb08772a1abb',   -- ACC-KB150A_NEW
                '69709490-5c28-49fb-a420-83c7ff0baad1',   -- ACC-KB150B_NEW
                '6184487e-e828-4b58-bdc9-cf5e779d14ac')   -- ACC-KB150C_NEW
     AND brand = 'JIANGSY SAN YI PETROLEUM EQUIPMENT CO.,LTD';

  -- 2. activity_log: selisih backup vs sekarang, per equipment
  INSERT INTO activity_log (user_id, user_email, user_name, action, entity_type, entity_id, entity_label, details, created_at)
  SELECT NULL, NULL, 'SQL cleanup (Maman)', 'updated', 'equipment', e.id::text, e.tag_number,
         jsonb_build_object('alasan', v_alasan, 'changes', d.changes)
         || CASE WHEN e.id = 'ce27b7aa-a4d8-4477-9b0b-bd1840652b2c' THEN
              jsonb_build_object('ikut_diubah', jsonb_build_object(
                'downtime_events', jsonb_build_object(
                  'id', '74a3a648-3689-4c3e-b2c0-5cee9b579280',
                  'equipment_tag',  jsonb_build_object('from', 'CT-BG9200CE', 'to', 'CT-BG8200CE'),
                  'equipment_name', jsonb_build_object('from', 'Crane Truck Foco BG 9200 CE', 'to', 'Crane Truck Foco BG 8200 CE'))))
            ELSE '{}'::jsonb END,
         now()
    FROM backup_equipment_20261127 b
    JOIN equipment e USING (id)
    CROSS JOIN LATERAL (
      SELECT jsonb_object_agg(k, jsonb_build_object('from', to_jsonb(b) -> k, 'to', to_jsonb(e) -> k)) AS changes
        FROM jsonb_object_keys(to_jsonb(e)) k
       WHERE (to_jsonb(b) -> k) IS DISTINCT FROM (to_jsonb(e) -> k)
         AND k NOT IN ('updated_at', 'updated_by')
    ) d
   WHERE d.changes IS NOT NULL;

  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 7 THEN
    RAISE EXCEPTION 'Diharapkan 7 entri activity_log, dapat % — dibatalkan, tidak ada yang berubah.', v_n;
  END IF;
  RAISE NOTICE 'Cleanup #22 selesai: % entri activity_log.', v_n;
END $$;

-- ============================================================
-- CEK (jalankan setelah blok di atas)
-- ============================================================
-- 7 entri tercatat
SELECT entity_label, jsonb_object_keys(details->'changes') AS kolom_berubah, created_at
  FROM activity_log
 WHERE user_name = 'SQL cleanup (Maman)' AND details->>'alasan' LIKE 'Cleanup data duplikat%'
 ORDER BY 1, 2;

-- Tidak ada sisa tag/nama lama
SELECT 'downtime_events tag' t, count(*) FROM downtime_events WHERE equipment_tag = 'CT-BG9200CE'
UNION ALL SELECT 'downtime_events nama', count(*) FROM downtime_events WHERE equipment_name ILIKE '%9200 CE%'
UNION ALL SELECT 'fmea_entries', count(*) FROM fmea_entries WHERE equipment_tag = 'CT-BG9200CE'
UNION ALL SELECT 'hm_photo_reports', count(*) FROM hm_photo_reports WHERE equipment_tag = 'CT-BG9200CE'
UNION ALL SELECT 'mobilization_equipment', count(*) FROM mobilization_equipment WHERE equipment_tag = 'CT-BG9200CE'
UNION ALL SELECT 'peka_reports', count(*) FROM peka_reports WHERE equipment_tag = 'CT-BG9200CE'
UNION ALL SELECT 'pemasangan', count(*) FROM pemasangan WHERE anak_tag = 'CT-BG9200CE';

-- HM tidak berubah dibanding backup (harus 0 baris)
SELECT e.tag_number, b.running_hours, e.running_hours
  FROM backup_equipment_20261127 b JOIN equipment e USING (id)
 WHERE b.running_hours IS DISTINCT FROM e.running_hours
    OR b.last_pm_hours IS DISTINCT FROM e.last_pm_hours
    OR b.last_pm_date  IS DISTINCT FROM e.last_pm_date;
