-- ============================================================
-- Cleanup #23 — EKSEKUSI: catat PM dari Laporan Harian yang belum pernah dicatat sebagai PM Selesai
-- Jalankan PREVIEW dulu (cleanup_data_23_pm_dari_laporan_PREVIEW.sql). Aturannya sama persis.
--
-- Yang dilakukan (meniru tombol PM Selesai):
--   1. Riwayat PM → downtime_events category 'pm' (notes "<level> <HM> HM selesai. (dari Laporan Harian …)"
--      atau "PM waktu (tiap N hari) selesai. …" — format sama, dibaca Riwayat & Realisasi PM)
--   2. Hanya untuk aksi "CATAT + UPDATE PM TERAKHIR": last_pm_date (+ last_pm_hours utk HM/KM) dan
--      pm_cycle_count + 1. running_hours TIDAK diubah.
--   3. activity_log per equipment (alasan "Cleanup data #23").
-- TIDAK: unit PLO/tanpa jadwal, Cat C7.1, DW-H35KD (sudah PM waktu 14 Nov).
-- HM kosong di laporan (ACC-H35KD, ENGINE-MP-KB150B) → dipakai HM sistem sekarang. Kalau tahu angka
-- sebenarnya, ubah di bagian v_hm_koreksi di bawah SEBELUM menjalankan.
--
-- Satu blok DO = satu transaksi. Aman dijalankan ulang (yang sudah tercatat ±3 hari otomatis dilewati).
-- ============================================================
DO $$
DECLARE
  r record;
  v_n int; v_last date; v_level text; v_hm numeric; v_notes text; v_hari int; v_update boolean;
  v_jml_riwayat int := 0; v_jml_update int := 0;
  -- Koreksi HM manual (opsional): tag → HM saat PM. Contoh: '{"ENGINE-MP-KB150B": 1780}'
  v_hm_koreksi jsonb := '{}'::jsonb;
