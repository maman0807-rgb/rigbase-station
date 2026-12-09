-- ============================================================
-- fase46 — Kamus Laporan Harian (Tempel Laporan)
--
-- Masalah: 76% pekerjaan hasil Tempel Laporan (285 dari 376) tidak cocok otomatis ke master
-- equipment, padahal tulisannya berulang terus ("Fire pump Ziegler", "MAN FT-03 BG 8015 CZ", ...).
-- Solusi:
--   1. kamus_equipment_laporan — "tulisan ini (di unit ini) = equipment itu".
--      Belajar sendiri: tiap laporan disimpan FINAL, pasangan unit+judul → equipment ikut dicatat
--      (trigger di laporan_harian_entries). Diisi awal dari semua laporan v2 yang sudah final.
--      Kalau tulisan yang sama pernah dipasangkan ke equipment berbeda → ambigu = true, TIDAK dipakai
--      otomatis sampai admin memilih di halaman Kamus (sumber jadi 'manual', tidak ditimpa lagi).
--   2. kamus_koreksi_ejaan — "tulisan salah → tulisan benar", dirapikan sebelum dicocokkan.
--
-- TIDAK mengubah data yang sudah ada (laporan, entri, equipment, HM). Hanya tabel & trigger baru.
-- Aman dijalankan ulang.
-- ============================================================

