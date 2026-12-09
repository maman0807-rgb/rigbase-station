-- ============================================================
-- Cleanup #23 — PREVIEW (hanya menampilkan, TIDAK mengubah apa pun)
-- PM yang dilaporkan SELESAI di Laporan Harian final (sejak 1 Okt 2026) tapi TIDAK pernah dicatat
-- lewat tombol PM Selesai (tidak ada PM Selesai ±3 hari).
--
-- Kolom "aksi":
--   CATAT + UPDATE PM TERAKHIR  → riwayat PM dicatat + PM terakhir/siklus equipment di-update
--   CATAT RIWAYAT SAJA          → riwayat PM dicatat (masuk Realisasi PM), PM terakhir equipment
--                                 TIDAK diubah karena di sistem sudah ada PM terakhir yang sama/lebih baru
--   LEWATI                      → tidak dicatat (alasan di kolom ket)
-- ============================================================
WITH lap AS (
  SELECT l.id AS entry_id, l.equipment_id, coalesce(l.selesai_pekerjaan, h.tanggal) AS tgl, h.tanggal AS tgl_laporan, l.rh
    FROM laporan_harian_entries l JOIN laporan_harian h ON h.id = l.laporan_id
   WHERE h.status = 'final' AND h.tanggal >= '2026-10-01'
     AND (l.jenis = 'PM' OR l.status_kerja = 'PM')
     AND (l.status_v2 = 'Selesai' OR (l.tipe_v2 IS NULL AND l.progress_pct = 100))
), kand AS (
  SELECT lap.*, e.tag_number, e.pm_type, e.running_hours, e.last_pm_hours, e.last_pm_date, e.pm_cycle_count
    FROM lap JOIN equipment e ON e.id = lap.equipment_id
   WHERE NOT EXISTS (SELECT 1 FROM downtime_events d WHERE d.equipment_id = lap.equipment_id AND d.category = 'pm'
                       AND abs((d.start_at AT TIME ZONE 'Asia/Jakarta')::date - lap.tgl) <= 3)
)
SELECT tag_number, pm_type, tgl AS tgl_pm, rh AS hm_di_laporan, running_hours AS hm_sistem_skrg, last_pm_hours, last_pm_date,
  CASE
    WHEN pm_type NOT IN ('hours', 'km', 'time') OR pm_type IS NULL THEN 'LEWATI'
    WHEN tag_number IN ('GS-KB150A-CAT', 'GS-KB150B-CAT') THEN 'LEWATI'
    WHEN tag_number = 'DW-H35KD' THEN 'LEWATI'
    WHEN last_pm_date IS NULL OR tgl > last_pm_date + 3 THEN 'CATAT + UPDATE PM TERAKHIR'
    ELSE 'CATAT RIWAYAT SAJA'
  END AS aksi,
  CASE
    WHEN pm_type NOT IN ('hours', 'km', 'time') OR pm_type IS NULL THEN 'tidak punya jadwal PM (' || coalesce(pm_type, 'kosong') || ')'
    WHEN tag_number IN ('GS-KB150A-CAT', 'GS-KB150B-CAT') THEN 'Cat C7.1 — pakai tombol PM Cat (level Trakindo)'
    WHEN tag_number = 'DW-H35KD' THEN 'sudah PM waktu 14 Nov — kemungkinan PM yang sama'
    WHEN (last_pm_date IS NULL OR tgl > last_pm_date + 3) AND pm_type <> 'time' AND rh IS NULL
      THEN '⚠️ HM saat PM tidak ada di laporan → dipakai HM sistem sekarang (' || running_hours || ')'
    ELSE ''
  END AS ket
FROM kand
ORDER BY aksi, tgl;
