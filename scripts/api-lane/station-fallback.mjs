import { closeSync, constants, fstatSync, lstatSync, openSync, readSync } from 'node:fs';
import { userInfo } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';

const STATION_CONFIG = '.himmel/config.json';
const MAX_CONFIG_BYTES = 4 * 1024 * 1024;
const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const sameFile = (a, b) => a.dev === b.dev && a.ino === b.ino;

function stationGranted() {
  let fd;
  try {
    const home = userInfo().homedir;
    if (!isAbsolute(home)) return false;
    const config = join(home, STATION_CONFIG);
    const dir = dirname(config);
    const dirStat = lstatSync(dir);
    if (!dirStat.isDirectory()) return false;
    const fileStat = lstatSync(config);
    if (!fileStat.isFile() || fileStat.nlink !== 1) return false;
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

process.exitCode = stationGranted() ? 0 : 1;
