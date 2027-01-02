import sdk from '@bitwarden/sdk-napi';

export async function open(token, { vault, region, organization }) {
  if (!organization) throw new Error('the id of the organization is missing: himmelctl config set keys.organization <id>');
  if (!['com', 'eu'].includes(region)) throw new Error('keys.region must be com or eu');
  const client = new sdk.BitwardenClient({ apiUrl: `https://api.bitwarden.${region}`, identityUrl: `https://identity.bitwarden.${region}`, userAgent: 'Himmel' });
  await client.auth().loginAccessToken(token);
  const home = (await client.projects().list(organization)).data.find((p) => p.name === vault);
  if (!home) throw new Error(`the machine account sees no project named ${vault}`);
  const secrets = async () => {
    const ids = (await client.secrets().list(organization)).data.map((s) => s.id);
    return ids.length ? (await client.secrets().getByIds(ids)).data.filter((s) => s.projectId === home.id) : [];
  };
  const find = async (name) => (await secrets()).find((s) => s.key === name);
  return {
    all: async () => (await secrets()).map((s) => [s.key, s.value]),
    async put(name, value) {
      const known = await find(name);
      if (known) await client.secrets().update(organization, known.id, name, value, known.note, [home.id]);
      else await client.secrets().create(organization, name, value, '', [home.id]);
    },
    async remove(name) {
      const known = await find(name);
      if (!known) return;
      const refused = (await client.secrets().delete([known.id])).data.find((d) => d.error);
      if (refused) throw new Error(refused.error);
    },
  };
}
