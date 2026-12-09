-- ============================================================
-- fase44 — Equipment Cleanup Tahap 1: Status lifecycle & riwayat status
-- Spec: ERAMHOIST_EQUIPMENT_CLEANUP_PROMPT.md (Tahap 1). Jalankan SETELAH cleanup_tahap0_snapshot.sql.
--
-- TIDAK mengubah data equipment yang ada (status, HM, last PM, tag, parent). Isinya hanya:
--   1. Tambah pilihan status: Di Vendor, Rencana Disposal, Dipindah (status lama tetap, termasuk Repair)
--   2. Kolom pm_preservasi (default false) — Standby yang tetap dapat PM kalender ringan
--   3. Tabel equipment_status_history (tanggal berlaku + alasan wajib; boleh tanggal di masa depan)
--   4. Trigger: SETIAP perubahan status_operasi (dari form mana pun, app Logbook, SQL Editor) tercatat
--   5. RPC ubah_status_equipment() — dipakai app: isi tanggal berlaku & alasan; tanggal depan = rencana
--   6. RPC terapkan_status_terjadwal() — rencana yang tanggalnya sudah tiba diterapkan ke equipment
--   7. Backfill riwayat: status awal + ±37 perubahan yang sudah tercatat di activity_log (hanya INSERT baru)
-- Keputusan Maman 2026-11-03: tanpa pewarisan status otomatis (anak ikut statusnya sendiri),
-- Repair dibiarkan (diperlakukan seperti Down).
-- Diperbarui 2026-12-09: backup HM dibuat ulang di awal file (backup 3 Nov sudah tidak relevan,
-- HM sudah berubah normal sejak itu) supaya cek HM di akhir membuktikan file ini tidak menyentuh HM.
-- ============================================================

-- 0. Backup HM/PM sebelum menjalankan file ini (untuk cek c di bagian akhir)
CREATE TABLE IF NOT EXISTS backup_hm_20261209 AS
  SELECT id, tag_number, running_hours, last_pm_hours, last_pm_date FROM equipment;
ALTER TABLE backup_hm_20261209 ENABLE ROW LEVEL SECURITY;

-- 1. Pilihan status baru (data lama tetap valid)
ALTER TABLE equipment DROP CONSTRAINT IF EXISTS equipment_status_operasi_check;
ALTER TABLE equipment ADD CONSTRAINT equipment_status_operasi_check CHECK (status_operasi = ANY (ARRAY[
  'Aktif', 'Standby', 'Repair', 'Down', 'Di Vendor', 'Rencana Disposal', 'Scrap', 'Dipindah'
]));

-- 2. Flag PM preservasi untuk unit Standby
ALTER TABLE equipment ADD COLUMN IF NOT EXISTS pm_preservasi boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN equipment.pm_preservasi IS 'Standby tapi tetap dijadwalkan PM kalender ringan (preservasi) di Rencana 12 Bulan';

