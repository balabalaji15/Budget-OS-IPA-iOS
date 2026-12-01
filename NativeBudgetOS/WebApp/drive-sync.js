import { start as startAuthSession } from "tauri-plugin-auth-session-api";
import { fetch as nativeFetch } from "@tauri-apps/plugin-http";
import { getItem, setItem, deleteItem } from "tauri-plugin-secure-keystore";

const CLIENT_ID = "992722983409-v95basvmf0b41hsctac4nga5kpcapigt.apps.googleusercontent.com";
const REDIRECT_SCHEME = "com.googleusercontent.apps.992722983409-v95basvmf0b41hsctac4nga5kpcapigt";
const REDIRECT_URI = REDIRECT_SCHEME + ":/oauth2redirect";
const TOKEN_KEY = "budgetos.google.drive.tokens.v1";
const BACKUP_NAME = "Main App Data.json";
const DRIVE_SCOPE = "https://www.googleapis.com/auth/drive.file";
const EMAIL_SCOPE = "openid email";
const $ = (id) => document.getElementById(id);
let busy = false;

function status(message) {
  const el = $("bosxAuthStatus");
  if (el) el.textContent = message || "";
}
function actions() {
  let host = $("bosxDriveActions");
  if (!host) {
    const anchor = $("bosxGoogleSignIn");
    if (!anchor) return null;
    host = document.createElement("div");
    host.id = "bosxDriveActions";
    host.style.cssText = "display:none;width:100%;max-width:330px;margin-top:12px;gap:9px;flex-direction:column";
    host.innerHTML = '<button type="button" class="primary" id="bosxBackupNow">Back up to Google Drive</button><button type="button" class="secondary" id="bosxRestoreNow">Restore from Google Drive</button><button type="button" class="link" id="bosxDisconnect">Disconnect Google</button>';
    anchor.insertAdjacentElement("afterend", host);
    $("bosxBackupNow").onclick = () => runTask(backupToDrive);
    $("bosxRestoreNow").onclick = () => runTask(restoreFromDrive);
    $("bosxDisconnect").onclick = disconnect;
  }
  return host;
}
function setSignedIn(email) {
  const signIn = $("bosxGoogleSignIn");
  const local = $("bosxContinueLocal");
  const host = actions();
  if (signIn) signIn.style.display = email ? "none" : "flex";
  if (local) local.style.display = email ? "none" : "block";
  if (host) host.style.display = email ? "flex" : "none";
  status(email ? "Connected as " + email + ". Your data stays on this device until you choose to back it up." : "");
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
    saveData();
    setSignedIn(user.email || "Google account");
    status("Connected as " + (user.email || "Google account") + ". Choose backup or restore below.");
  } catch (error) {
    const message = String(error?.message || error);
    status(message === "user_cancelled" ? "Sign-in cancelled." : message);
  } finally {
    busy = false;
    if (button) button.disabled = false;
  }
}
async function ensureBackupFolder(tokens) {
  const q = encodeURIComponent("name = 'BORA' and mimeType = 'application/vnd.google-apps.folder' and trashed = false");
  const found = await api("files?q=" + q + "&spaces=drive&pageSize=10&fields=files(id,name)", tokens);
  if (found.files?.length) return found.files[0].id;
  const created = await api("files?fields=id,name", tokens, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ name: "BORA", mimeType: "application/vnd.google-apps.folder" })
  });
  if (!created.id) throw new Error("Google Drive could not create the BORA backup folder.");
  return created.id;
}
async function findBackup(tokens) {
  const folderId = await ensureBackupFolder(tokens);
  const q = encodeURIComponent("name = '" + BACKUP_NAME.replace(/'/g, "\\'") + "' and '" + folderId + "' in parents and trashed = false");
  const result = await api("files?q=" + q + "&spaces=drive&pageSize=20&orderBy=modifiedTime%20desc&fields=files(id,name,modifiedTime,size)", tokens);
  return result.files?.[0] || null;
}
function backupSnapshot() {
  const snapshot = JSON.parse(JSON.stringify(db));
  delete snapshot.auth;
  return { app: "BudgetOS", formatVersion: 1, updatedAt: new Date().toISOString(), data: snapshot };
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
  status("Preparing a secure backup…");
  const existing = await findBackup(tokens);
  const result = await uploadBackup(tokens, existing, backupSnapshot());
  db.auth = { ...(db.auth || {}), lastDriveBackupAt: new Date().toISOString(), driveFileId: result.id || existing?.id || "" };
  saveData();
  status("Backup complete. Your latest BudgetOS data is saved in Google Drive.");
  if (typeof toast === "function") toast("Google Drive backup complete");
}
async function restoreFromDrive() {
  const tokens = await readTokens();
  if (!tokens) throw new Error("Please sign in with Google first.");
  status("Looking for your BudgetOS backup…");
  const file = await findBackup(tokens);
  if (!file) throw new Error("No BudgetOS backup was found in this Google Drive account.");
  if (!confirm("Restore the BudgetOS backup from " + new Date(file.modifiedTime).toLocaleString() + "? This replaces the data currently on this iPhone. Export a local backup first if you need one.")) {
    status("Restore cancelled. Your current data was not changed.");
    return;
  }
  const fresh = await refreshAccess(tokens);
  const backup = await request("https://www.googleapis.com/drive/v3/files/" + encodeURIComponent(file.id) + "?alt=media", {
    headers: { Authorization: "Bearer " + fresh.access_token }
  });
  if (backup.app !== "BudgetOS" || backup.formatVersion !== 1 || !backup.data || typeof backup.data !== "object") {
    throw new Error("The Drive file is not a supported BudgetOS backup.");
  }
  const auth = db.auth || {};
  db = { ...backup.data, auth: { ...auth, mode: "google-drive", localOnly: false, driveFileId: file.id, lastDriveRestoreAt: new Date().toISOString() } };
  saveData();
  status("Restore complete. BudgetOS will reload with the restored data.");
  if (typeof toast === "function") toast("BudgetOS restore complete");
  setTimeout(() => location.reload(), 900);
}
async function disconnect() {
  if (!confirm("Disconnect Google Drive on this iPhone? Your local BudgetOS data and Drive backup will not be deleted.")) return;
  await deleteItem(TOKEN_KEY);
  db.auth = { ...(db.auth || {}), mode: "local", localOnly: true, email: "", disconnectedAt: new Date().toISOString() };
  saveData();
  setSignedIn("");
  status("Google Drive disconnected. Your local data and existing Drive backup are unchanged.");
}
async function runTask(task) {
  if (busy) return;
  busy = true;
  const buttons = ["bosxBackupNow", "bosxRestoreNow", "bosxDisconnect"].map($);
  buttons.forEach((b) => { if (b) b.disabled = true; });
  try { await task(); }
  catch (error) { status(String(error?.message || error)); }
  finally { busy = false; buttons.forEach((b) => { if (b) b.disabled = false; }); }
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
    } catch {
      setSignedIn("");
      status("Your Google session needs to be refreshed. Sign in again to continue.");
    }
  }).catch((error) => status(String(error?.message || error)));
}
function init() {
  const signIn = $("bosxGoogleSignIn");
  if (signIn) signIn.onclick = signInGoogle;
  const row = document.querySelector("[data-bosx-cloud-sync]");
  if (row) row.onclick = openSyncPanel;
  window.bosxOpenGoogleAccount = openSyncPanel;
  actions();
  readTokens().then(async (tokens) => {
    if (!tokens) return;
    try {
      const fresh = await refreshAccess(tokens);
      const user = await request("https://www.googleapis.com/oauth2/v2/userinfo", {
        headers: { Authorization: "Bearer " + fresh.access_token }
      });
      setSignedIn(user.email || "Google account");
    } catch { /* Keep local mode until the user opens Settings and signs in again. */ }
  }).catch(() => {});
}
function signInGoogle() { return signIn(); }
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init, { once: true });
else init();
