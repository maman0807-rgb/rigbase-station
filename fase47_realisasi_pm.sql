-- ============================================================
-- fase47 — Realisasi PM: rencana PM bulanan yang DIKUNCI
--
-- Jadwal PM eRAMHoist bergeser terus mengikuti HM, jadi "rencana bulan X" harus dibekukan di awal
-- bulan supaya bisa dibandingkan dengan realisasinya (PM Selesai = downtime_events category 'pm').
-- Dikunci otomatis oleh app (admin pertama yang membuka Dashboard di bulan itu), mulai Januari 2027.
-- Isi rencana = kegiatan PM bulan itu dari perhitungan yang sama dengan Kalender → Rencana 12 Bulan,
-- termasuk PM yang sudah lewat jatuh tempo (overdue) saat dikunci.
--
-- TIDAK mengubah data yang sudah ada. Hanya 2 tabel baru. Aman dijalankan ulang.
-- ============================================================

-- Kepala: satu baris per bulan yang sudah dikunci (juga pengaman supaya tidak dikunci dua kali)
CREATE TABLE IF NOT EXISTS pm_rencana_kunci (
  periode            date PRIMARY KEY CHECK (extract(day FROM periode) = 1),
  dikunci_at         timestamptz NOT NULL DEFAULT now(),
  dikunci_oleh       uuid,
  dikunci_oleh_nama  text,
  jumlah             integer,
  selesai            boolean NOT NULL DEFAULT false   -- false = sedang diisi / gagal di tengah jalan
);

-- Rincian: PM yang direncanakan di bulan itu (satu equipment bisa >1 PM sebulan)
CREATE TABLE IF NOT EXISTS pm_rencana_bulanan (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  periode             date NOT NULL REFERENCES pm_rencana_kunci(periode) ON DELETE CASCADE,
  equipment_id        uuid NOT NULL REFERENCES equipment(id) ON DELETE CASCADE,
  urutan              integer NOT NULL DEFAULT 1,
  tag_number          text NOT NULL,
  nama_equipment      text,
  unit_name           text,
  level               text NOT NULL,          -- PM3/PM4/PM5/PM6/PM
  basis               text NOT NULL,          -- HM / KM / Waktu
  est_date            date,
  est_hm              numeric,
  overdue_saat_kunci  boolean NOT NULL DEFAULT false,
  catatan             text,
  created_at          timestamptz NOT NULL DEFAULT now(),
  UNIQUE (periode, equipment_id, urutan)
);
CREATE INDEX IF NOT EXISTS idx_pm_rencana_eq ON pm_rencana_bulanan (equipment_id, periode);

ALTER TABLE pm_rencana_kunci ENABLE ROW LEVEL SECURITY;
ALTER TABLE pm_rencana_bulanan ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS pm_kunci_read ON pm_rencana_kunci;
CREATE POLICY pm_kunci_read ON pm_rencana_kunci FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS pm_kunci_write ON pm_rencana_kunci;
CREATE POLICY pm_kunci_write ON pm_rencana_kunci FOR ALL TO authenticated USING (is_admin()) WITH CHECK (is_admin());

DROP POLICY IF EXISTS pm_rencana_read ON pm_rencana_bulanan;
CREATE POLICY pm_rencana_read ON pm_rencana_bulanan FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS pm_rencana_write ON pm_rencana_bulanan;
CREATE POLICY pm_rencana_write ON pm_rencana_bulanan FOR ALL TO authenticated USING (is_admin()) WITH CHECK (is_admin());

-- Cek: kedua tabel ada (0 baris sampai Januari 2027)
SELECT (SELECT count(*) FROM pm_rencana_kunci) AS bulan_terkunci, (SELECT count(*) FROM pm_rencana_bulanan) AS baris_rencana;
