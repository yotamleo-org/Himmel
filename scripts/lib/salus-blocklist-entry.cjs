'use strict';

const VENDOR_OR_VENDOR_SLASH_MODEL = /^[a-z0-9][a-z0-9._-]*(\/[a-z0-9][a-z0-9._:-]*)?$/i;

const isBlocklistEntry = (v) => typeof v === 'string' && VENDOR_OR_VENDOR_SLASH_MODEL.test(v);

module.exports = { isBlocklistEntry };
