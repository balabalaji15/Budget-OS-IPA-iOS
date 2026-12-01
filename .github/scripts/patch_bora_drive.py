#!/usr/bin/env python3
"""Patch BORA Drive sync to use one Gemini-editable main file and dated backups."""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[2]
drive = root / "drive-sync.js"
source = drive.read_text(encoding="utf-8")

source = source.replace('const TOKEN_KEY = "budgetos.google.drive.tokens.v1";', 'const TOKEN_KEY = "bora.google.drive.tokens.v1";')
source = source.replace('const BACKUP_NAME = "budgetos-data.json";', 'const MAIN_FILE_NAME = "Main App Data.json";')
source = source.replace('const DRIVE_SCOPE = "https://www.googleapis.com/auth/drive.file";', 'const DRIVE_SCOPE = "https://www.googleapis.com/auth/drive";')

def replace_region(text, start, end, replacement):
    a = text.find(start)
    b = text.find(end, a + len(start)) if a >= 0 else -1
    if a < 0 or b < 0:
        raise SystemExit("Could not find patch region: " + start)
    return text[:a] + replacement + text[b:]

drive_helpers = r"""
async function findOrCreateDriveFolder(tokens, name, parentId) {
  const parent = parentId ? "'" + parentId + "' in parents" : "'root' in parents";
  const q = encodeURIComponent("name = '" + name.replace(/'/g, "\\'") + "' and mimeType = 'application/vnd.google-apps.folder' and trashed = false and " + parent);
  const result = await api("files?q=" + q + "&spaces=drive&pageSize=100&fields=files(id,name)", tokens);
  if (result.files?.length) return result.files[0].id;
  const metadata = { name, mimeType: "application/vnd.google-apps.folder" };
  if (parentId) metadata.parents = [parentId];
  const created = await api("files?fields=id,name", tokens, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(metadata) });
  if (!created?.id) throw new Error("Google Drive could not create the BORA folder.");
  return created.id;
}
async function ensureBoraFolder(tokens) {
  return findOrCreateDriveFolder(tokens, "BORA", null);
}
async function ensureBackupFolder(tokens, date = new Date()) {
  const rootId = await ensureBoraFolder(tokens);
  const backupsId = await findOrCreateDriveFolder(tokens, "Backups", rootId);
  const day = date.getFullYear() + "-" + String(date.getMonth() + 1).padStart(2, "0") + "-" + String(date.getDate()).padStart(2, "0");
  return findOrCreateDriveFolder(tokens, day, backupsId);
}
async function findMainFile(tokens) {
  const folderId = await ensureBoraFolder(tokens);
  const q = encodeURIComponent("name = '" + MAIN_FILE_NAME + "' and '" + folderId + "' in parents and trashed = false");
  const result = await api("files?q=" + q + "&spaces=drive&pageSize=20&orderBy=modifiedTime desc&fields=files(id,name,modifiedTime,size,parents)", tokens);
  return result.files?.[0] || null;
}
async function findBackup(tokens) { return findMainFile(tokens); }
function plainBoraData(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("The BORA Drive file must contain a JSON object.");
  const data = value.data && typeof value.data === "object" && !Array.isArray(value.data) ? value.data : value;
  if (!Array.isArray(data.categories) || !Array.isArray(data.entries)) {
    throw new Error("Main App Data.json must contain BORA categories and entries. Keep the existing JSON structure when editing it in Gemini.");
  }
  return data;
}
function backupSnapshot() {
  const snapshot = JSON.parse(JSON.stringify(db));
  delete snapshot.auth;
  return { app: "BORA", schemaVersion: 1, updatedAt: new Date().toISOString(), localChangedAt: db.auth?.localChangedAt || new Date().toISOString(), data: snapshot };
}
async function uploadBackup(tokens, existing, payload) {
  const folderId = await ensureBoraFolder(tokens);
  const boundary = "bora_" + base64Url(randomBytes(18));
  const metadata = JSON.stringify(existing
    ? { name: MAIN_FILE_NAME, mimeType: "application/json" }
    : { name: MAIN_FILE_NAME, mimeType: "application/json", parents: [folderId] });
  const body = "--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" + metadata +
    "\r\n--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" + JSON.stringify(payload) +
    "\r\n--" + boundary + "--";
  const endpoint = existing
    ? "https://www.googleapis.com/upload/drive/v3/files/" + encodeURIComponent(existing.id) + "?uploadType=multipart&fields=id,name,modifiedTime"
    : "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name,modifiedTime";
  const fresh = await refreshAccess(tokens);
  return request(endpoint, { method: existing ? "PATCH" : "POST", headers: { Authorization: "Bearer " + fresh.access_token, "Content-Type": "multipart/related; boundary=" + boundary }, body });
}
async function createDatedBackup(tokens, mainFile) {
  if (!mainFile?.id) return null;
  const current = await downloadDriveBackup(tokens, mainFile);
  const now = new Date();
  const folderId = await ensureBackupFolder(tokens, now);
  const pad = n => String(n).padStart(2, "0");
  const fileName = "BORA-Backup-" + pad(now.getHours()) + "-" + pad(now.getMinutes()) + "-" + pad(now.getSeconds()) + ".json";
  const boundary = "bora_backup_" + base64Url(randomBytes(18));
  const metadata = JSON.stringify({ name: fileName, mimeType: "application/json", parents: [folderId] });
  const body = "--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" + metadata +
    "\r\n--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" + JSON.stringify(current) +
    "\r\n--" + boundary + "--";
  const fresh = await refreshAccess(tokens);
  return request("https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name,modifiedTime", {
    method: "POST", headers: { Authorization: "Bearer " + fresh.access_token, "Content-Type": "multipart/related; boundary=" + boundary }, body
  });
}
async function listDatedBackups(tokens) {
  const rootId = await ensureBoraFolder(tokens);
  const backupsId = await findOrCreateDriveFolder(tokens, "Backups", rootId);
  const q = encodeURIComponent("mimeType = 'application/vnd.google-apps.folder' and '" + backupsId + "' in parents and trashed = false");
  const folders = await api("files?q=" + q + "&spaces=drive&pageSize=100&orderBy=name desc&fields=files(id,name)", tokens);
  const all = [];
  for (const folder of (folders.files || [])) {
    const fq = encodeURIComponent("'" + folder.id + "' in parents and trashed = false");
    const files = await api("files?q=" + fq + "&spaces=drive&pageSize=100&orderBy=name desc&fields=files(id,name,modifiedTime,size)", tokens);
    for (const file of (files.files || [])) all.push({ ...file, backupDate: folder.name });
  }
  return all.sort((a, b) => (b.backupDate + b.name).localeCompare(a.backupDate + a.name));
}
"""
source = replace_region(source, "async function ensureBackupFolder(tokens) {", "async function backupToDrive() {", drive_helpers + "\n")

