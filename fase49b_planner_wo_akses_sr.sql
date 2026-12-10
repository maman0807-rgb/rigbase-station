-- fase49b — WO Planner: Sr Mekanik ke atas (sr_mekanik, spv, sr_spv, astmen, admin) boleh
-- melengkapi WO (uraian, unit/tag equipment, status, catatan). Hapus tetap admin saja.
-- Hanya mengganti 1 policy. Aman dijalankan ulang.
DROP POLICY IF EXISTS planner_wo_update ON planner_wo;
CREATE POLICY planner_wo_update ON planner_wo FOR UPDATE TO authenticated
  USING (is_sr_mekanik_or_above()) WITH CHECK (is_sr_mekanik_or_above());