BEGIN
  FOR r IN
    WITH lap AS (
      SELECT l.id AS entry_id, l.equipment_id, coalesce(l.selesai_pekerjaan, h.tanggal) AS tgl, h.tanggal AS tgl_laporan, l.rh
        FROM laporan_harian_entries l JOIN laporan_harian h ON h.id = l.laporan_id
       WHERE h.status = 'final' AND h.tanggal >= '2026-10-01'
         AND (l.jenis = 'PM' OR l.status_kerja = 'PM')
         AND (l.status_v2 = 'Selesai' OR (l.tipe_v2 IS NULL AND l.progress_pct = 100))
    )
    SELECT lap.*, e.tag_number, e.nama_equipment, e.assigned_unit_id, e.pm_type, e.running_hours,
           e.pm_max_interval_days, e.pm_interval_months, e.goh_interval_hours,
           (SELECT name FROM parent_units u WHERE u.id = e.assigned_unit_id) AS unit_name
      FROM lap JOIN equipment e ON e.id = lap.equipment_id
     WHERE e.pm_type IN ('hours', 'km', 'time')
       AND e.tag_number NOT IN ('GS-KB150A-CAT', 'GS-KB150B-CAT', 'DW-H35KD')
       AND NOT EXISTS (SELECT 1 FROM downtime_events d WHERE d.equipment_id = lap.equipment_id AND d.category = 'pm'
                         AND abs((d.start_at AT TIME ZONE 'Asia/Jakarta')::date - lap.tgl) <= 3)
     ORDER BY lap.tgl
  LOOP
    -- Baca ulang equipment (siklus & PM terakhir bisa berubah oleh baris sebelumnya di loop ini)
    SELECT pm_cycle_count, last_pm_date INTO v_n, v_last FROM equipment WHERE id = r.equipment_id;
    v_update := (v_last IS NULL OR r.tgl > v_last + 3);
    v_n := coalesce(v_n, 0) + 1;
    v_level := CASE WHEN v_n % 40 = 0 THEN CASE WHEN r.goh_interval_hours IS NOT NULL THEN 'PM3' ELSE 'GOH' END
                    WHEN v_n % 8 = 0 THEN 'PM6' WHEN v_n % 4 = 0 THEN 'PM5' WHEN v_n % 2 = 0 THEN 'PM4' ELSE 'PM3' END;
    v_hm := coalesce((v_hm_koreksi ->> r.tag_number)::numeric, r.rh, r.running_hours);
    v_hari := coalesce(r.pm_max_interval_days, round(r.pm_interval_months * 30.44)::int);

    IF r.pm_type = 'time' THEN
      v_notes := 'PM waktu (tiap ' || coalesce(v_hari::text, '?') || ' hari) selesai. (dari Laporan Harian ' || to_char(r.tgl, 'DD/MM/YYYY') || ', cleanup #23)';
    ELSIF v_update OR r.rh IS NOT NULL THEN
      v_notes := CASE WHEN v_update THEN v_level ELSE 'PM' END || ' ' || v_hm || ' ' || CASE WHEN r.pm_type = 'km' THEN 'KM' ELSE 'HM' END
                 || ' selesai. (dari Laporan Harian ' || to_char(r.tgl, 'DD/MM/YYYY') || ', cleanup #23)';
    ELSE
      -- riwayat saja & HM tidak diketahui → tanpa angka HM (Realisasi PM: belum dinilai)
      v_notes := 'PM selesai. (dari Laporan Harian ' || to_char(r.tgl, 'DD/MM/YYYY') || ', HM tidak tercatat, cleanup #23)';
    END IF;

    INSERT INTO downtime_events (equipment_id, equipment_tag, equipment_name, unit_id, unit_name, category, start_at, end_at, notes, created_by_name)
    VALUES (r.equipment_id, r.tag_number, r.nama_equipment, r.assigned_unit_id, r.unit_name, 'pm',
            (r.tgl + time '08:00') AT TIME ZONE 'Asia/Jakarta', (r.tgl + time '08:00') AT TIME ZONE 'Asia/Jakarta',
            v_notes, 'SQL cleanup (Maman)');
    v_jml_riwayat := v_jml_riwayat + 1;

    IF v_update THEN
      UPDATE equipment SET last_pm_date = r.tgl, pm_cycle_count = v_n,
             last_pm_hours = CASE WHEN r.pm_type = 'time' THEN last_pm_hours ELSE v_hm END
       WHERE id = r.equipment_id;
      v_jml_update := v_jml_update + 1;
    END IF;

    INSERT INTO activity_log (user_name, action, entity_type, entity_id, entity_label, details)
    VALUES ('SQL cleanup (Maman)', 'updated', 'equipment', r.equipment_id::text, r.tag_number,
            jsonb_build_object('alasan', 'Cleanup data #23: PM dari Laporan Harian ' || to_char(r.tgl, 'DD/MM/YYYY') || ' dicatat sebagai PM Selesai',
                               'pm', v_notes, 'update_pm_terakhir', v_update,
                               'hm_dari', CASE WHEN r.pm_type = 'time' THEN null WHEN (v_hm_koreksi ? r.tag_number) THEN 'koreksi manual'
                                               WHEN r.rh IS NOT NULL THEN 'laporan' ELSE 'HM sistem saat cleanup' END));
  END LOOP;
  RAISE NOTICE 'Cleanup #23 selesai: % riwayat PM dicatat, % equipment PM terakhirnya di-update.', v_jml_riwayat, v_jml_update;
END $$;

-- CEK: riwayat yang baru dicatat + PM terakhir equipment
SELECT d.equipment_tag, (d.start_at AT TIME ZONE 'Asia/Jakarta')::date AS tgl, d.notes, e.last_pm_date, e.last_pm_hours, e.pm_cycle_count
  FROM downtime_events d JOIN equipment e ON e.id = d.equipment_id
 WHERE d.category = 'pm' AND d.notes LIKE '%cleanup #23%'
 ORDER BY 2;
