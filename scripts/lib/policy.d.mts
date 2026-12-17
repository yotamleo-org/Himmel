export type SpecSignerPolicyValue = 'chief-default' | 'explicit-only' | 'always-operator';
export type SpecSignerPolicy = { value: SpecSignerPolicyValue; layer: string } | { value: 'invalid'; layer: string; reason: string };
export declare const SPEC_SIGNER_POLICIES: readonly SpecSignerPolicyValue[];
export declare function specSignerPolicy(): SpecSignerPolicy;