-- 3. Riwayat status
CREATE TABLE IF NOT EXISTS equipment_status_history (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  equipment_id  uuid NOT NULL REFERENCES equipment(id) ON DELETE CASCADE,
  tag_number    text NOT NULL,
  status        text NOT NULL CHECK (status = ANY (ARRAY['Aktif','Standby','Repair','Down','Di Vendor','Rencana Disposal','Scrap','Dipindah'])),
  status_lama   text,
  berlaku_mulai date NOT NULL,
  alasan        text NOT NULL CHECK (length(trim(alasan)) > 0),
  sumber        text NOT NULL DEFAULT 'app',     -- form | bulk | pinjam | penggantian | kembali | decommission | terjadwal | lain | backfill
  diterapkan    boolean NOT NULL DEFAULT true,   -- false = rencana (berlaku_mulai di masa depan), belum mengubah equipment
  diterapkan_at timestamptz,
  user_id       uuid,
  user_name     text,
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_esh_equipment ON equipment_status_history (equipment_id, berlaku_mulai, created_at);
CREATE INDEX IF NOT EXISTS idx_esh_rencana ON equipment_status_history (berlaku_mulai) WHERE NOT diterapkan;

ALTER TABLE equipment_status_history ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS esh_read ON equipment_status_history;
CREATE POLICY esh_read ON equipment_status_history FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS esh_insert ON equipment_status_history;
CREATE POLICY esh_insert ON equipment_status_history FOR INSERT TO authenticated WITH CHECK (is_admin());
-- Rencana yang belum diterapkan boleh dibatalkan admin; riwayat yang sudah terjadi tidak bisa dihapus/diubah
DROP POLICY IF EXISTS esh_delete_rencana ON equipment_status_history;
CREATE POLICY esh_delete_rencana ON equipment_status_history FOR DELETE TO authenticated USING (is_admin() AND NOT diterapkan);

-- 4. Trigger pencatat. Alasan/tanggal/sumber dibaca dari setting transaksi yang diisi RPC di bawah;
--    kalau kosong (diubah di luar RPC, mis. app Logbook atau SQL Editor) tetap tercatat dgn alasan default.
CREATE OR REPLACE FUNCTION fn_catat_riwayat_status() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_rencana uuid := nullif(current_setting('eram.status_dari_rencana', true), '')::uuid;
  v_nama text;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.status_operasi IS NOT DISTINCT FROM OLD.status_operasi THEN
    RETURN NEW;
  END IF;
  IF v_rencana IS NOT NULL THEN
    UPDATE equipment_status_history
       SET diterapkan = true, diterapkan_at = now(), status_lama = CASE WHEN TG_OP = 'UPDATE' THEN OLD.status_operasi END
     WHERE id = v_rencana;
    RETURN NEW;
  END IF;
  SELECT full_name INTO v_nama FROM profiles WHERE id = auth.uid();
  -- Decommission (tab AIR): status Scrap diset trigger AIR saat status_aset → DECOMMISSIONED; alasan = dokumen
  IF TG_OP = 'UPDATE' AND NEW.status_aset = 'DECOMMISSIONED' AND OLD.status_aset IS DISTINCT FROM 'DECOMMISSIONED'
     AND nullif(current_setting('eram.status_alasan', true), '') IS NULL THEN
    PERFORM set_config('eram.status_alasan', 'Decommission — dokumen ' || coalesce(NEW.decommission_ref, '-')
                        || coalesce(' · ' || NEW.decommission_catatan, ''), true);
    PERFORM set_config('eram.status_berlaku', coalesce(NEW.decommission_tgl::text, ''), true);
    PERFORM set_config('eram.status_sumber', 'decommission', true);
  END IF;
  INSERT INTO equipment_status_history
    (equipment_id, tag_number, status, status_lama, berlaku_mulai, alasan, sumber, diterapkan, diterapkan_at, user_id, user_name)
  VALUES (
    NEW.id, NEW.tag_number, NEW.status_operasi,
    CASE WHEN TG_OP = 'UPDATE' THEN OLD.status_operasi END,
    coalesce(nullif(current_setting('eram.status_berlaku', true), '')::date, (now() AT TIME ZONE 'Asia/Jakarta')::date),
    coalesce(nullif(current_setting('eram.status_alasan', true), ''),
             CASE WHEN TG_OP = 'INSERT' THEN 'Equipment baru' ELSE 'Tidak diisi — diubah di luar form status (app Logbook / SQL)' END),
    coalesce(nullif(current_setting('eram.status_sumber', true), ''), CASE WHEN TG_OP = 'INSERT' THEN 'form' ELSE 'lain' END),
    true, now(), auth.uid(), v_nama);
  RETURN NEW;
END $$;

-- Sengaja AFTER UPDATE (semua kolom), bukan "UPDATE OF status_operasi": status Scrap saat Decommission
-- diset oleh trigger BEFORE (fn_air_guard_decommission) tanpa status_operasi ada di SET → "UPDATE OF"
-- tidak akan terpicu. Fungsi langsung keluar kalau status tidak berubah, jadi murah.
DROP TRIGGER IF EXISTS trg_catat_riwayat_status ON equipment;
CREATE TRIGGER trg_catat_riwayat_status
  AFTER INSERT OR UPDATE ON equipment
  FOR EACH ROW EXECUTE FUNCTION fn_catat_riwayat_status();

-- 5. RPC ubah status (single & massal). SECURITY INVOKER → RLS equipment tetap berlaku (hanya admin).
--    Tanggal berlaku <= hari ini  → status equipment langsung diubah (trigger mencatat riwayat).
--    Tanggal berlaku di masa depan → hanya disimpan sebagai rencana (diterapkan=false).
CREATE OR REPLACE FUNCTION ubah_status_equipment(
  p_ids uuid[], p_status text, p_berlaku date, p_alasan text, p_sumber text DEFAULT 'form'
) RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
  v_n integer := 0;
  v_hari_ini date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_nama text;
BEGIN
  IF p_alasan IS NULL OR length(trim(p_alasan)) = 0 THEN RAISE EXCEPTION 'Alasan perubahan status wajib diisi'; END IF;
  IF p_berlaku IS NULL THEN RAISE EXCEPTION 'Tanggal berlaku wajib diisi'; END IF;
  IF NOT is_admin() THEN RAISE EXCEPTION 'Hanya admin yang bisa mengubah status equipment'; END IF;
  IF p_berlaku > v_hari_ini THEN
    SELECT full_name INTO v_nama FROM profiles WHERE id = auth.uid();
    INSERT INTO equipment_status_history (equipment_id, tag_number, status, berlaku_mulai, alasan, sumber, diterapkan, user_id, user_name)
    SELECT e.id, e.tag_number, p_status, p_berlaku, trim(p_alasan), p_sumber, false, auth.uid(), v_nama
      FROM equipment e WHERE e.id = ANY (p_ids);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    RETURN v_n;
  END IF;
  PERFORM set_config('eram.status_alasan', trim(p_alasan), true);
  PERFORM set_config('eram.status_berlaku', p_berlaku::text, true);
  PERFORM set_config('eram.status_sumber', p_sumber, true);
  UPDATE equipment SET status_operasi = p_status, updated_by = auth.uid()
   WHERE id = ANY (p_ids) AND status_operasi IS DISTINCT FROM p_status;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM set_config('eram.status_alasan', '', true);
  PERFORM set_config('eram.status_berlaku', '', true);
  PERFORM set_config('eram.status_sumber', '', true);
  RETURN v_n;
END $$;
GRANT EXECUTE ON FUNCTION ubah_status_equipment(uuid[], text, date, text, text) TO authenticated;

-- 6. Terapkan rencana yang tanggalnya sudah tiba (dipanggil app saat dibuka). SECURITY DEFINER supaya
--    tetap jalan walau yang membuka app bukan admin — hanya menerapkan rencana yang dibuat admin.
CREATE OR REPLACE FUNCTION terapkan_status_terjadwal() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r record; v_n integer := 0;
  v_hari_ini date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
BEGIN
  FOR r IN SELECT * FROM equipment_status_history
            WHERE NOT diterapkan AND berlaku_mulai <= v_hari_ini
            ORDER BY berlaku_mulai, created_at LOOP
    PERFORM set_config('eram.status_dari_rencana', r.id::text, true);
    UPDATE equipment SET status_operasi = r.status WHERE id = r.equipment_id AND status_operasi IS DISTINCT FROM r.status;
    -- status sudah sama → trigger tidak jalan, tandai diterapkan manual
    UPDATE equipment_status_history SET diterapkan = true, diterapkan_at = coalesce(diterapkan_at, now()) WHERE id = r.id;
    v_n := v_n + 1;
  END LOOP;
  PERFORM set_config('eram.status_dari_rencana', '', true);
  RETURN v_n;
END $$;
GRANT EXECUTE ON FUNCTION terapkan_status_terjadwal() TO authenticated;

-- 7. Backfill riwayat (hanya kalau tabel masih kosong — aman dijalankan ulang)
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM equipment_status_history) THEN
    RAISE NOTICE 'equipment_status_history sudah berisi — backfill dilewati';
    RETURN;
  END IF;

  -- 7a. Status awal per equipment: status "from" di perubahan tercatat pertama, atau status sekarang
  INSERT INTO equipment_status_history (equipment_id, tag_number, status, berlaku_mulai, alasan, sumber, diterapkan, diterapkan_at, created_at)
  SELECT e.id, e.tag_number,
         coalesce((SELECT a.details->'changes'->'status_operasi'->>'from'
                     FROM activity_log a
                    WHERE a.entity_type = 'equipment' AND a.entity_id = e.id::text
                      AND a.details->'changes' ? 'status_operasi'
                    ORDER BY a.created_at LIMIT 1), e.status_operasi),
         (e.created_at AT TIME ZONE 'Asia/Jakarta')::date,
         'Status awal (backfill dari data yang ada, fase44)', 'backfill', true, now(), e.created_at
    FROM equipment e
   WHERE e.status_operasi IS NOT NULL;

  -- 7b. Perubahan yang tercatat di activity_log (form Edit). Bulk update lama tidak menyimpan id → tidak bisa dipetakan.
  INSERT INTO equipment_status_history (equipment_id, tag_number, status, status_lama, berlaku_mulai, alasan, sumber, diterapkan, diterapkan_at, user_id, user_name, created_at)
  SELECT e.id, e.tag_number,
         a.details->'changes'->'status_operasi'->>'to',
         a.details->'changes'->'status_operasi'->>'from',
         (a.created_at AT TIME ZONE 'Asia/Jakarta')::date,
         'Backfill dari activity_log (alasan tidak tercatat saat itu)', 'backfill', true, a.created_at,
         a.user_id, a.user_name, a.created_at
    FROM activity_log a
    JOIN equipment e ON e.id::text = a.entity_id
   WHERE a.entity_type = 'equipment' AND a.details->'changes' ? 'status_operasi'
     AND (a.details->'changes'->'status_operasi'->>'to') = ANY (ARRAY['Aktif','Standby','Repair','Down','Di Vendor','Rencana Disposal','Scrap','Dipindah']);
