-- ============================================================
-- Equipment Cleanup — Tahap 0: SNAPSHOT (sebelum perubahan apa pun)
-- Spec: ERAMHOIST_EQUIPMENT_CLEANUP_PROMPT.md (aturan wajib #4)
-- Dijalankan Maman di Supabase SQL Editor. Hanya MEMBUAT tabel backup, tidak mengubah data.
-- Nama pakai tanggal snapshot diambil (2026-11-03), bukan tanggal export Excel (2 Nov).
-- ============================================================

-- 1. Snapshot penuh master equipment (343 baris per 2026-11-03)
CREATE TABLE IF NOT EXISTS backup_equipment_20261103 AS
SELECT * FROM equipment;

-- 2. Snapshot HM (dipakai query verifikasi di akhir tiap tahap)
CREATE TABLE IF NOT EXISTS backup_hm_20261103 AS
SELECT id, tag_number, running_hours, last_pm_hours, last_pm_date
FROM equipment;

-- 3. Snapshot pemasangan (offset HM induk-anak) — ikut diamankan karena Tahap 1/2 menyentuh parent
CREATE TABLE IF NOT EXISTS backup_pemasangan_20261103 AS
SELECT * FROM pemasangan;

-- 4. Kunci tabel backup: skema public terbuka lewat API (anon key ada di index.html).
--    RLS aktif tanpa policy = tidak bisa dibaca/ditulis dari app, hanya dari SQL Editor.
ALTER TABLE backup_equipment_20261103  ENABLE ROW LEVEL SECURITY;
ALTER TABLE backup_hm_20261103         ENABLE ROW LEVEL SECURITY;
ALTER TABLE backup_pemasangan_20261103 ENABLE ROW LEVEL SECURITY;

-- Cek: harus 343 / 343 / 212
SELECT (SELECT count(*) FROM backup_equipment_20261103)  AS equipment,
       (SELECT count(*) FROM backup_hm_20261103)         AS hm,
       (SELECT count(*) FROM backup_pemasangan_20261103) AS pemasangan;


-- ============================================================
-- QUERY VERIFIKASI HM — jalankan di AKHIR SETIAP TAHAP. Harus 0 baris.
-- (pakai id, bukan tag_number, supaya tetap cocok walau ada tag yang mirip/berubah)
-- ============================================================
-- SELECT b.tag_number,
--        b.running_hours AS hm_lama,  e.running_hours AS hm_sekarang,
--        b.last_pm_hours AS pm_hm_lama, e.last_pm_hours AS pm_hm_sekarang,
--        b.last_pm_date  AS pm_tgl_lama, e.last_pm_date AS pm_tgl_sekarang
-- FROM backup_hm_20261103 b
-- LEFT JOIN equipment e ON e.id = b.id
-- WHERE e.id IS NULL                                   -- record hilang (aturan #3)
--    OR b.tag_number    IS DISTINCT FROM e.tag_number    -- tag berubah (aturan #2)
--    OR b.running_hours IS DISTINCT FROM e.running_hours
--    OR b.last_pm_hours IS DISTINCT FROM e.last_pm_hours
--    OR b.last_pm_date  IS DISTINCT FROM e.last_pm_date;
--
-- CATATAN: HM tetap bisa berubah SAH dari input harian (Logbook, Laporan Harian, Catat PM)
-- selama tahap berjalan. Kalau ada baris muncul, cek activity_log / logbook unit itu dulu
-- sebelum dianggap pelanggaran.
