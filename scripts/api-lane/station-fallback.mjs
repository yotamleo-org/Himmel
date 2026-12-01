import { closeSync, constants, fstatSync, lstatSync, openSync, readSync } from 'node:fs';
import { userInfo } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';
import { pathToFileURL } from 'node:url';

const STATION_CONFIG = '.himmel/config.json';
const MAX_CONFIG_BYTES = 4 * 1024 * 1024;
const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const sameFile = (a, b) => a.dev === b.dev && a.ino === b.ino;

export function stationGranted(home, uid) {
  let fd;
  try {
    if (!isAbsolute(home)) return false;
    const config = join(home, STATION_CONFIG);
    const dir = dirname(config);
    const dirStat = lstatSync(dir);
    if (!dirStat.isDirectory() || dirStat.uid !== uid || (dirStat.mode & 0o022) !== 0) return false;
    const fileStat = lstatSync(config);
    if (!fileStat.isFile() || fileStat.nlink !== 1 || fileStat.uid !== uid || (fileStat.mode & 0o022) !== 0) return false;
    fd = openSync(config, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    const opened = fstatSync(fd);
    if (!opened.isFile() || opened.nlink !== 1 || !sameFile(fileStat, opened) || opened.size > MAX_CONFIG_BYTES) {
      return false;
    }

    const bytes = Buffer.alloc(opened.size + 1);
    let total = 0;
    while (total < bytes.length) {
      const read = readSync(fd, bytes, total, bytes.length - total, total);
      if (read === 0) break;
      total += read;
    }
    if (total !== opened.size || !sameFile(dirStat, lstatSync(dir)) || !sameFile(opened, lstatSync(config))) {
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

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.exitCode = 1;
  try {
    const { homedir, uid } = userInfo();
    if (stationGranted(homedir, uid)) process.exitCode = 0;
  } catch {
    process.exitCode = 1;
  }
}
