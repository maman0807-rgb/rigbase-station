-- ============================================================
-- fase52 — List Siklus: file MDR (Manufacturer's Data Report) dari closing temuan
--
-- Latar belakang (Maman, 2026-12-28): di List Siklus sudah bisa input PDF harian
-- (temuan hasil inspeksi dari tim PI), tapi belum ada tempat untuk file MDR dari
-- closing hasil temuan. MDR ini 1 file untuk SATU SIKLUS inspeksi (bukan per temuan).
--
-- Disimpan di bucket "inspection-pdfs" yang sudah ada (sama seperti PDF Harian),
-- path tetap inspections/{id}/MDR.pdf (upload ulang = ganti file lama). Kolom baru
-- di sini cuma penanda kapan/siapa upload + nama file aslinya (buat ditampilkan),
-- bukan tempat simpan isi filenya.
--
-- Tidak perlu RLS/bucket baru: policy "inspections_update_all" (update) dan storage
-- policy inspection-pdfs yang sudah ada (fase inspection_schema.sql) sudah cukup.
-- Aman dijalankan ulang.
-- ============================================================

ALTER TABLE inspections ADD COLUMN IF NOT EXISTS mdr_filename    TEXT;
ALTER TABLE inspections ADD COLUMN IF NOT EXISTS mdr_uploaded_at TIMESTAMPTZ;
ALTER TABLE inspections ADD COLUMN IF NOT EXISTS mdr_uploaded_by UUID REFERENCES profiles(id) ON DELETE SET NULL;

-- Verifikasi:
-- SELECT column_name FROM information_schema.columns
--  WHERE table_name = 'inspections' AND column_name LIKE 'mdr_%';  -- 3 baris
