import { makeTmpDir } from '../../../lib/test-tmpdir.mjs';

process.env.HIMMEL_CONFIG_DIR = makeTmpDir('lanes-empty-config-');
process.env.HOME = makeTmpDir('lanes-empty-home-');
delete process.env.HIMMEL_LUNA_CONFIG_PATH;
process.env.HIMMEL_POLICY_FOLLOWS_HOME = '1';