# Remove the former separate Jarvis JSON files: Gemini and BORA now share the one main file.
source = replace_region(source, "const JARVIS_DRIVE_MARKER =", "async function syncAcrossDevices(direction)", "")

# Raw Gemini JSON and BORA's own wrapped JSON are both accepted.
source = re.sub(
    r'function normalizeRemoteBackup\(backup\) \{.*?\n\}',
    '''function normalizeRemoteBackup(backup) {
  const data = plainBoraData(backup);
  return { ...(backup && typeof backup === "object" ? backup : {}), app: "BORA", formatVersion: 1,
    updatedAt: backup.updatedAt || backup.updated_at || new Date().toISOString(), data };
}''',
    source, count=1, flags=re.S
)
source = source.replace('if (backup.app !== "BudgetOS" || backup.formatVersion !== 1 || !backup.data || typeof backup.data !== "object") {\n    throw new Error("The Drive file is not a supported BORA backup.");\n  }\n  applyRemoteBackup(backup, file);',
'''backup = normalizeRemoteBackup(backup);
  applyRemoteBackup(backup, file);''')
source = source.replace('const rootId = await findOrCreateDriveFolder(tokens, "BudgetOS", null);', 'const rootId = await findOrCreateDriveFolder(tokens, "BORA", null);')
source = source.replace('name: "jarvis-memory.json"', 'name: "jarvis-memory.json"')
# Remove the separate legacy Gemini folder/file path: Gemini JSON data belongs in the one main data file.
source = source.replace('const tokens = await readTokens();\n  if (tokens) await syncJarvisKnowledge(tokens);', 'const tokens = await readTokens();')
source = source.replace('status("Backup complete. Your latest BORA data is saved in Google Drive.");', 'status("Main App Data.json updated in Google Drive.");')

# Snapshot the previous main file before every replacement. Only the single main file is updated.
source = source.replace('const result = await uploadBackup(tokens, existing, payload);',
'''if (existing) await createDatedBackup(tokens, existing);
  const result = await uploadBackup(tokens, existing, payload);''')