END $$;

-- ============================================================
-- CEK HASIL
-- ============================================================
-- a) Riwayat: ±345 status awal + ±37 perubahan
SELECT sumber, count(*) FROM equipment_status_history GROUP BY 1;

-- b) Status terakhir di riwayat harus sama dengan status equipment sekarang (0 baris = cocok;
--    kalau ada, berarti dulu pernah diubah tanpa tercatat — riwayatnya cukup diketahui, status tidak diubah)
SELECT e.tag_number, e.status_operasi AS status_sekarang, h.status AS status_riwayat_terakhir
FROM equipment e
JOIN LATERAL (SELECT status FROM equipment_status_history x WHERE x.equipment_id = e.id AND x.diterapkan
              ORDER BY berlaku_mulai DESC, created_at DESC LIMIT 1) h ON true
WHERE h.status IS DISTINCT FROM e.status_operasi;

-- c) VERIFIKASI HM (wajib 0 baris)
SELECT b.tag_number, b.running_hours AS hm_lama, e.running_hours AS hm_sekarang
FROM backup_hm_20261209 b LEFT JOIN equipment e ON e.id = b.id
WHERE e.id IS NULL OR b.tag_number IS DISTINCT FROM e.tag_number
   OR b.running_hours IS DISTINCT FROM e.running_hours
   OR b.last_pm_hours IS DISTINCT FROM e.last_pm_hours
   OR b.last_pm_date  IS DISTINCT FROM e.last_pm_date;
