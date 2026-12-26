import { makeTmpDir } from '../../../lib/test-tmpdir.mjs';

process.env.HIMMEL_CONFIG_DIR = makeTmpDir('lanes-empty-config-');
process.env.HOME = makeTmpDir('lanes-empty-home-');
process.env.HIMMEL_POLICY_FOLLOWS_HOME = '1';
