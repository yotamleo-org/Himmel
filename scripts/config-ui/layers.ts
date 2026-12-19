// layers.ts — GET /api/layers (spec 5.10, Q11): for every Chief and Maintainer page, whether that page's own source
// read answers a state other than absent. nav.js shows such an entry only when it is present, and a group only when
// one of its entries is. A10 replaces this data-source test with channel and module state.
type Env = Record<string, string | undefined>;
export type Layers = { shift: boolean; report: boolean; fleet: boolean; toolhealth: boolean; workflow: boolean; cost: boolean };

export const chiefPresent = (env: Env): boolean => !!env.HANDOVER_DIR;

export function layersOf(env: Env, reads: { toolHealth: { state?: string }; cost: { state?: string }; phases: { phases: { state: string }[] } }): Layers {
  const chief = chiefPresent(env);
  return {
    shift: chief, report: chief, fleet: chief,
    toolhealth: reads.toolHealth.state !== "absent",
    workflow: reads.phases.phases.some((p) => p.state === "ok"),
    cost: reads.cost.state !== "nostore",
  };
}
