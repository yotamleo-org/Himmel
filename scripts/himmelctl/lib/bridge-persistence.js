'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { which } = require('./helpers.js');
const provLib = require('./provenance.js');

const SYSTEMD_UNIT_NAME = 'telegram-bridge.service';
const SYSTEMD_USER_UNIT_DIR = process.env.HIMMELCTL_SYSTEMD_USER_UNIT_DIR
  || path.join(os.homedir(), '.config', 'systemd', 'user');

const TEMPLATE_PATH = path.join(__dirname, '..', '..', 'telegram', 'systemd', SYSTEMD_UNIT_NAME);
const UNIT_PATH = path.join(SYSTEMD_USER_UNIT_DIR, SYSTEMD_UNIT_NAME);

function haveSystemctl() { return Boolean(which('systemctl')); }
function haveLoginctl() { return Boolean(which('loginctl')); }

function partialFail(actionsSoFar, detail) {
  return { ok: false, partial: true, actions: actionsSoFar, detail };
}

function systemdPercentEscape(s) {
  return s.replace(/%/g, '%%');
}

function systemdQuoteEscape(percentEscaped) {
  return `"${percentEscaped.replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;
}

function hasUnitFileNewline(s) {
  return /[\r\n]/.test(s);
}

function provRow(recArgs) {
  try {
    provLib.provRecord(recArgs);
  } catch (e) {
    console.error(`himmelctl: WARN: provenance ledger not updated (${e.message})`);
  }
}

function installSystemdUnit({ repoRoot, dryRun } = {}) {
  if (!repoRoot) return { ok: false, actions: [], detail: 'installSystemdUnit: repoRoot is required' };
  if (hasUnitFileNewline(repoRoot)) {
    return {
      ok: false,
      actions: [],
      detail: `installSystemdUnit: repoRoot contains a CR or LF character — refusing to render it into ${SYSTEMD_UNIT_NAME} (a newline would create additional, unintended unit directives, not just a corrupted string): ${JSON.stringify(repoRoot)}`,
    };
  }

  let template;
  try {
    template = fs.readFileSync(TEMPLATE_PATH, 'utf8');
  } catch (e) {
    return { ok: false, actions: [], detail: `template not found at ${TEMPLATE_PATH}: ${e.message}` };
  }
  const percentEscaped = systemdPercentEscape(repoRoot);
  const quoted = systemdQuoteEscape(percentEscaped);
  const rendered = template
    .split('\n')
    .map((line) => {
      if (line.startsWith('WorkingDirectory=')) return line.split('@HIMMEL_REPO@').join(percentEscaped);
      if (line.startsWith('Environment=') || line.startsWith('ExecStart=') || line.startsWith('ExecStop=')) {
        return line.split('@HIMMEL_REPO@').join(quoted);
      }
      return line;
    })
    .join('\n');

  const actions = [
    `write ${UNIT_PATH}`,
    'systemctl --user daemon-reload',
    `systemctl --user enable --now ${SYSTEMD_UNIT_NAME}`,
  ];
  if (dryRun) {
    return { ok: true, actions, detail: `dry-run: would install ${SYSTEMD_UNIT_NAME} at ${UNIT_PATH} with @HIMMEL_REPO@ -> ${repoRoot}` };
  }

  if (!haveSystemctl()) {
    return { ok: false, actions: [], detail: `'systemctl' not found on PATH — not a systemd/Linux host; ${SYSTEMD_UNIT_NAME} was NOT installed` };
  }

  let unitPre = ['create', '--pre-absent'];
  try {
    if (fs.existsSync(UNIT_PATH)) unitPre = ['replace', '--pre-text', fs.readFileSync(UNIT_PATH, 'utf8'), '--backup'];
  } catch (e) {
    unitPre = null;
    console.error(`himmelctl: WARN: provenance pre-state of ${UNIT_PATH} unreadable (${e.message}) — not recording the unit file`);
  }
  let lingerPre = null;
  try { lingerPre = lingerEnabled({ user: os.userInfo().username }); } catch (_e) { lingerPre = null; }

  try {
    fs.mkdirSync(SYSTEMD_USER_UNIT_DIR, { recursive: true });
    const tmp = `${UNIT_PATH}.tmp-${process.pid}`;
    fs.writeFileSync(tmp, rendered, 'utf8');
    fs.renameSync(tmp, UNIT_PATH);
  } catch (e) {
    return { ok: false, actions: [], detail: `failed to write ${UNIT_PATH}: ${e.message}` };
  }
  if (unitPre) provRow([unitPre[0], 'file', UNIT_PATH,...unitPre.slice(1), '--post-file', UNIT_PATH, '--scope', 'user', '--class', 'code']);

  const reload = spawnSync('systemctl', ['--user', 'daemon-reload'], { encoding: 'utf8' });
  if (reload.status !== 0) {
    return partialFail(
      [`write ${UNIT_PATH}`],
      `unit file IS written at ${UNIT_PATH}, but systemctl --user daemon-reload failed (rc=${reload.status}): ${(reload.stderr || '').trim()} — systemd does not know about it yet. Remediation: fix the reload error and re-run install (or run 'systemctl --user daemon-reload' manually), or uninstall to remove the file.`
    );
  }
  const enable = spawnSync('systemctl', ['--user', 'enable', '--now', SYSTEMD_UNIT_NAME], { encoding: 'utf8' });
  if (enable.status !== 0) {
    const stillEnabled = spawnSync('systemctl', ['--user', 'is-enabled', SYSTEMD_UNIT_NAME], { encoding: 'utf8' });
    const enabledNow = stillEnabled.status === 0;
    return partialFail(
      [`write ${UNIT_PATH}`, 'systemctl --user daemon-reload'],
      enabledNow
        ? `systemctl --user enable --now ${SYSTEMD_UNIT_NAME} failed to START (rc=${enable.status}): ${(enable.stderr || '').trim()} — but the unit file IS written, systemd IS reloaded, and the unit IS now enabled (will start at next boot); it is NOT running now. Remediation: 'systemctl --user status ${SYSTEMD_UNIT_NAME}' / 'journalctl --user -u ${SYSTEMD_UNIT_NAME}' to diagnose, then 'systemctl --user start ${SYSTEMD_UNIT_NAME}' once fixed.`
        : `unit file IS written at ${UNIT_PATH} and systemd IS reloaded, but systemctl --user enable --now ${SYSTEMD_UNIT_NAME} failed (rc=${enable.status}): ${(enable.stderr || '').trim()} — the unit is NOT enabled and NOT running. Remediation: fix the enable error and re-run install, or uninstall to remove the file.`
    );
  }
  provRow(['register', 'unit', '-', '--unit', SYSTEMD_UNIT_NAME, '--scope', 'user', '--class', 'code',
    '--field', `linger_preexisted=${JSON.stringify(lingerPre)}`]);
  return { ok: true, actions, detail: `${SYSTEMD_UNIT_NAME} installed at ${UNIT_PATH}, enabled and started` };
}

function uninstallSystemdUnit({ dryRun } = {}) {
  const actions = [
    `systemctl --user disable --now ${SYSTEMD_UNIT_NAME}`,
    `remove ${UNIT_PATH}`,
    'systemctl --user daemon-reload',
  ];
  if (dryRun) {
    return { ok: true, actions, detail: `dry-run: would disable+stop ${SYSTEMD_UNIT_NAME}, remove ${UNIT_PATH}, and reload the systemd user daemon` };
  }

  if (!haveSystemctl()) {
    return { ok: false, actions: [], detail: `'systemctl' not found on PATH — not a systemd/Linux host; nothing to uninstall` };
  }

  if (!fs.existsSync(UNIT_PATH)) {
    const show = spawnSync('systemctl', ['--user', 'show', SYSTEMD_UNIT_NAME, '--property=LoadState'], { encoding: 'utf8' });
    const loadState = show.status === 0 ? (/^LoadState=(.*)$/m.exec(show.stdout || '') || [])[1] : null;
    if (loadState === 'not-found') {
      return { ok: true, actions: [], detail: `${UNIT_PATH} already absent and systemd reports LoadState=not-found for ${SYSTEMD_UNIT_NAME} — nothing to uninstall` };
    }
  }

  const disable = spawnSync('systemctl', ['--user', 'disable', '--now', SYSTEMD_UNIT_NAME], { encoding: 'utf8' });
  if (disable.status !== 0) {
    return {
      ok: false,
      actions: [],
      detail: `systemctl --user disable --now ${SYSTEMD_UNIT_NAME} failed (rc=${disable.status}): ${(disable.stderr || '').trim()} — refusing to remove ${UNIT_PATH} while the unit may still be running`,
    };
  }

  let removed = false;
  try {
    if (fs.existsSync(UNIT_PATH)) {
      fs.unlinkSync(UNIT_PATH);
      removed = true;
    }
  } catch (e) {
    return partialFail(
      [`systemctl --user disable --now ${SYSTEMD_UNIT_NAME}`],
      `systemctl --user disable --now ${SYSTEMD_UNIT_NAME} succeeded, but failed to remove ${UNIT_PATH}: ${e.message} — the unit IS disabled/stopped; the file is still on disk.`
    );
  }

  const reload = spawnSync('systemctl', ['--user', 'daemon-reload'], { encoding: 'utf8' });
  if (reload.status !== 0) {
    return partialFail(
      [`systemctl --user disable --now ${SYSTEMD_UNIT_NAME}`, `remove ${UNIT_PATH}`],
      `systemctl --user disable --now ${SYSTEMD_UNIT_NAME} succeeded; unit file ${removed ? 'removed' : 'was already absent'} at ${UNIT_PATH}, but systemctl --user daemon-reload failed (rc=${reload.status}): ${(reload.stderr || '').trim()} — systemd may still list the removed unit until a reload succeeds`
    );
  }
  return {
    ok: true,
    actions,
    detail: `systemctl --user disable --now rc=0; unit file ${removed ? 'removed' : 'was already absent'} at ${UNIT_PATH}; daemon-reload rc=0`,
  };
}

function enableLinger({ user, dryRun } = {}) {
  if (!user) return { ok: false, actions: [], detail: 'enableLinger: user is required' };
  const actions = [`loginctl enable-linger ${user}`];
  if (dryRun) {
    return { ok: true, actions, detail: `dry-run: would run loginctl enable-linger ${user}` };
  }
  if (!haveLoginctl()) {
    return { ok: false, actions: [], detail: `'loginctl' not found on PATH — not a systemd/Linux host; linger was NOT enabled for ${user}` };
  }
  const r = spawnSync('loginctl', ['enable-linger', user], { encoding: 'utf8' });
  if (r.status !== 0) {
    return { ok: false, actions: [], detail: `loginctl enable-linger ${user} failed (rc=${r.status}): ${(r.stderr || '').trim()}` };
  }
  return { ok: true, actions, detail: `linger enabled for ${user}` };
}

function lingerEnabled({ user } = {}) {
  if (!user) return null;
  if (!haveLoginctl()) return null;
  const r = spawnSync('loginctl', ['show-user', user, '--property=Linger'], { encoding: 'utf8' });
  if (r.status !== 0) return null;
  const out = (r.stdout || '').trim();
  if (/(^|=)yes$/i.test(out)) return true;
  if (/(^|=)no$/i.test(out)) return false;
  return null;
}

function systemdUnitInstalled() {
  const fileExists = fs.existsSync(UNIT_PATH);
  let enabled = null;
  if (haveSystemctl()) {
    const r = spawnSync('systemctl', ['--user', 'is-enabled', SYSTEMD_UNIT_NAME], { encoding: 'utf8' });
    if (r.status === 0) enabled = true;
    else if (r.status === 1) enabled = false;
  }
  return { fileExists, enabled, unitPath: UNIT_PATH };
}

const LAUNCHD_LABEL = 'com.himmel.telegram-bridge';
const LAUNCHD_TEMPLATE_PATH = path.join(__dirname, '..', '..', 'telegram', 'launchd', `${LAUNCHD_LABEL}.plist`);

function launchAgentsDir() {
  return process.env.HIMMELCTL_LAUNCH_AGENTS_DIR || path.join(os.homedir(), 'Library', 'LaunchAgents');
}
function launchAgentPath() { return path.join(launchAgentsDir(), `${LAUNCHD_LABEL}.plist`); }
function haveLaunchctl() { return Boolean(which('launchctl')); }
function launchDomain() { return `gui/${process.getuid ? process.getuid() : 0}`; }

function xmlEscape(s) {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function lintPlist(file) {
  if (!which('plutil')) return { ok: true };
  const r = spawnSync('plutil', ['-lint', file], { encoding: 'utf8' });
  if (r.error || r.status === 0) return { ok: true };
  return { ok: false, out: `${r.stdout || ''}${r.stderr || ''}`.trim() };
}

function launchAgentLoaded() {
  if (!haveLaunchctl()) return null;
  const r = spawnSync('launchctl', ['print', `${launchDomain()}/${LAUNCHD_LABEL}`], { encoding: 'utf8' });
  if (r.error) return null;
  return r.status === 0;
}

function launchAgentInstalled() {
  return { fileExists: fs.existsSync(launchAgentPath()), loaded: launchAgentLoaded(), plistPath: launchAgentPath() };
}

function installLaunchAgent({ repoRoot, dryRun } = {}) {
  if (!repoRoot) return { ok: false, actions: [], detail: 'installLaunchAgent: repoRoot is required' };
  if (hasUnitFileNewline(repoRoot)) {
    return {
      ok: false,
      actions: [],
      detail: `installLaunchAgent: repoRoot contains a CR or LF character — refusing to render it into ${LAUNCHD_LABEL}.plist: ${JSON.stringify(repoRoot)}`,
    };
  }
  let template;
  try {
    template = fs.readFileSync(LAUNCHD_TEMPLATE_PATH, 'utf8');
  } catch (e) {
    return { ok: false, actions: [], detail: `template not found at ${LAUNCHD_TEMPLATE_PATH}: ${e.message}` };
  }
  const plistPath = launchAgentPath();
  const domain = launchDomain();
  const rendered = template.split('@HIMMEL_REPO@').join(xmlEscape(repoRoot)).split('@HOME@').join(xmlEscape(os.homedir()));
  const actions = [`write ${plistPath}`, `launchctl bootstrap ${domain} ${plistPath}`]; // t13b-ok: dry-run text; the bridge LaunchAgent is opt-in via himmelctl bridge enable
  if (dryRun) {
    return { ok: true, actions, detail: `dry-run: would install ${LAUNCHD_LABEL}.plist at ${plistPath} with @HIMMEL_REPO@ -> ${repoRoot}` };
  }
  if (!haveLaunchctl()) {
    return { ok: false, actions: [], detail: `'launchctl' not found on PATH — not a macOS host; ${LAUNCHD_LABEL} was NOT installed` };
  }

  const stage = `${plistPath}.install`;
  try {
    fs.mkdirSync(path.dirname(plistPath), { recursive: true });
    fs.mkdirSync(stage, { mode: 0o700 });
  } catch (e) {
    return { ok: false, actions: [], detail: `Cannot stage a replacement in ${stage}. ${e.message}. Check for another installer. If none is running, save any file named previous in that folder, then remove the folder and run bridge enable again.` };
  }
  const backup = path.join(stage, 'previous');
  const tmp = path.join(stage, 'candidate');
  let result;
  try {
    result = loadAgent({ plistPath, rendered, tmp, backup, domain, actions });
    return result;
  } finally {
    try {
      if (result?.ok || fs.existsSync(tmp)) fs.rmSync(backup, { force: true });
      fs.rmSync(tmp, { force: true });
      fs.rmdirSync(stage);
    } catch (e) {
      if (result) result.detail += ` Check ${stage} before retrying: ${e.message}`;
    }
  }
}

function readExistingPlist(plistPath) {
  try {
    const prior = fs.lstatSync(plistPath, { throwIfNoEntry: false });
    if (prior && !prior.isFile()) {
      return { ok: false, failure: { ok: false, actions: [], detail: `Refusing to replace a non-file at ${plistPath}` } };
    }
    return { ok: true, existing: prior ? fs.readFileSync(plistPath) : null };
  } catch (e) {
    return { ok: false, failure: { ok: false, actions: [], detail: `Cannot read ${plistPath} for rollback: ${e.message}` } };
  }
}

function stagePlistCandidate(plistPath, rendered, tmp, backup, existing) {
  try {
    fs.writeFileSync(tmp, rendered, 'utf8');
    const lint = lintPlist(tmp);
    if (!lint.ok) {
      return { ok: false, actions: [], detail: `plutil -lint rejected the rendered plist: ${lint.out} — nothing was written to ${plistPath}` };
    }
    if (existing !== null) fs.linkSync(plistPath, backup);
    return null;
  } catch (e) {
    return { ok: false, actions: [], detail: `failed to stage ${plistPath}: ${e.message}` };
  }
}

function restoreOldAgent(plistPath, backup, domain, replaced) {
  const down = 'the old job could not be reloaded';
  try {
    if (replaced) fs.renameSync(backup, plistPath);
  } catch (e) {
    return `${down}, original saved at ${backup} (${e.message})`;
  }
  const again = spawnSync('launchctl', ['bootstrap', domain, plistPath], { encoding: 'utf8' });
  return again.status === 0 ? 'the old job was reloaded' : down;
}

function recordLaunchAgentProvenance(plistPath, rendered, backup, existing) {
  const pre = existing === null ? ['--pre-absent'] : ['--pre-file', backup, '--backup'];
  try {
    provLib.provRecord([existing === null ? 'create' : 'replace', 'file', plistPath, ...pre,
      '--post-text', rendered, '--scope', 'user', '--class', 'code', '--row', 'bridge-launchagent']);
    if (existing !== null) fs.unlinkSync(backup);
    return null;
  } catch (e) {
    return `Wrote ${plistPath} but could not finish recording the installation: ${e.message}`;
  }
}

function loadAgent({ plistPath, rendered, tmp, backup, domain, actions }) {
  const priorRead = readExistingPlist(plistPath);
  if (!priorRead.ok) return priorRead.failure;
  const existing = priorRead.existing;
  const unchanged = existing?.equals(Buffer.from(rendered));
  const loaded = launchAgentLoaded();
  if (loaded === true && existing === null) {
    return { ok: false, actions: [], detail: `Cannot read ${plistPath} for rollback. The running job was left alone.` };
  }
  if (unchanged && loaded === true) {
    return { ok: true, actions: [], detail: `${LAUNCHD_LABEL} already installed at ${plistPath} and loaded` };
  }
  if (!unchanged) {
    const stageErr = stagePlistCandidate(plistPath, rendered, tmp, backup, existing);
    if (stageErr) return stageErr;
  }
  let bootedOut = false;
  if (!unchanged && loaded === true) {
    const out = spawnSync('launchctl', ['bootout', `${domain}/${LAUNCHD_LABEL}`], { encoding: 'utf8' });
    if (out.status !== 0) {
      return { ok: false, actions: [], detail: `launchctl bootout of the running ${LAUNCHD_LABEL} failed (rc=${out.status}): ${(out.stderr || '').trim()} — the plist at ${plistPath} was NOT changed. Remediation: launchctl bootout ${domain}/${LAUNCHD_LABEL}, then re-run.` };
    }
    bootedOut = true;
  }
  if (!unchanged) {
    try {
      fs.renameSync(tmp, plistPath);
    } catch (e) {
      const detail = `failed to write ${plistPath}: ${e.message}`;
      return bootedOut
        ? partialFail([`launchctl bootout ${domain}/${LAUNCHD_LABEL}`], `${detail} — ${restoreOldAgent(plistPath, backup, domain, false)}. Remediation: fix the error and re-run.`)
        : { ok: false, actions: [], detail };
    }
  }
  const boot = spawnSync('launchctl', ['bootstrap', domain, plistPath], { encoding: 'utf8' });
  const willRollBack = boot.status !== 0 && bootedOut;
  if (!unchanged && !willRollBack) {
    const provErr = recordLaunchAgentProvenance(plistPath, rendered, backup, existing);
    if (provErr) return partialFail(boot.status === 0 ? actions : actions.slice(0, 1), provErr);
  }
  if (boot.status !== 0) {
    if (bootedOut) {
      return partialFail(
        [`launchctl bootout ${domain}/${LAUNCHD_LABEL}`],
        `the new plist did not load into ${domain} (rc=${boot.status}): ${(boot.stderr || '').trim()} — ${restoreOldAgent(plistPath, backup, domain, true)}. Remediation: fix the error and re-run.`,
      );
    }
    return partialFail(
      [`write ${plistPath}`],
      `plist IS written at ${plistPath}, but launchctl bootstrap ${domain} failed (rc=${boot.status}): ${(boot.stderr || '').trim()} — the bridge is NOT loaded. Remediation: fix the error and re-run, or: launchctl bootstrap ${domain} ${plistPath}`, // t13b-ok: remediation message text only, starts nothing
    );
  }
  return { ok: true, actions, detail: `${LAUNCHD_LABEL} installed at ${plistPath} and loaded (RunAtLoad)` };
}

function uninstallLaunchAgent({ dryRun } = {}) {
  const plistPath = launchAgentPath();
  const domain = launchDomain();
  const actions = [`launchctl bootout ${domain}/${LAUNCHD_LABEL}`, `remove ${plistPath}`];
  if (dryRun) {
    return { ok: true, actions, detail: `dry-run: would boot out ${LAUNCHD_LABEL} and remove ${plistPath}` };
  }
  if (!haveLaunchctl()) {
    return { ok: false, actions: [], detail: `'launchctl' not found on PATH — not a macOS host; ${LAUNCHD_LABEL} was NOT touched` };
  }
  const loaded = launchAgentLoaded();
  const plistThere = fs.existsSync(plistPath);
  if (!loaded && !plistThere) {
    return { ok: true, actions: [], detail: `${LAUNCHD_LABEL} is not loaded and ${plistPath} is absent — nothing to remove` };
  }
  const done = [];
  const out = spawnSync('launchctl', ['bootout', `${domain}/${LAUNCHD_LABEL}`], { encoding: 'utf8' });
  if (out.status === 0) {
    done.push(actions[0]);
  } else if (loaded || !/could not find|no such process|not found/i.test(out.stderr || '')) {
    return { ok: false, actions: [], detail: `launchctl bootout ${domain}/${LAUNCHD_LABEL} failed (rc=${out.status}): ${(out.stderr || '').trim()} — refusing to remove ${plistPath} while the job may still be running` };
  }
  if (plistThere) {
    try {
      fs.unlinkSync(plistPath);
      done.push(actions[1]);
    } catch (e) {
      return partialFail(done, `${LAUNCHD_LABEL} ${done.length ? 'is booted out' : 'was not loaded'}, but failed to remove ${plistPath}: ${e.message} — the file is still on disk.`);
    }
  }
  return { ok: true, actions: done, detail: `${LAUNCHD_LABEL} ${done.includes(actions[0]) ? 'booted out' : 'was not loaded'}; ${plistPath} ${plistThere ? 'removed' : 'was already absent'}` };
}

module.exports = {
  SYSTEMD_UNIT_NAME,
  SYSTEMD_USER_UNIT_DIR,
  LAUNCHD_LABEL,
  installSystemdUnit,
  uninstallSystemdUnit,
  enableLinger,
  lingerEnabled,
  systemdUnitInstalled,
  installLaunchAgent,
  uninstallLaunchAgent,
  launchAgentInstalled,
};
