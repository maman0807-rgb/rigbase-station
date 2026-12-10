-- ============================================================
-- fase50 — WO Planner ↔ Laporan Harian (lewat No WO)
--
-- Tujuan (Maman, 2026-12-10): saat dinas & WO banyak masuk, langsung kelihatan
-- WO mana yang SUDAH closing, sedang dikerjakan, atau BELUM dikerjakan.
--
-- Cara: view v_planner_wo menggabungkan planner_wo dengan pekerjaan di Laporan Harian
-- (laporan_harian_entries.no_wo, hanya laporan FINAL). No WO dibandingkan angkanya saja
-- (spasi/tanda lain dibuang, mis. " 2100465132").
--   - Satu WO bisa dikerjakan di beberapa unit/hari → dihitung per unit, status TERAKHIR tiap unit.
--   - status_akhir:
--       batal / dipindah → ditandai manual
--       selesai          → ditandai selesai manual, ATAU semua unit status terakhirnya "Selesai"
--       dikerjakan       → sudah ada di laporan tapi belum semua Selesai (Progress/Tunggu)
--       belum_dikerjakan → belum ada di laporan final mana pun
--   - Unit & uraian diambil dari laporan kalau di WO Planner belum diisi manual.
--
--   - WO salah alamat (user salah buat WO / bukan pekerjaan HHE) → status 'dipindah' + dipindah_ke
--     (fungsi RAM tujuan). Tidak dihitung sebagai WO terbuka.
--
-- Menambah 1 kolom + status baru, lalu membuat VIEW (tanpa trigger, data lama tidak berubah). Aman dijalankan ulang.
-- ============================================================

-- 0. Status 'dipindah' + kolom fungsi tujuan
ALTER TABLE planner_wo ADD COLUMN IF NOT EXISTS dipindah_ke text;
ALTER TABLE planner_wo DROP CONSTRAINT IF EXISTS planner_wo_status_check;
ALTER TABLE planner_wo ADD CONSTRAINT planner_wo_status_check
  CHECK (status IN ('perlu_dilengkapi', 'lengkap', 'selesai', 'batal', 'dipindah'));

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
       END AS status_akhir
FROM planner_wo w
LEFT JOIN agg a      ON a.no = w.nomor_wo
LEFT JOIN agg_unit u ON u.no = w.nomor_wo;

GRANT SELECT ON v_planner_wo TO authenticated;

-- Cek cepat:
-- SELECT nomor_wo, status_akhir, jml_unit, tgl_lapor_terakhir FROM v_planner_wo ORDER BY tgl_email DESC;
