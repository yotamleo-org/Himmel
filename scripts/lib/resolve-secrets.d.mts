export function resolveSecrets(root: string, names: string[], env?: Record<string, string | undefined>, flags?: string[]): Record<string, string>;
export function resolveSecretsAsync(root: string, names: string[], env?: Record<string, string | undefined>, onFail?: (status: number) => void, flags?: string[]): Promise<Record<string, string>>;
export function timeoutMs(env?: Record<string, string | undefined>): number;
export function keyringUnlocked(root: string, env?: Record<string, string | undefined>): boolean;
export function testKeyringOff(env?: Record<string, string | undefined>, childOnly?: boolean): boolean;
export function putSecret(root: string, name: string, value: string, env?: Record<string, string | undefined>): boolean;