source = source.replace('const result = await uploadBackup(tokens, file, payload);',
'''if (file) await createDatedBackup(tokens, file);
  const result = await uploadBackup(tokens, file, payload);''')

# Replace the old separate Jarvis sync call in the public sync path.
source = source.replace('const tokens = await readTokens();\n  if (tokens) await syncJarvisKnowledge(tokens);\n  return result;', 'return result;')

# Expose backup history and restore actions; selected backup becomes the new main data.
history_code = r"""
async function showBackupHistory() {
  const tokens = await readTokens();
  if (!tokens) throw new Error("Connect Google Drive first.");
  const backups = await listDatedBackups(tokens);
  const old = $("bosxBackupHistory");
  if (old) old.remove();
  const modal = document.createElement("div");
  modal.id = "bosxBackupHistory";
  modal.style.cssText = "position:fixed;inset:0;z-index:1400;background:#000b;display:flex;align-items:flex-end;justify-content:center;padding:12px";
  modal.innerHTML = '<div style="width:min(100%,430px);max-height:82dvh;overflow:auto;background:#171429;border:1px solid #65418a;border-radius:20px;padding:16px;color:#fff"><div style="display:flex;justify-content:space-between;align-items:center"><b>BORA Backup History</b><button id="bosxBackupClose" class="secondary">Close</button></div><p style="font-size:11px;color:#bdb1cf">Choose a dated backup to restore. It will replace Main App Data.json after a safety copy is created.</p><div id="bosxBackupList"></div></div>';
  document.body.appendChild(modal);
  $("bosxBackupClose").onclick = () => modal.remove();
  const list = $("bosxBackupList");
  if (!backups.length) { list.textContent = "No dated backups found yet."; return; }
  for (const item of backups) {
    const button = document.createElement("button");
    button.className = "secondary";
    button.style.cssText = "display:block;width:100%;text-align:left;margin:7px 0;padding:12px";
    button.textContent = item.backupDate + " · " + item.name;
    button.onclick = () => runTask(() => restoreSelectedBackup(item, modal));
    list.appendChild(button);
  }
}
async function restoreSelectedBackup(item, modal) {
  if (!confirm("Restore " + item.backupDate + " / " + item.name + "? This replaces the current BORA data on this device and the Drive main file.")) return;
  const tokens = await readTokens();
  const main = await findMainFile(tokens);
  if (main) await createDatedBackup(tokens, main);
  const fresh = await refreshAccess(tokens);
  const selected = await request("https://www.googleapis.com/drive/v3/files/" + encodeURIComponent(item.id) + "?alt=media", { headers: { Authorization: "Bearer " + fresh.access_token } });
  const normalized = normalizeRemoteBackup(selected);
  const result = await uploadBackup(fresh, main, normalized);
  applyRemoteBackup(normalized, { id: result.id || main?.id || "" });
  modal?.remove();
  status("Selected backup restored and promoted to Main App Data.json.");
  setHeroState("synced", "Backup restored", "Main App Data.json now contains the selected backup");
}
"""
if "async function showBackupHistory()" not in source:
    source = source.replace("async function runTask(task) {", history_code + "\nasync function runTask(task) {", 1)
source = source.replace(
    'host.innerHTML =\n    \'<button type="button" class="primary" id="bosxSyncNow">Sync now</button>\' +',
    'host.innerHTML =\n    \'<button type="button" class="primary" id="bosxSyncNow">Sync now</button>\' +\n    \'<button type="button" class="secondary" id="bosxBackupHistoryButton">Backup history</button>\' +'
)
source = source.replace('$("bosxSyncNow").onclick = () => runTask(syncAcrossDevices);', '$("bosxSyncNow").onclick = () => runTask(syncAcrossDevices);\n  $("bosxBackupHistoryButton").onclick = () => runTask(showBackupHistory);')
source = source.replace('const remote = await downloadDriveBackup(fresh, file);\n  validateRemoteBackup(remote);',
                      'const remote = normalizeRemoteBackup(await downloadDriveBackup(fresh, file));\\n  validateRemoteBackup(remote);')

# Ensure BORA's folder name is used in all folder creation and labels.
source = source.replace('"BudgetOS", null', '"BORA", null')
source = source.replace('BudgetOS backup', 'BORA main data')
source = source.replace('BudgetOS data', 'BORA data')
source = source.replace('BudgetOS Backup', 'BORA Backup')

drive.write_text(source, encoding="utf-8")
print("Patched iOS BORA Drive structure: BORA/Main App Data.json + dated BORA/Backups/YYYY-MM-DD backups.")
