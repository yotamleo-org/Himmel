// scripts/lanes/role-requires.mjs
// The plugins each shipped profile MUST have loaded for its role.
// One table, two consumers: plugin-profiles.test.mjs (the resolver enables
// them) and profile-context-probe.mjs (the live init event actually exposes
// their skills/commands/agents). A profile with no row here is untested.
export const ROLE_REQUIRES = {
  // pstack@himmel is enabled by `user` too but cannot be listed here: all of its skills are
  // disable-model-invocation, so none reaches the post-cap skill listing the probe checks.
  user: ['lean-skills@himmel'],
  design: ['plannotator-effective-html@himmel', 'frontend-design@claude-plugins-official',
    'ui-ux-pro-max@himmel', 'impeccable@himmel', 'taste-skill-core@himmel', 'shadcn-mcp@himmel', 'builder-visual@himmel',
    'context7@claude-plugins-official', 'unslop-ui@himmel'],
  'design-motion': ['emilkowalski-skills@himmel', 'animejs-skills@himmel', 'gsap-skills@himmel',
    'lottie-motion-design@himmel', 'motion-lexicon@himmel', 'playground@claude-plugins-official'],
  'design-3d': ['threejs-skills@himmel'],
  'design-imagegen': ['taste-skill-core@himmel', 'ai-image-prompts@himmel'],
  'design-a11y': ['platform-design-skills@himmel'],
  'design-diagram': ['diagram-design@himmel', 'builder-visual@himmel'],
  'design-slides': ['frontend-slides@himmel'],
  'design-reference': ['taste-skill-core@himmel', 'design-dna@himmel', 'anydesign@himmel',
    'anthropic-design-skills@himmel', 'popular-web-designs@himmel', 'design-md@himmel', 'hermes-artifact-design@himmel'],
  'design-trial': ['hallmark@himmel'],
  // typescript-lsp and pyright-lsp are enabled by `code` too but cannot be listed here: an LSP
  // plugin exposes no skill, command, agent or MCP server, so the coverage check could never see
  // it. The probe's plugins[] source diff still fails the profile if either does not load.
  code: ['code-simplifier@claude-plugins-official'],
  'code-ui': ['playwright@claude-plugins-official'],
  'lane-impl': ['lean-skills@himmel'],
  'worker-impl': ['himmel-ops@himmel'],
  'maintainer-hooks': ['himmel-ops@himmel'],
  'worker-eval': ['himmel-ops@himmel'],
  'worker-docs': ['himmel-ops@himmel'],
  'worker-bus': ['himmel-ops@himmel'],
  'worker-e2e': ['himmel-ops@himmel'],
  'worker-vm': ['himmel-ops@himmel'],
  'lane-review': ['lean-skills@himmel'],
  'lane-content': ['obsidian-triage@himmel'],
  telegram: ['obsidian-triage@himmel'],
  chief: ['himmel-ops@himmel'],
  bare: [], 'chief-relay': ['himmel-ops@himmel'], 't3-relay': ['himmel-ops@himmel'], 'console-judge': ['himmel-ops@himmel'],
  'release-manager': ['himmel-ops@himmel'],
  readiness: ['himmel-ops@himmel'],
  signer: ['himmel-ops@himmel'],
};
