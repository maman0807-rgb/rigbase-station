/**
 * eRAMHoist — Robot WO Planner (Google Apps Script, akun Gmail eramhoist.wo)
 *
 * Baca email Planner "… assigned you a task" yang di-forward dari Outlook kantor,
 * ambil judul task "BUCKET_Jenis Equipment_Lokasi_ No.WO", kirim ke Supabase
 * lewat fungsi planner_wo_masuk() (fase49_planner_wo.sql).
 * Email pengingat "You have upcoming tasks due" sengaja DIABAIKAN.
 *
 * Pasang:
 *  1. script.google.com (login eramhoist.wo) → New project → tempel file ini.
 *  2. Project Settings → Script Properties → tambah PLANNER_TOKEN = (hasil SELECT di fase49).
 *  3. Jalankan tesBaca() sekali → izinkan akses Gmail → lihat Log.
 *  4. Jalankan pasangTrigger() sekali → robot jalan tiap 10 menit.
 */

const SUPABASE_URL = 'https://olmowzrlokajhniqijfq.supabase.co';
const SUPABASE_ANON_KEY = 'sb_publishable_cbkPjUGchF_PwQo5ZlM3zQ_gRl-phYL';
const PENGIRIM_FORWARD = 'rachman.abdul@pertamina.com';
const LABEL_SELESAI = 'WO-Diproses';

// Judul task: "MECHANICAL HOIST_Vibro Compactor_GNK_ 2100465132"
const POLA_JUDUL = /([A-Za-z][A-Za-z0-9 &\/.-]*?)_([^_\r\n<>]+?)_([^_\r\n<>]+?)_\s*(\d{8,12})\b/g;

function ambilWoDariEmail_() {
  const query = 'from:' + PENGIRIM_FORWARD + ' "assigned you a task" newer_than:3d';
  const threads = GmailApp.search(query, 0, 50);
  const props = PropertiesService.getScriptProperties();
  const sudah = JSON.parse(props.getProperty('MSG_DIPROSES') || '[]');
  const hasil = [];
  const msgBaru = [];

  threads.forEach(function (th) {
    th.getMessages().forEach(function (msg) {
      const id = msg.getId();
      if (sudah.indexOf(id) >= 0) return;
      const body = msg.getPlainBody() || '';
      const subjek = msg.getSubject() || '';
      // Hanya notifikasi WO baru; pengingat jatuh tempo diabaikan.
      if (!/assigned you a task/i.test(body + ' ' + subjek)) return;
      if (/upcoming tasks due|tasks? (are )?(due|late)/i.test(subjek)) return;

      const mPenugas = body.match(/([^\s\r\n*]+)\*?\s+assigned you a task/i);
      const dilihat = {};
      let m;
      POLA_JUDUL.lastIndex = 0;
      while ((m = POLA_JUDUL.exec(body)) !== null) {
        const no = m[4];
        if (dilihat[no]) continue;
        dilihat[no] = true;
        hasil.push({
          nomor_wo: no,
          judul_task: m[0].trim(),
          bucket: m[1].trim(),
          jenis_equipment: m[2].trim(),
          lokasi: m[3].trim(),
          penugas: mPenugas ? mPenugas[1] : null,
          tgl_email: msg.getDate().toISOString(),
          gmail_msg_id: id
        });
      }
      msgBaru.push({ id: id, thread: th });
    });
  });
  return { hasil: hasil, msgBaru: msgBaru, sudah: sudah };
}

/** Dijalankan trigger tiap 10 menit. */
function prosesWoPlanner() {
  const token = PropertiesService.getScriptProperties().getProperty('PLANNER_TOKEN');
  if (!token) throw new Error('PLANNER_TOKEN belum diisi di Script Properties');

  const r = ambilWoDariEmail_();
  if (r.msgBaru.length === 0) return;

  if (r.hasil.length > 0) {
    const resp = UrlFetchApp.fetch(SUPABASE_URL + '/rest/v1/rpc/planner_wo_masuk', {
      method: 'post',
      contentType: 'application/json',
      headers: { apikey: SUPABASE_ANON_KEY, Authorization: 'Bearer ' + SUPABASE_ANON_KEY },
      payload: JSON.stringify({ p_token: token, p_items: r.hasil }),
      muteHttpExceptions: true
    });
    if (resp.getResponseCode() !== 200) {
      // Jangan tandai diproses → dicoba lagi 10 menit kemudian.
      throw new Error('Supabase ' + resp.getResponseCode() + ': ' + resp.getContentText());
    }
    Logger.log('Hasil: ' + resp.getContentText());
  }

  // Tandai sudah diproses (simpan 300 ID terakhir) + beri label di Gmail.
  const label = GmailApp.getUserLabelByName(LABEL_SELESAI) || GmailApp.createLabel(LABEL_SELESAI);
  const sudah = r.sudah.concat(r.msgBaru.map(function (x) { return x.id; })).slice(-300);
  PropertiesService.getScriptProperties().setProperty('MSG_DIPROSES', JSON.stringify(sudah));
  r.msgBaru.forEach(function (x) { x.thread.addLabel(label); });
}

/** Tes tanpa mengirim apa pun: tampilkan WO yang terbaca di Log. */
function tesBaca() {
  const r = ambilWoDariEmail_();
  Logger.log('Email baru: ' + r.msgBaru.length + ', WO terbaca: ' + r.hasil.length);
  r.hasil.forEach(function (x) { Logger.log(JSON.stringify(x)); });
}

/** Jalankan sekali untuk memasang jadwal tiap 10 menit. */
function pasangTrigger() {
  ScriptApp.getProjectTriggers().forEach(function (t) {
    if (t.getHandlerFunction() === 'prosesWoPlanner') ScriptApp.deleteTrigger(t);
  });
  ScriptApp.newTrigger('prosesWoPlanner').timeBased().everyMinutes(10).create();
  Logger.log('Trigger terpasang: prosesWoPlanner tiap 10 menit');
}
