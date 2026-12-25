// Promise: a child that holds a guard's output does not turn its refusal into a pass in the chain
import { exitTables } from './fixtures/bash-guard-chain-testlib.mjs';

exitTables((end) => end.includes('child'));
