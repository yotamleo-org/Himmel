const isPrefixedTestScript = (f) => /(^|\/)test[-_][^/]*\.(sh|ps1|py|mjs|js|ts)$/.test(f);
const isLibraryWithOwnSuite = (f, files) => files.includes(f.replace(/\.([^./]+)$/, ".test.$1"));
export const isTestFile = (f, files = []) => /(^|\/)test-[^/]*\.(sh|ps1)$|\.test\.[a-z]+$|(^|\/)tests?\/|(^|\/)testdata\//.test(f) ||
  (isPrefixedTestScript(f) && !isLibraryWithOwnSuite(f, files));
