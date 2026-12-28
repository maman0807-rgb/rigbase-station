-- ============================================================
-- fase51 — WO Planner: tanggal selesai + bantu cari laporan lama yang No WO-nya belum keisi
--
-- Latar belakang (Maman, 2026-12-28):
--  1. Belum ada tanggal selesai WO (baik yang closing otomatis dari Laporan Harian
--     maupun yang ditandai "Selesai" manual).
--  2. Kadang pekerjaan sudah dikerjakan duluan, WO di Planner baru terbit belakangan.
--     Saat laporan dibuat, No WO belum ada/belum diketahui → kolom no_wo kosong →
--     link otomatis gagal → WO itu nongol "Belum dikerjakan" (bisa salah ditandai telat),
--     padahal kerjanya sudah lama kelar.
--
-- Bagian 1: kolom planner_wo.tgl_selesai (diisi manual, boleh tanggal mundur) +
--           kolom tgl_selesai_efektif di view v_planner_wo.
-- Bagian 2: fungsi planner_wo_link_laporan() — isi No WO ke laporan lama yang
--           no_wo-nya masih kosong, dipanggil dari tombol "Cari laporan yang cocok"
--           di WO Planner. Dibatasi: hanya kalau no_wo laporan itu masih kosong
--           (tidak pernah menimpa data yang sudah ada), hanya Sr Mekanik ke atas.
--
-- Aman dijalankan ulang.
-- ============================================================

-- 1. Kolom tanggal selesai manual
ALTER TABLE planner_wo ADD COLUMN IF NOT EXISTS tgl_selesai date;

-- 2. View v_planner_wo (sama seperti fase50, + tgl_selesai_efektif)
DROP VIEW IF EXISTS v_planner_wo;
CREATE VIEW v_planner_wo WITH (security_invoker = true) AS
WITH e AS (
  SELECT regexp_replace(en.no_wo, '[^0-9]', '', 'g') AS no,
         en.id, en.equipment_id, en.judul_lapor, en.unit_lapor, en.job_desc, en.status_v2,
         en.no_urut, l.id AS laporan_id, l.tanggal,
         coalesce(en.equipment_id::text, upper(regexp_replace(coalesce(en.judul_lapor, ''), '[^A-Za-z0-9]', '', 'g'))) AS kunci_unit
  FROM laporan_harian_entries en
  JOIN laporan_harian l ON l.id = en.laporan_id
  WHERE l.status = 'final' AND en.no_wo ~ '[0-9]{8,}'
),
per_unit AS (            -- status terakhir per WO per unit
  SELECT DISTINCT ON (no, kunci_unit) no, kunci_unit, equipment_id, status_v2
  FROM e ORDER BY no, kunci_unit, tanggal DESC, no_urut DESC NULLS LAST
),
agg_unit AS (
  SELECT no, bool_and(status_v2 = 'Selesai') AS semua_selesai, count(*) AS jml_unit,
         (array_agg(equipment_id) FILTER (WHERE equipment_id IS NOT NULL))[1] AS equipment_id_laporan
  FROM per_unit GROUP BY no
),
agg AS (
  SELECT no, count(*) AS jml_entri, min(tanggal) AS tgl_lapor_pertama, max(tanggal) AS tgl_lapor_terakhir,
         (array_agg(job_desc ORDER BY tanggal, no_urut) FILTER (WHERE nullif(trim(job_desc), '') IS NOT NULL))[1] AS uraian_laporan,
         jsonb_agg(jsonb_build_object(
           'tanggal', tanggal, 'laporan_id', laporan_id, 'equipment_id', equipment_id,
           'unit', judul_lapor, 'unit_lapor', unit_lapor, 'status', status_v2, 'uraian', job_desc
         ) ORDER BY tanggal DESC, no_urut) AS entri
  FROM e GROUP BY no
)
SELECT w.*,
       coalesce(a.jml_entri, 0)                      AS jml_entri,
       coalesce(u.jml_unit, 0)                       AS jml_unit,
       a.tgl_lapor_pertama, a.tgl_lapor_terakhir,
       coalesce(a.entri, '[]'::jsonb)                AS entri_laporan,
       coalesce(w.equipment_id, u.equipment_id_laporan) AS equipment_id_efektif,
       coalesce(w.uraian, a.uraian_laporan)          AS uraian_efektif,
       CASE
         WHEN w.status IN ('batal', 'selesai', 'dipindah') THEN w.status
         WHEN u.semua_selesai                  THEN 'selesai'
         WHEN a.no IS NOT NULL                 THEN 'dikerjakan'
         ELSE 'belum_dikerjakan'
       END AS status_akhir,
       -- tanggal selesai: manual kalau ditandai manual, atau tanggal laporan terakhir
       -- kalau otomatis selesai dari Laporan Harian. NULL kalau belum selesai/batal/dipindah.
       CASE
         WHEN w.status = 'selesai'             THEN w.tgl_selesai
         WHEN w.status IN ('batal', 'dipindah') THEN NULL
         WHEN u.semua_selesai                   THEN a.tgl_lapor_terakhir
         ELSE NULL
       END AS tgl_selesai_efektif
FROM planner_wo w
LEFT JOIN agg a      ON a.no = w.nomor_wo
LEFT JOIN agg_unit u ON u.no = w.nomor_wo;

GRANT SELECT ON v_planner_wo TO authenticated;

-- 3. Fungsi: tautkan No WO ke laporan lama yang no_wo-nya masih kosong.
--    Kasus: pekerjaan sudah dikerjakan duluan, WO baru terbit belakangan, jadi
--    saat laporan dibuat No WO belum diisi. Tidak pernah menimpa no_wo yang sudah ada.
CREATE OR REPLACE FUNCTION planner_wo_link_laporan(p_entry_id uuid, p_nomor_wo text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_no_wo_lama text;
BEGIN
  IF NOT is_sr_mekanik_or_above() THEN
    RAISE EXCEPTION 'tidak punya akses';
  END IF;
  IF p_nomor_wo !~ '^[0-9]{6,15}$' THEN
    RAISE EXCEPTION 'nomor WO tidak valid';
  END IF;

  SELECT no_wo INTO v_no_wo_lama FROM laporan_harian_entries WHERE id = p_entry_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'laporan tidak ditemukan';
  END IF;
  IF nullif(trim(v_no_wo_lama), '') IS NOT NULL THEN
    RAISE EXCEPTION 'laporan ini sudah ada No WO-nya (%), tidak ditimpa', v_no_wo_lama;
  END IF;

  UPDATE laporan_harian_entries SET no_wo = p_nomor_wo WHERE id = p_entry_id;
  RETURN jsonb_build_object('ok', true);
END $$;

REVOKE ALL ON FUNCTION planner_wo_link_laporan(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION planner_wo_link_laporan(uuid, text) TO authenticated;

-- Cek cepat:
-- SELECT nomor_wo, status_akhir, tgl_selesai_efektif FROM v_planner_wo ORDER BY tgl_email DESC LIMIT 10;
