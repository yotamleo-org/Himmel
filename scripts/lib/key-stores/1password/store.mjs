import sdk from '@1password/sdk';

export async function open(token, { vault }) {
  const client = await sdk.createClient({ auth: token, integrationName: 'Himmel', integrationVersion: sdk.DEFAULT_INTEGRATION_VERSION })
    .catch((e) => { throw /error sending request/.test(e?.message ?? e) ? new Error('it was not reached; check your network') : e; });
  const vaults = await client.vaults.list();
  const home = vaults.find((v) => v.title.trim().toLowerCase() === vault.toLowerCase());
  if (!home) throw new Error(`the service account sees no vault named ${vault}, only: ${vaults.map((v) => v.title).join(', ') || 'none'}`);
  const secret = (item) => item.fields.find((f) => f.fieldType === sdk.ItemFieldType.Concealed);
  const find = async (name) => (await client.items.list(home.id)).find((i) => i.title === name);
  return {
    async all() {
      const ids = (await client.items.list(home.id)).map((i) => i.id);
      const found = [];
      for (let at = 0; at < ids.length; at += 50) {
        for (const { content, error } of (await client.items.getAll(home.id, ids.slice(at, at + 50))).individualResponses) {
          if (error) throw new Error(`an item could not be read: ${error.type}`);
          if (secret(content)?.value) found.push([content.title, secret(content).value]);
        }
      }
      return found;
    },
    async put(name, value) {
      const known = await find(name);
      if (!known) {
        const field = { id: 'credential', title: 'credential', fieldType: sdk.ItemFieldType.Concealed, value };
        return client.items.create({ category: sdk.ItemCategory.ApiCredentials, vaultId: home.id, title: name, fields: [field] });
      }
      const item = await client.items.get(home.id, known.id);
      if (!secret(item)) throw new Error(`the item ${name} has no password field`);
      secret(item).value = value;
      return client.items.put(item);
    },
    async remove(name) {
      const known = await find(name);
      if (known) await client.items.delete(home.id, known.id);
    },
  };
}