-- Kunci pencocokan: huruf besar, hanya A-Z0-9 (sama dengan kunciUnit() di js/laporan_harian_v2.js)
CREATE OR REPLACE FUNCTION fn_kunci_kamus(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT upper(regexp_replace(coalesce(t, ''), '[^A-Za-z0-9]', '', 'g')) $$;

-- 1. Kamus equipment
CREATE TABLE IF NOT EXISTS kamus_equipment_laporan (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kunci_unit       text NOT NULL DEFAULT '',
  kunci_teks       text NOT NULL CHECK (kunci_teks <> ''),
  contoh_unit      text,
  contoh_teks      text NOT NULL,
  equipment_id     uuid NOT NULL REFERENCES equipment(id) ON DELETE CASCADE,
  ambigu           boolean NOT NULL DEFAULT false,
  jumlah_pakai     integer NOT NULL DEFAULT 1,
  sumber           text NOT NULL DEFAULT 'belajar' CHECK (sumber IN ('histori', 'belajar', 'manual')),
  terakhir_dipakai date,
  updated_by       uuid,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (kunci_unit, kunci_teks)
);
CREATE INDEX IF NOT EXISTS idx_kamus_eq_teks ON kamus_equipment_laporan (kunci_teks);

ALTER TABLE kamus_equipment_laporan ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS kamus_eq_read ON kamus_equipment_laporan;
CREATE POLICY kamus_eq_read ON kamus_equipment_laporan FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS kamus_eq_write ON kamus_equipment_laporan;
CREATE POLICY kamus_eq_write ON kamus_equipment_laporan FOR ALL TO authenticated USING (is_admin()) WITH CHECK (is_admin());

DROP TRIGGER IF EXISTS trg_kamus_eq_updated_at ON kamus_equipment_laporan;
CREATE TRIGGER trg_kamus_eq_updated_at BEFORE UPDATE ON kamus_equipment_laporan
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- 2. Koreksi ejaan
CREATE TABLE IF NOT EXISTS kamus_koreksi_ejaan (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  salah      text NOT NULL CHECK (length(trim(salah)) > 0),
  benar      text NOT NULL CHECK (length(trim(benar)) > 0),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_kamus_ejaan_salah ON kamus_koreksi_ejaan (lower(trim(salah)));

ALTER TABLE kamus_koreksi_ejaan ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS kamus_ejaan_read ON kamus_koreksi_ejaan;
CREATE POLICY kamus_ejaan_read ON kamus_koreksi_ejaan FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS kamus_ejaan_write ON kamus_koreksi_ejaan;
CREATE POLICY kamus_ejaan_write ON kamus_koreksi_ejaan FOR ALL TO authenticated USING (is_admin()) WITH CHECK (is_admin());

-- 3. Belajar otomatis saat laporan disimpan FINAL.
--    Simpan Final = header di-set 'final' DULU, lalu entri di-insert → cukup trigger AFTER INSERT entri.
--    Draft (Buat Draft dari Tempel Laporan / bot) tidak ikut — hanya yang sudah dicek admin.
--    Gagal apa pun di sini TIDAK boleh menggagalkan Simpan Final → ditangkap jadi WARNING.
CREATE OR REPLACE FUNCTION fn_kamus_belajar() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tgl date;
  v_ku  text := fn_kunci_kamus(NEW.unit_lapor);
  v_kt  text := fn_kunci_kamus(NEW.judul_lapor);
BEGIN
  IF NEW.tipe_v2 IS NULL OR NEW.equipment_id IS NULL OR v_kt = '' THEN RETURN NULL; END IF;
  SELECT tanggal INTO v_tgl FROM laporan_harian WHERE id = NEW.laporan_id AND status = 'final';
  IF NOT FOUND THEN RETURN NULL; END IF;
  BEGIN
    INSERT INTO kamus_equipment_laporan AS k
      (kunci_unit, kunci_teks, contoh_unit, contoh_teks, equipment_id, sumber, terakhir_dipakai)
    VALUES (v_ku, v_kt, NEW.unit_lapor, NEW.judul_lapor, NEW.equipment_id, 'belajar', v_tgl)
    ON CONFLICT (kunci_unit, kunci_teks) DO UPDATE SET
      -- Pilihan admin di halaman Kamus (manual) tidak ditimpa. Selain itu: equipment beda = ambigu.
      ambigu           = CASE WHEN k.sumber = 'manual' THEN k.ambigu
                              ELSE k.ambigu OR k.equipment_id <> EXCLUDED.equipment_id END,
      equipment_id     = CASE WHEN k.sumber = 'manual' THEN k.equipment_id ELSE EXCLUDED.equipment_id END,
      jumlah_pakai     = k.jumlah_pakai + 1,
      terakhir_dipakai = GREATEST(k.terakhir_dipakai, EXCLUDED.terakhir_dipakai),
      contoh_unit      = EXCLUDED.contoh_unit,
      contoh_teks      = EXCLUDED.contoh_teks;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'fn_kamus_belajar: %', SQLERRM;
  END;
  RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS trg_kamus_belajar ON laporan_harian_entries;
CREATE TRIGGER trg_kamus_belajar AFTER INSERT ON laporan_harian_entries
  FOR EACH ROW EXECUTE FUNCTION fn_kamus_belajar();

-- 4. Isi awal dari laporan v2 yang sudah FINAL (equipment terbanyak per tulisan; kalau pernah
--    beda equipment → ambigu, admin yang memutuskan). Tidak menimpa isi kamus yang sudah ada.
INSERT INTO kamus_equipment_laporan
  (kunci_unit, kunci_teks, contoh_unit, contoh_teks, equipment_id, ambigu, jumlah_pakai, sumber, terakhir_dipakai)
SELECT DISTINCT ON (s.ku, s.kt)
       s.ku, s.kt, s.unit_lapor, s.judul_lapor, s.equipment_id,
       s.n_eq > 1, s.n_total, 'histori', s.terakhir
  FROM (
    SELECT fn_kunci_kamus(l.unit_lapor) ku, fn_kunci_kamus(l.judul_lapor) kt,
           l.unit_lapor, l.judul_lapor, l.equipment_id, h.tanggal,
           count(*)      OVER (PARTITION BY fn_kunci_kamus(l.unit_lapor), fn_kunci_kamus(l.judul_lapor), l.equipment_id) n_per_eq,
           count(*)      OVER (PARTITION BY fn_kunci_kamus(l.unit_lapor), fn_kunci_kamus(l.judul_lapor)) n_total,
           max(h.tanggal) OVER (PARTITION BY fn_kunci_kamus(l.unit_lapor), fn_kunci_kamus(l.judul_lapor)) terakhir,
           (SELECT count(DISTINCT l2.equipment_id)
              FROM laporan_harian_entries l2 JOIN laporan_harian h2 ON h2.id = l2.laporan_id
             WHERE h2.status = 'final' AND l2.tipe_v2 IS NOT NULL AND l2.equipment_id IS NOT NULL
               AND fn_kunci_kamus(l2.unit_lapor) = fn_kunci_kamus(l.unit_lapor)
               AND fn_kunci_kamus(l2.judul_lapor) = fn_kunci_kamus(l.judul_lapor)) n_eq
      FROM laporan_harian_entries l
      JOIN laporan_harian h ON h.id = l.laporan_id
     WHERE h.status = 'final' AND l.tipe_v2 IS NOT NULL AND l.equipment_id IS NOT NULL
       AND fn_kunci_kamus(l.judul_lapor) <> ''
  ) s
 ORDER BY s.ku, s.kt, s.n_per_eq DESC, s.tanggal DESC
ON CONFLICT (kunci_unit, kunci_teks) DO NOTHING;

-- Cek hasil (harus ±106 baris, ±8 ambigu)
SELECT count(*) AS total, count(*) FILTER (WHERE ambigu) AS ambigu FROM kamus_equipment_laporan;
