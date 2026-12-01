import { start as startAuthSession } from "tauri-plugin-auth-session-api";
import { fetch as nativeFetch } from "@tauri-apps/plugin-http";
import { getItem, setItem, deleteItem } from "tauri-plugin-secure-keystore";

const CLIENT_ID = "992722983409-v95basvmf0b41hsctac4nga5kpcapigt.apps.googleusercontent.com";
const REDIRECT_SCHEME = "com.googleusercontent.apps.992722983409-v95basvmf0b41hsctac4nga5kpcapigt";
const REDIRECT_URI = REDIRECT_SCHEME + ":/oauth2redirect";
const TOKEN_KEY = "budgetos.google.drive.tokens.v1";
const BACKUP_NAME = "budgetos-data.json";
const DRIVE_SCOPE = "https://www.googleapis.com/auth/drive";
const EMAIL_SCOPE = "openid email";
const $ = (id) => document.getElementById(id);
let busy = false;
let skipLocalStamp = false;
let pendingConflict = null;
let pullTracking = false;
let pullStartY = 0;
let pullDistance = 0;
let lastAutoSyncAt = 0;

function status(message) {
  const el = $("bosxAuthStatus");
  if (el) el.textContent = message || "";
}
function actions() {
  let host = $("bosxDriveActions");
  if (host) return host;
  const anchor = $("bosxGoogleSignIn");
  if (!anchor) return null;
  host = document.createElement("div");
  host.id = "bosxDriveActions";
  host.style.cssText = "display:none;width:100%;max-width:330px;margin-top:12px;gap:9px;flex-direction:column";
  host.innerHTML =
    '<button type="button" class="primary" id="bosxSyncNow">Sync now</button>' +
    '<div id="bosxSyncConflict" class="bosx-sync-conflict hidden"></div>' +
    '<button type="button" class="link" id="bosxDisconnect">Disconnect Google</button>';
  anchor.insertAdjacentElement("afterend", host);
  $("bosxSyncNow").onclick = () => runTask(syncAcrossDevices);
  $("bosxDisconnect").onclick = disconnect;
  return host;
}
function setSignedIn(email) {
  const signIn = $("bosxGoogleSignIn");
  const local = $("bosxContinueLocal");
  const host = actions();
  if (signIn) signIn.style.display = email ? "none" : "flex";
  if (local) local.style.display = email ? "none" : "block";
  if (host) host.style.display = email ? "flex" : "none";
  if (email) {
    status("Connected as " + email + ". Pull down on Home or tap Sync now.");
    setHeroState("ready", "Cloud connected", "Pull down to sync your data across devices");
  } else {
    status("");
    setHeroState("local", "Cloud sync not connected", "Connect Google Drive to update your BORA data across devices");
  }
}
function randomBytes(n = 32) {
  const bytes = new Uint8Array(n);
  crypto.getRandomValues(bytes);
  return bytes;
}
function base64Url(bytes) {
  let s = "";
  bytes.forEach((b) => s += String.fromCharCode(b));
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}
async function sha256url(value) {
  return base64Url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))));
}
async function readTokens() {
  const raw = await getItem(TOKEN_KEY);
  if (!raw) return null;
  try { return JSON.parse(raw); } catch { return null; }
}
async function saveTokens(tokens) {
  await setItem(TOKEN_KEY, JSON.stringify(tokens));
}
async function request(url, init = {}) {
  const response = await nativeFetch(url, { connectTimeout: 30000, ...init });
  const body = await response.text();
  let parsed = {};
  try { parsed = body ? JSON.parse(body) : {}; } catch { parsed = { raw: body }; }
  if (!response.ok) throw new Error(parsed.error_description || parsed.error?.message || parsed.error || ("Google request failed (" + response.status + ")"));
  return parsed;
}
async function exchangeCode(code, verifier) {
  const form = new URLSearchParams({
    client_id: CLIENT_ID,
    code,
    code_verifier: verifier,
    grant_type: "authorization_code",
    redirect_uri: REDIRECT_URI
  });
  return request("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: form.toString()
  });
}
async function refreshAccess(tokens) {
  if (tokens.access_token && Date.now() < Number(tokens.expires_at || 0) - 60000) return tokens;
  if (!tokens.refresh_token) throw new Error("Google session expired. Please sign in again.");
  const form = new URLSearchParams({
    client_id: CLIENT_ID,
    refresh_token: tokens.refresh_token,
    grant_type: "refresh_token"
  });
  const refreshed = await request("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: form.toString()
  });
  const next = { ...tokens, ...refreshed, refresh_token: tokens.refresh_token, expires_at: Date.now() + Number(refreshed.expires_in || 3600) * 1000 };
  await saveTokens(next);
  return next;
}
async function api(path, tokens, init = {}) {
  const fresh = await refreshAccess(tokens);
  return request("https://www.googleapis.com/drive/v3/" + path, {
    ...init,
    headers: { ...(init.headers || {}), Authorization: "Bearer " + fresh.access_token }
  });
}
async function signIn() {
  if (busy) return;
  busy = true;
  const button = $("bosxGoogleSignIn");
  if (button) button.disabled = true;
  status("Opening secure Google sign-in…");
  try {
    const verifier = base64Url(randomBytes(48));
    const challenge = await sha256url(verifier);
    const state = base64Url(randomBytes(24));
    const authUrl = new URL("https://accounts.google.com/o/oauth2/v2/auth");
    authUrl.searchParams.set("client_id", CLIENT_ID);
    authUrl.searchParams.set("redirect_uri", REDIRECT_URI);
    authUrl.searchParams.set("response_type", "code");
    authUrl.searchParams.set("scope", EMAIL_SCOPE + " " + DRIVE_SCOPE);
    authUrl.searchParams.set("access_type", "offline");
    authUrl.searchParams.set("prompt", "consent");
    authUrl.searchParams.set("include_granted_scopes", "true");
    authUrl.searchParams.set("state", state);
    authUrl.searchParams.set("code_challenge", challenge);
    authUrl.searchParams.set("code_challenge_method", "S256");
    const callback = await startAuthSession(authUrl.toString(), REDIRECT_SCHEME, { ephemeral: false });
    const returned = new URL(callback);
    if (returned.searchParams.get("state") !== state) throw new Error("Google sign-in state check failed. Please try again.");
    const error = returned.searchParams.get("error");
    if (error) throw new Error(returned.searchParams.get("error_description") || error);
    const code = returned.searchParams.get("code");
    if (!code) throw new Error("Google did not return an authorization code.");
    const tokenResult = await exchangeCode(code, verifier);
    const tokens = { ...tokenResult, expires_at: Date.now() + Number(tokenResult.expires_in || 3600) * 1000 };
    if (!tokens.refresh_token) {
      const previous = await readTokens();
      if (previous?.refresh_token) tokens.refresh_token = previous.refresh_token;
    }
    await saveTokens(tokens);
    const user = await request("https://www.googleapis.com/oauth2/v2/userinfo", {
      headers: { Authorization: "Bearer " + tokens.access_token }
    });
    db.auth = { ...(db.auth || {}), mode: "google-drive", localOnly: false, email: user.email || "", connectedAt: new Date().toISOString() };
    persistCloudMetadata();
    setSignedIn(user.email || "Google account");
    try { await syncAcrossDevices(); } catch (syncError) { status(String(syncError?.message || syncError)); setHeroState("error", "Sync needs attention", String(syncError?.message || syncError)); }
  } catch (error) {
    const message = String(error?.message || error);
    status(message === "user_cancelled" ? "Sign-in cancelled." : message);
  } finally {
    busy = false;
    if (button) button.disabled = false;
  }
}
async function findOrCreateDriveFolder(tokens, name, parentId) {
  const parent = parentId ? "'" + parentId + "' in parents" : "'root' in parents";
  const q = encodeURIComponent("name = '" + name.replace(/'/g, "\\'") + "' and mimeType = 'application/vnd.google-apps.folder' and trashed = false and " + parent);
  const result = await api("files?q=" + q + "&spaces=drive&pageSize=20&fields=files(id,name)", tokens);
  if (result.files?.length) return result.files[0].id;
  const metadata = { name, mimeType: "application/vnd.google-apps.folder" };
  if (parentId) metadata.parents = [parentId];
  const created = await api("files?fields=id,name", tokens, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(metadata)
  });
  if (!created?.id) throw new Error("Google Drive could not create the BORA folder.");
  return created.id;
}
async function ensureBackupFolder(tokens) {
  const rootId = await findOrCreateDriveFolder(tokens, "BudgetOS", null);
  return findOrCreateDriveFolder(tokens, "Backups", rootId);
}
async function findBackup(tokens) {
  const folderId = await ensureBackupFolder(tokens);
  const q = encodeURIComponent("name = '" + BACKUP_NAME.replace(/'/g, "\\'") + "' and '" + folderId + "' in parents and trashed = false");
  const result = await api("files?q=" + q + "&spaces=drive&pageSize=20&orderBy=modifiedTime%20desc&fields=files(id,name,modifiedTime,size,parents)", tokens);
  if (result.files?.length) return result.files[0];

  // Migrate the previous iOS-only root-level backup into the shared Android/iOS location.
  const legacyQ = encodeURIComponent("name = 'BudgetOS Backup.json' and trashed = false");
  const legacyResult = await api("files?q=" + legacyQ + "&spaces=drive&pageSize=10&orderBy=modifiedTime%20desc&fields=files(id,name,modifiedTime,size,parents)", tokens);
  const legacy = legacyResult.files?.[0];
  if (!legacy) return null;
  const removeParents = (legacy.parents || []).join(",");
  const moveQuery = "addParents=" + encodeURIComponent(folderId) +
    (removeParents ? "&removeParents=" + encodeURIComponent(removeParents) : "") + "&fields=id,name,modifiedTime,size,parents";
  const moved = await api("files/" + encodeURIComponent(legacy.id) + "?" + moveQuery, tokens, {
    method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ name: BACKUP_NAME })
  });
  return moved || { ...legacy, name: BACKUP_NAME };
}
function backupSnapshot() {
  const snapshot = JSON.parse(JSON.stringify(db));
  delete snapshot.auth;
  return {
    app: "BudgetOS",
    formatVersion: 1,
    updatedAt: new Date().toISOString(),
    localChangedAt: db.auth?.localChangedAt || new Date().toISOString(),
    data: snapshot
  };
}
async function uploadBackup(tokens, existing, payload) {
  const boundary = "budgetos_" + base64Url(randomBytes(18));
  const folderId = existing ? null : await ensureBackupFolder(tokens);
  const metadata = JSON.stringify(existing
    ? { name: BACKUP_NAME, mimeType: "application/json" }
    : { name: BACKUP_NAME, mimeType: "application/json", parents: [folderId] });
  const body = "--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" + metadata +
    "\r\n--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" + JSON.stringify(payload) +
    "\r\n--" + boundary + "--";
  const endpoint = existing
    ? "https://www.googleapis.com/upload/drive/v3/files/" + encodeURIComponent(existing.id) + "?uploadType=multipart"
    : "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart";
  const fresh = await refreshAccess(tokens);
  return request(endpoint, {
    method: existing ? "PATCH" : "POST",
    headers: { Authorization: "Bearer " + fresh.access_token, "Content-Type": "multipart/related; boundary=" + boundary },
    body
  });
}
async function backupToDrive() {
  const tokens = await readTokens();
  if (!tokens) throw new Error("Please sign in with Google first.");
  setHeroState("syncing", "Syncing with Cloud...", "Uploading your latest BORA data");
  if (!db.auth?.localChangedAt) {
    db.auth = { ...(db.auth || {}), localChangedAt: new Date().toISOString() };
    persistCloudMetadata();
  }
  const existing = await findBackup(tokens);
  const payload = backupSnapshot();
  const result = await uploadBackup(tokens, existing, payload);
  db.auth = {
    ...(db.auth || {}),
    lastDriveBackupAt: new Date().toISOString(),
    lastDriveSyncAt: new Date().toISOString(),
    driveFileId: result.id || existing?.id || ""
  };
  persistCloudMetadata();
  pendingConflict = null;
  showSyncConflict();
  status("Backup complete. Your latest BORA data is saved in Google Drive.");
  setHeroState("synced", "Cloud sync complete", "Your latest data is saved in Google Drive");
  if (typeof toast === "function") toast("Google Drive backup complete");
}
async function restoreFromDrive() {
  const tokens = await readTokens();
  if (!tokens) throw new Error("Please sign in with Google first.");
  status("Looking for your BORA backup…");
  const file = await findBackup(tokens);
  if (!file) throw new Error("No BORA backup was found in this Google Drive account.");
  if (!confirm("Restore the BORA backup from " + new Date(file.modifiedTime).toLocaleString() + "? This replaces the data currently on this iPhone. Export a local backup first if you need one.")) {
    status("Restore cancelled. Your current data was not changed.");
    return;
  }
  const fresh = await refreshAccess(tokens);
  const backup = await request("https://www.googleapis.com/drive/v3/files/" + encodeURIComponent(file.id) + "?alt=media", {
    headers: { Authorization: "Bearer " + fresh.access_token }
  });
  if (backup.app !== "BudgetOS" || backup.formatVersion !== 1 || !backup.data || typeof backup.data !== "object") {
    throw new Error("The Drive file is not a supported BORA backup.");
  }
  applyRemoteBackup(backup, file);
  status("Restore complete. Your BORA data has been restored from Google Drive.");
  setHeroState("synced", "Restore complete", "Your data is now available on this iPhone");
  if (typeof toast === "function") toast("BORA restore complete");
}
async function disconnect() {
  if (!confirm("Disconnect Google Drive on this iPhone? Your local BORA data and Drive backup will not be deleted.")) return;
  await deleteItem(TOKEN_KEY);
  db.auth = { ...(db.auth || {}), mode: "local", localOnly: true, email: "", disconnectedAt: new Date().toISOString() };
  persistCloudMetadata();
  setSignedIn("");
  status("Google Drive disconnected. Your local BORA data and existing Drive backup are unchanged.");
  setHeroState("local", "Cloud sync disconnected", "Your data is still saved safely on this iPhone");
}
async function runTask(task) {
  if (busy) return;
  busy = true;
  const buttons = ["bosxSyncNow", "bosxDisconnect"].map($);
  buttons.forEach((button) => { if (button) button.disabled = true; });
  try { await task(); }
  catch (error) {
    const message = String(error?.message || error);
    status(message);
    setHeroState("error", "Sync needs attention", message);
    if (typeof toast === "function") toast("Cloud sync failed");
  } finally {
    busy = false;
    buttons.forEach((button) => { if (button) button.disabled = false; });
  }
}
function installSaveHook() {
  const original = window.saveData;
  if (typeof original !== "function" || original.__bosCloudStampHook) return;
  const wrapped = function () {
    if (!skipLocalStamp) db.auth = { ...(db.auth || {}), localChangedAt: new Date().toISOString() };
    return original.apply(this, arguments);
  };
  wrapped.__bosCloudStampHook = true;
  window.saveData = wrapped;
}
function persistCloudMetadata() {
  skipLocalStamp = true;
  try { saveData(); } finally { skipLocalStamp = false; }
}
function hasSyncData(data) {
  const value = data || {};
  return Number(value.income || 0) > 0 ||
    ["categories", "entries", "loans", "assets", "liabilities"].some((key) => Array.isArray(value[key]) && value[key].length > 0);
}
function normalizeRemoteBackup(backup) {
  if (!backup || typeof backup !== "object" || Array.isArray(backup)) {
    throw new Error("The Google Drive JSON is not a valid object.");
  }
  const data = backup.data && typeof backup.data === "object" && !Array.isArray(backup.data)
    ? backup.data
    : backup;
  if (!Array.isArray(data.categories) || !Array.isArray(data.entries)) {
    throw new Error("The Google Drive JSON is not a BORA budget export: categories or entries are missing.");
  }
  return { ...backup, app: backup.app || "BORA", formatVersion: backup.formatVersion || 1, data };
}
function validateRemoteBackup(backup) {
  normalizeRemoteBackup(backup);
}
function applyRemoteBackup(backup, file) {
  backup = normalizeRemoteBackup(backup);
  const previousAuth = db.auth || {};
  const remoteStamp = backup.localChangedAt || backup.updatedAt || file?.modifiedTime || new Date().toISOString();
  db = normalizeData(backup.data);
  db.auth = {
    ...previousAuth,
    mode: "google-drive",
    localOnly: false,
    driveFileId: file?.id || previousAuth.driveFileId || "",
    lastDriveRestoreAt: new Date().toISOString(),
    lastDriveSyncAt: new Date().toISOString(),
    localChangedAt: remoteStamp
  };
  persistCloudMetadata();
  if (typeof renderAppearance === "function") renderAppearance();
}
async function downloadDriveBackup(tokens, file) {
  const fresh = await refreshAccess(tokens);
  return request("https://www.googleapis.com/drive/v3/files/" + encodeURIComponent(file.id) + "?alt=media", {
    headers: { Authorization: "Bearer " + fresh.access_token }
  });
}
async function uploadLocalToDrive(tokens, file) {
  if (!db.auth?.localChangedAt) {
    db.auth = { ...(db.auth || {}), localChangedAt: new Date().toISOString() };
    persistCloudMetadata();
  }
  const payload = backupSnapshot();
  const result = await uploadBackup(tokens, file, payload);
  const now = new Date().toISOString();
  db.auth = { ...(db.auth || {}), mode: "google-drive", localOnly: false, driveFileId: result.id || file?.id || "", lastDriveBackupAt: now, lastDriveSyncAt: now };
  persistCloudMetadata();
  pendingConflict = null;
  showSyncConflict();
  status("Sync complete. Your latest changes are saved in Google Drive.");
  setHeroState("synced", "Cloud sync complete", "Your latest changes are available across devices");
  return { direction: "upload" };
}
async function restoreRemoteFromDrive(backup, file) {
  applyRemoteBackup(backup, file);
  pendingConflict = null;
  showSyncConflict();
  status("Sync complete. The latest Google Drive data is now on this iPhone.");
  setHeroState("synced", "Cloud sync complete", "Your data is up to date on this iPhone");
  return { direction: "restore" };
}
function showSyncConflict() {
  const host = $("bosxSyncConflict");
  if (!host) return;
  if (!pendingConflict) { host.classList.add("hidden"); host.innerHTML = ""; return; }
  host.classList.remove("hidden");
  host.innerHTML =
    '<div class="bosx-sync-conflict-title">Two versions of your data were found</div>' +
    '<p>This iPhone and Google Drive both contain changes, but their update history cannot be compared safely. Choose which copy to keep.</p>' +
    '<button type="button" class="secondary" id="bosxUseThisDevice">Use this iPhone data</button>' +
    '<button type="button" class="secondary" id="bosxUseCloudData">Use Google Drive data</button>';
  $("bosxUseThisDevice").onclick = () => runTask(() => syncAcrossDevices("upload"));
  $("bosxUseCloudData").onclick = () => runTask(() => syncAcrossDevices("restore"));
}
async function syncBudgetOSDataAcrossDevices(direction) {
  const tokens = await readTokens();
  if (!tokens) {
    setHeroState("local", "Cloud sync not connected", "Connect Google Drive to sync your data across devices");
    status("Connect your Google account to enable cloud sync.");
    openSyncPanel();
    return { direction: "local" };
  }
  setHeroState("syncing", "Syncing with Cloud...", "Updating your data across devices");
  status("Checking your latest BORA data…");
  const fresh = await refreshAccess(tokens);
  const file = await findBackup(fresh);
  if (!file) {
    if (!hasSyncData(db)) {
      setHeroState("ready", "Ready to sync", "Add your data and it will be backed up to Google Drive");
      status("No Google Drive backup exists yet. Add data or choose Back up to Google Drive.");
      return { direction: "empty" };
    }
    return uploadLocalToDrive(fresh, null);
  }
  const remote = await downloadDriveBackup(fresh, file);
  validateRemoteBackup(remote);
  if (direction === "upload") return uploadLocalToDrive(fresh, file);
  if (direction === "restore") return restoreRemoteFromDrive(remote, file);

  const localHasData = hasSyncData(db);
  const remoteHasData = hasSyncData(remote.data);
  if (!localHasData && remoteHasData) return restoreRemoteFromDrive(remote, file);
  if (localHasData && !remoteHasData) return uploadLocalToDrive(fresh, file);
  if (!localHasData && !remoteHasData) {
    const now = new Date().toISOString();
    db.auth = { ...(db.auth || {}), lastDriveSyncAt: now, driveFileId: file.id };
    persistCloudMetadata();
    setHeroState("synced", "Cloud is up to date", "No new BORA data needs syncing");
    status("Your local data and Google Drive backup are up to date.");
    return { direction: "none" };
  }

  const localStamp = Date.parse(db.auth?.localChangedAt || "");
  const remoteStamp = Date.parse(remote.localChangedAt || remote.updatedAt || file.modifiedTime || "");
  if (Number.isFinite(localStamp) && Number.isFinite(remoteStamp)) {
    if (localStamp > remoteStamp + 1500) return uploadLocalToDrive(fresh, file);
    if (remoteStamp > localStamp + 1500) return restoreRemoteFromDrive(remote, file);
    const now = new Date().toISOString();
    db.auth = { ...(db.auth || {}), lastDriveSyncAt: now, driveFileId: file.id };
    persistCloudMetadata();
    pendingConflict = null;
    showSyncConflict();
    setHeroState("synced", "Cloud is up to date", "Your data is synced across devices");
    status("Your BORA data is up to date across devices.");
    return { direction: "none" };
  }

  pendingConflict = { fileId: file.id };
  showSyncConflict();
  setHeroState("conflict", "Choose a sync version", "This iPhone and Google Drive both contain changes");
  status("Choose which copy to keep before syncing. Your current data has not been overwritten.");
  return { direction: "conflict" };
}

const JARVIS_DRIVE_MARKER = "bora.jarvis.drive.sync.v1";
const JARVIS_DRIVE_FILES = {
  memory: { name: "jarvis-memory.json", fallback: { schema_version: 1, memory_type: "budgetos_jarvis_memory", updated_at: new Date().toISOString(), preferences: [], decisions: [], goals: [], insights: [] } },
  project: { name: "budgetos-project.json", fallback: { schema_version: 1, project_name: "BudgetOS", updated_at: new Date().toISOString(), features: [], development_tasks: [], decisions: [], progress: [] } }
};
const jarvisFingerprint = value => JSON.stringify(value ?? null);
async function findJarvisDriveFile(tokens, folderId, name) {
  const q = encodeURIComponent("name = '" + name.replace(/'/g, "\\\\'") + "' and '" + folderId + "' in parents and trashed = false");
  const result = await api("files?q=" + q + "&spaces=drive&pageSize=20&orderBy=modifiedTime%20desc&fields=files(id,name,modifiedTime,version)", tokens);
  return result.files?.[0] || null;
}
async function uploadJarvisDriveFile(tokens, file, folderId, name, payload) {
  const boundary = "bora_jarvis_" + base64Url(randomBytes(18));
  const metadata = JSON.stringify(file
    ? { name, mimeType: "application/json" }
    : { name, mimeType: "application/json", parents: [folderId] });
  const body = "--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" + metadata +
    "\r\n--" + boundary + "\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n" + JSON.stringify(payload) +
    "\r\n--" + boundary + "--";
  const endpoint = file
    ? "https://www.googleapis.com/upload/drive/v3/files/" + encodeURIComponent(file.id) + "?uploadType=multipart&fields=id,modifiedTime,version"
    : "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,modifiedTime,version";
  const fresh = await refreshAccess(tokens);
  return request(endpoint, {
    method: file ? "PATCH" : "POST",
    headers: { Authorization: "Bearer " + fresh.access_token, "Content-Type": "multipart/related; boundary=" + boundary },
    body
  });
}
async function syncJarvisKnowledge(tokens) {
  const bridge = window.BudgetOSJarvisKnowledge;
  if (!bridge?.get || !bridge?.importFile) return;
  const rootId = await findOrCreateDriveFolder(tokens, "BudgetOS", null);
  const folderId = await findOrCreateDriveFolder(tokens, "Jarvis", rootId);
  let markers = {};
  try { markers = JSON.parse(localStorage.getItem(JARVIS_DRIVE_MARKER) || "{}"); } catch (_) {}
  const conflicts = [];
  for (const type of ["memory", "project"]) {
    const spec = JARVIS_DRIVE_FILES[type];
    const localState = bridge.get();
    let local = localState[type] || null;
    let file = await findJarvisDriveFile(tokens, folderId, spec.name);
    if (!file) {
      const payload = local || spec.fallback;
      const created = await uploadJarvisDriveFile(tokens, null, folderId, spec.name, payload);
      markers[type] = { local: jarvisFingerprint(payload), remote: jarvisFingerprint(payload), fileId: created.id || "" };
      continue;
    }
    const fresh = await refreshAccess(tokens);
    const remote = await request("https://www.googleapis.com/drive/v3/files/" + encodeURIComponent(file.id) + "?alt=media", {
      headers: { Authorization: "Bearer " + fresh.access_token }
    });
    const remoteFp = jarvisFingerprint(remote);
    let localFp = jarvisFingerprint(local);
    const previous = markers[type];
    let direction = "none";
    if (!local) {
      await bridge.importFile(type, new Blob([JSON.stringify(remote)], { type: "application/json" }));
      direction = "download";
    } else if (!previous) {
      const localTime = Date.parse(local.updated_at || "");
      const remoteTime = Date.parse(remote.updated_at || file.modifiedTime || "");
      if (Number.isFinite(localTime) && Number.isFinite(remoteTime) && localTime > remoteTime) {
        await uploadJarvisDriveFile(tokens, file, folderId, spec.name, local);
        direction = "upload";
      } else {
        await bridge.importFile(type, new Blob([JSON.stringify(remote)], { type: "application/json" }));
        direction = "download";
      }
    } else if (localFp !== previous.local && remoteFp !== previous.remote && localFp !== remoteFp) {
      conflicts.push(spec.name);
      continue;
    } else if (remoteFp !== previous.remote && localFp === previous.local) {
      await bridge.importFile(type, new Blob([JSON.stringify(remote)], { type: "application/json" }));
      direction = "download";
    } else if (localFp !== previous.local && remoteFp === previous.remote) {
      await uploadJarvisDriveFile(tokens, file, folderId, spec.name, local);
      direction = "upload";
    } else if (localFp !== remoteFp) {
      conflicts.push(spec.name);
      continue;
    }
    const latest = bridge.get()[type] || local;
    const latestRemote = direction === "upload" ? latest : remote;
    markers[type] = { local: jarvisFingerprint(latest), remote: jarvisFingerprint(latestRemote), fileId: file.id };
  }
  localStorage.setItem(JARVIS_DRIVE_MARKER, JSON.stringify(markers));
  if (conflicts.length) {
    status("Gemini Drive files changed both locally and in Drive. Resolve before syncing: " + conflicts.join(", "));
  } else {
    status("BORA data and Gemini memory are synced with Google Drive.");
  }
}
async function syncAcrossDevices(direction) {
  const result = await syncBudgetOSDataAcrossDevices(direction);
  const tokens = await readTokens();
  if (tokens) await syncJarvisKnowledge(tokens);
  return result;
}

function createSyncUI() {
  if (!$("bosxSyncStyles")) {
    const style = document.createElement("style");
    style.id = "bosxSyncStyles";
    style.textContent = ".bos-sync-hero{position:relative;height:224px;margin:0 -2px 16px;display:flex;flex-direction:column;align-items:center;justify-content:flex-start;overflow:hidden;text-align:center;isolation:isolate;cursor:pointer;user-select:none;-webkit-tap-highlight-color:transparent}\n.bos-sync-beam{position:absolute;top:0;left:50%;width:3px;height:79px;transform:translateX(-50%);background:linear-gradient(180deg,#d77bff00,#c14bff 24%,#e1adff 72%,#8a2bff00);box-shadow:0 0 9px #b331ff,0 0 20px #a128ff;opacity:.95}\n.bos-sync-orbit{position:absolute;top:62px;left:50%;width:158px;height:96px;transform:translateX(-50%);border:1px solid #9c4bff25;border-radius:50%;box-shadow:0 0 24px #8d2fff12,inset 0 0 20px #8d2fff0c}\n.bos-sync-orbit:before{content:\"\";position:absolute;inset:-10px 18px;border:1px solid #9c4bff20;border-radius:50%;transform:rotate(-24deg)}\n.bos-sync-orbit:after{content:\"\";position:absolute;inset:-10px 18px;border:1px solid #9c4bff18;border-radius:50%;transform:rotate(24deg)}\n.bos-sync-star{position:absolute;width:4px;height:4px;border-radius:50%;background:#d7a1ff;box-shadow:0 0 8px 3px #a32bff;z-index:2}\n.bos-sync-star.a{left:-3px;top:48px}.bos-sync-star.b{right:0;top:23px;width:3px;height:3px}.bos-sync-star.c{right:25px;bottom:2px;width:2px;height:2px}\n.bos-sync-cloud{position:absolute;top:84px;left:50%;width:138px;height:88px;transform:translateX(-50%);filter:drop-shadow(0 0 7px #b62cff) drop-shadow(0 0 18px #8d25ff66);overflow:visible}\n.bos-sync-cloud path{fill:none;stroke:#f0d4ff;stroke-width:3.6;stroke-linecap:round;stroke-linejoin:round}\n.bos-sync-copy{position:absolute;top:174px;left:8px;right:8px}\n.bos-sync-title{font-size:14px;line-height:1.35;font-weight:750;color:#fff;letter-spacing:-.01em}\n.bos-sync-subtitle{font-size:11px;line-height:1.4;color:#c2b7d2;margin-top:4px}\n.bos-sync-dots{width:88px;height:22px;border-radius:18px;background:#21163099;margin:12px auto 0;display:flex;align-items:center;justify-content:center;gap:13px}\n.bos-sync-dots i{width:9px;height:9px;border-radius:50%;background:#66408a;opacity:.75}\n.bos-sync-hero.is-syncing .bos-sync-cloud{animation:bosCloudPulse 1.8s ease-in-out infinite}\n.bos-sync-hero.is-syncing .bos-sync-orbit{animation:bosCloudOrbit 5s linear infinite}\n.bos-sync-hero.is-syncing .bos-sync-beam{animation:bosBeam 1.4s ease-in-out infinite}\n.bos-sync-hero.is-syncing .bos-sync-star{animation:bosStar 1.6s ease-in-out infinite alternate}\n.bos-sync-hero.is-syncing .bos-sync-dots i{animation:bosDot 1.05s ease-in-out infinite}\n.bos-sync-hero.is-syncing .bos-sync-dots i:nth-child(2){animation-delay:.18s}.bos-sync-hero.is-syncing .bos-sync-dots i:nth-child(3){animation-delay:.36s}\n.bos-sync-hero.is-synced .bos-sync-cloud{filter:drop-shadow(0 0 8px #bd6cff) drop-shadow(0 0 20px #9d45ff77)}\n.bos-sync-hero.is-pulling .bos-sync-cloud{transform:translateX(-50%) scale(1.06)}\n.bos-sync-hero.is-error .bos-sync-cloud{filter:drop-shadow(0 0 8px #ff6a9c)}.bos-sync-hero.is-conflict .bos-sync-cloud{filter:drop-shadow(0 0 8px #ffb45e)}\n@keyframes bosCloudPulse{0%,100%{transform:translateX(-50%) scale(1);opacity:.9}50%{transform:translateX(-50%) scale(1.065);opacity:1}}\n@keyframes bosCloudOrbit{to{transform:translateX(-50%) rotate(360deg)}}@keyframes bosBeam{0%,100%{opacity:.5;filter:brightness(.9)}50%{opacity:1;filter:brightness(1.6)}}\n@keyframes bosStar{from{opacity:.35;transform:scale(.65)}to{opacity:1;transform:scale(1.5)}}@keyframes bosDot{0%,80%,100%{opacity:.35;transform:scale(.78)}40%{opacity:1;transform:scale(1.35);background:#d78dff;box-shadow:0 0 12px #ac35ff}}\n.bosx-sync-backdrop{display:none;position:fixed;z-index:1200;inset:0;background:#05020bdc;align-items:flex-end;justify-content:center;padding:12px 12px calc(12px + env(safe-area-inset-bottom));backdrop-filter:blur(9px)}.bosx-sync-backdrop.open{display:flex}\n.bosx-sync-panel{width:min(100%,430px);max-height:88dvh;overflow:auto;border:1px solid #71419b;border-radius:24px;background:linear-gradient(145deg,#26163d,#100d1d 76%);box-shadow:0 18px 55px #000a,0 0 25px #913bff33;padding:18px;color:#f5edff}\n.bosx-sync-panel-head{display:flex;align-items:center;justify-content:space-between;gap:12px}.bosx-sync-panel-head h2{font-size:16px}\n.bosx-sync-close{width:34px;height:34px;border:1px solid #69438b;border-radius:50%;background:#ffffff0a;color:#f5e8ff;font-size:18px}\n.bosx-sync-panel p{font-size:11px;line-height:1.5;color:#c2b6d2}#bosxAuthStatus{font-size:11px;line-height:1.45;color:#e3caff;margin:10px 0;padding:10px 11px;border-radius:12px;background:#ffffff08;border:1px solid #ffffff12;overflow-wrap:anywhere}\n#bosxGoogleSignIn{display:flex;justify-content:center;align-items:center;width:100%;margin-top:12px}#bosxDriveActions{max-width:none!important}#bosxDriveActions button{width:100%;min-height:42px}\n.bosx-sync-conflict{padding:12px;margin-top:10px;border:1px solid #9c6a44;border-radius:14px;background:#432a351c}.bosx-sync-conflict-title{font-size:12px;font-weight:800;color:#ffd49b}.bosx-sync-conflict p{margin:6px 0 10px}.bosx-sync-conflict button{width:100%;margin-top:7px}.bosx-sync-settings{width:100%;text-align:left}\nhtml.no-anim .bos-sync-hero *,html.no-anim .bos-sync-hero *:before,html.no-anim .bos-sync-hero *:after{animation:none!important;transition:none!important}@media(prefers-reduced-motion:reduce){.bos-sync-hero *, .bos-sync-hero *:before, .bos-sync-hero *:after{animation:none!important;transition:none!important}}\n@media(max-width:380px){.bos-sync-hero{height:210px}.bos-sync-copy{top:168px}.bos-sync-cloud{width:128px}.bos-sync-title{font-size:13px}}";
    document.head.appendChild(style);
  }
  const home = $("home");
  if (home && !$("bosxCloudSyncHero")) {
    const hero = document.createElement("div");
    hero.id = "bosxCloudSyncHero";
    hero.className = "bos-sync-hero is-local";
    hero.setAttribute("role", "button");
    hero.setAttribute("tabindex", "0");
    hero.setAttribute("aria-label", "Cloud sync status. Tap to manage cloud sync.");
    hero.innerHTML =
      '<div class="bos-sync-beam"></div>' +
      '<div class="bos-sync-orbit"><i class="bos-sync-star a"></i><i class="bos-sync-star b"></i><i class="bos-sync-star c"></i></div>' +
      '<svg class="bos-sync-cloud" viewBox="0 0 120 86" aria-hidden="true">' +
        '<path d="M31 69h56a19 19 0 0 0 1-38 27 27 0 0 0-51-5A19 19 0 0 0 31 69Z"/>' +
        '<path d="M54 47a13 13 0 0 1 23-7l3 4m0-8-1 8-8-1M80 51a13 13 0 0 1-23 7l-3-4m0 8 1-8 8 1"/>' +
      '</svg>' +
      '<div class="bos-sync-copy"><div class="bos-sync-title" id="bosxSyncTitle">Cloud sync not connected</div>' +
      '<div class="bos-sync-subtitle" id="bosxSyncSubtitle">Connect Google Drive to update your data across devices</div>' +
      '<div class="bos-sync-dots" aria-hidden="true"><i></i><i></i><i></i></div></div>';
    const first = home.firstElementChild;
    if (first) home.insertBefore(hero, first); else home.appendChild(hero);
    hero.addEventListener("click", openSyncPanel);
    hero.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") { event.preventDefault(); openSyncPanel(); }
    });
  }
  const headerSync = document.querySelector('button[aria-label="Sync status"]');
  if (headerSync) {
    headerSync.type = "button";
    headerSync.textContent = "☁";
    headerSync.setAttribute("aria-label", "Cloud sync");
    headerSync.title = "Cloud sync";
    headerSync.onclick = openSyncPanel;
  }
  const settingsMenu = $("settingsMenu");
  if (settingsMenu && !settingsMenu.querySelector("[data-bosx-cloud-sync]")) {
    const row = document.createElement("button");
    row.type = "button";
    row.className = "menurow bosx-sync-settings";
    row.setAttribute("data-bosx-cloud-sync", "");
    row.innerHTML = '<span class="ico">☁</span><span class="grow">Cloud Sync</span><span class="tiny">Google Drive</span>›';
    row.onclick = openSyncPanel;
    settingsMenu.insertBefore(row, settingsMenu.firstChild);
  }
  if (!$("bosxAuthGate")) {
    const gate = document.createElement("div");
    gate.id = "bosxAuthGate";
    gate.className = "bosx-sync-backdrop";
    gate.innerHTML =
      '<section class="bosx-sync-panel" role="dialog" aria-modal="true" aria-labelledby="bosxSyncPanelTitle">' +
        '<div class="bosx-sync-panel-head"><h2 id="bosxSyncPanelTitle">Cloud Sync</h2><button type="button" class="bosx-sync-close" id="bosxSyncClose" aria-label="Close">×</button></div>' +
        '<p>Connect Google Drive to keep your BORA data available across your devices. Your existing local data stays on this iPhone.</p>' +
        '<div id="bosxAuthStatus" role="status" aria-live="polite"></div>' +
        '<button type="button" class="primary" id="bosxGoogleSignIn">Connect Google Drive</button>' +
        '<button type="button" class="secondary" id="bosxContinueLocal" style="width:100%;margin-top:9px">Continue with this iPhone</button>' +
      '</section>';
    document.body.appendChild(gate);
    gate.addEventListener("click", (event) => { if (event.target === gate) gate.classList.remove("open"); });
    $("bosxSyncClose").onclick = () => gate.classList.remove("open");
    $("bosxContinueLocal").onclick = () => gate.classList.remove("open");
  }
  setHeroState("local", "Cloud sync not connected", "Connect Google Drive to update your data across devices");
}
function setHeroState(state, title, subtitle) {
  const hero = $("bosxCloudSyncHero");
  if (!hero) return;
  hero.className = "bos-sync-hero is-" + state;
  if ($("bosxSyncTitle")) $("bosxSyncTitle").textContent = title || "";
  if ($("bosxSyncSubtitle")) $("bosxSyncSubtitle").textContent = subtitle || "";
}
function setupPullToSync() {
  const scroller = document.querySelector(".app");
  if (!scroller || scroller.dataset.bosPullSync === "1") return;
  scroller.dataset.bosPullSync = "1";
  scroller.addEventListener("touchstart", (event) => {
    if (!$("home")?.classList.contains("active") || scroller.scrollTop > 4 || event.touches.length !== 1) return;
    if (event.target.closest("button,a,input,select,textarea,[contenteditable='true']")) return;
    pullTracking = true;
    pullStartY = event.touches[0].clientY;
    pullDistance = 0;
  }, { passive: true });
  scroller.addEventListener("touchmove", (event) => {
    if (!pullTracking || event.touches.length !== 1) return;
    const distance = event.touches[0].clientY - pullStartY;
    if (distance < 0) { pullTracking = false; return; }
    pullDistance = Math.min(140, distance);
    if (distance > 8) setHeroState("pulling", distance >= 72 ? "Release to sync" : "Pull down to sync", "Updating your data across devices");
  }, { passive: true });
  scroller.addEventListener("touchend", () => {
    if (!pullTracking) return;
    const distance = pullDistance;
    pullTracking = false;
    pullDistance = 0;
    if (distance >= 72) runTask(syncAcrossDevices);
    else if (distance > 8) {
      if (db.auth?.mode === "google-drive") setHeroState("ready", "Cloud connected", "Pull down to sync your data across devices");
      else setHeroState("local", "Cloud sync not connected", "Connect Google Drive to update your data across devices");
    }
  }, { passive: true });
  scroller.addEventListener("touchcancel", () => { pullTracking = false; pullDistance = 0; }, { passive: true });
}
async function autoSyncIfConnected() {
  if (document.visibilityState === "hidden" || Date.now() - lastAutoSyncAt < 30000) return;
  lastAutoSyncAt = Date.now();
  const tokens = await readTokens();
  if (!tokens) return;
  await runTask(syncAcrossDevices);
}
function openSyncPanel() {
  $("bosxAuthGate")?.classList.add("open");
  status("Checking Google account…");
  readTokens().then(async (tokens) => {
    if (!tokens) { setSignedIn(""); return; }
    try {
      const fresh = await refreshAccess(tokens);
      const user = await request("https://www.googleapis.com/oauth2/v2/userinfo", {
        headers: { Authorization: "Bearer " + fresh.access_token }
      });
      setSignedIn(user.email || "Google account");
    } catch (error) {
      setSignedIn("");
      status("Your Google session needs attention. Sign in again to continue.");
      setHeroState("error", "Reconnect Google Drive", String(error?.message || error));
    }
  }).catch((error) => status(String(error?.message || error)));
}
function init() {
  installSaveHook();
  createSyncUI();
  const signIn = $("bosxGoogleSignIn");
  if (signIn) signIn.onclick = signInGoogle;
  const row = document.querySelector("[data-bosx-cloud-sync]");
  if (row) row.onclick = openSyncPanel;
  window.bosxOpenGoogleAccount = openSyncPanel;
  window.bosxDriveSyncNow = () => runTask(syncAcrossDevices);
  actions();
  setupPullToSync();

  readTokens().then(async (tokens) => {
    if (!tokens) { setSignedIn(""); return; }
    try {
      const fresh = await refreshAccess(tokens);
      const user = await request("https://www.googleapis.com/oauth2/v2/userinfo", {
        headers: { Authorization: "Bearer " + fresh.access_token }
      });
      setSignedIn(user.email || "Google account");
      await autoSyncIfConnected();
    } catch (error) {
      setSignedIn("");
      status("Your Google session needs attention. Open Cloud Sync to sign in again.");
      setHeroState("error", "Reconnect Google Drive", String(error?.message || error));
    }
  }).catch(() => {});

  window.addEventListener("online", autoSyncIfConnected);
  document.addEventListener("visibilitychange", autoSyncIfConnected);
}
function signInGoogle() { return signIn(); }
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init, { once: true });
else init();
