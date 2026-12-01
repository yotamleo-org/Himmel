import { closeSync, constants, fstatSync, lstatSync, openSync, readSync } from 'node:fs';
import { userInfo } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';

const STATION_CONFIG = '.himmel/config.json';
const MAX_CONFIG_BYTES = 4 * 1024 * 1024;
const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const sameFile = (a, b) => a.dev === b.dev && a.ino === b.ino;
const operatorOwned = (stat, uid) => stat.uid === uid && (stat.mode & 0o022) === 0;
const grantFile = (stat, uid) => stat.isFile() && stat.nlink === 1 && operatorOwned(stat, uid);

export function stationGranted(home, uid) {
  let fd;
  try {
    if (!isAbsolute(home)) return false;
    const config = join(home, STATION_CONFIG);
    const dir = dirname(config);
    const dirStat = lstatSync(dir);
    if (!dirStat.isDirectory() || !operatorOwned(dirStat, uid)) return false;
    const fileStat = lstatSync(config);
    if (!grantFile(fileStat, uid)) return false;
    fd = openSync(config, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    const opened = fstatSync(fd);
    if (!grantFile(opened, uid) || !sameFile(fileStat, opened) || opened.size > MAX_CONFIG_BYTES) {
      return false;
    }

    const bytes = Buffer.alloc(opened.size + 1);
    let total = 0;
    while (total < bytes.length) {
      const read = readSync(fd, bytes, total, bytes.length - total, total);
      if (read === 0) break;
      total += read;
    }
    const finalDir = lstatSync(dir);
    const finalFile = lstatSync(config);
    if (total !== opened.size || !sameFile(dirStat, finalDir) || !finalDir.isDirectory() || !operatorOwned(finalDir, uid) ||
        !sameFile(opened, finalFile) || !grantFile(finalFile, uid)) {
      return false;
    }
    const configData = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(0, total)));
    return isObject(configData) && Object.hasOwn(configData, 'api_lane') && isObject(configData.api_lane) &&
      Object.hasOwn(configData.api_lane, 'judge_subscription_fallback_ok') &&
      configData.api_lane.judge_subscription_fallback_ok === true;
  } catch {
    return false;
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

export function stationOwnerGranted() {
  try {
    const { homedir, uid } = userInfo();
    return stationGranted(homedir, uid);
  } catch {
    return false;
  }
}
