export const isTestFile = (f, files = []) => /(^|\/)test-[^/]*\.(sh|ps1)$|\.test\.[a-z]+$|(^|\/)tests?\/|(^|\/)testdata\//.test(f);
