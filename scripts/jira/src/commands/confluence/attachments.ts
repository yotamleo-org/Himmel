import { join, basename } from 'node:path';
import type { Command } from 'commander';
import { confluenceV2, uploadMultipart, downloadTo, baseUrl, confluenceAuthHeader } from '../../client.js';

interface PageAttachment { id: string; title: string; downloadLink: string }

export function pickPageAttachments(list: PageAttachment[], idArg: string | undefined, all: boolean): PageAttachment[] {
  if (all) {
    const names = new Set<string>();
    for (const a of list) {
      if (names.has(a.title)) throw new Error(`duplicate filename "${a.title}" — cannot --all into one dir`);
      names.add(a.title);
    }
    return list;
  }
  if (!idArg) throw new Error('download requires an attachment id or --all');
  const hit = list.find((a) => a.id === idArg);
  if (!hit) throw new Error(`no attachment with id ${idArg} on the page`);
  return [hit];
}

async function listPageAttachments(pageId: string, wantedId?: string): Promise<PageAttachment[]> {
  const prefix = '/wiki/api/v2';
  const found: PageAttachment[] = [];
  const seen = new Set<string>();
  let path = `/pages/${pageId}/attachments`;
  for (;;) {
    const r = await confluenceV2<{ results?: PageAttachment[]; _links?: { next?: string } }>('GET', path);
    found.push(...(r.results ?? []));
    const next = r._links?.next;
    if (!next) return found;
    if (found.some((a) => a.id === wantedId)) return found;
    const site = new URL(baseUrl());
    const url = new URL(next, site);
    if (url.origin !== site.origin) throw new Error(`next-page link points to another host, not followed: ${url.origin}`);
    if (!url.pathname.startsWith(`${prefix}/`)) throw new Error(`next-page link is outside ${prefix}, not followed: ${url.pathname}`);
    path = url.pathname.slice(prefix.length) + url.search;
    if (seen.has(path)) throw new Error(`pagination loop detected: next-page link "${next}" repeated`);
    seen.add(path);
  }
}

export function registerAttachments(program: Command): void {
  program.command('attachments <pageId>')
    .description('List attachments on a page')
    .action(async (pageId: string) => {
      for (const a of await listPageAttachments(pageId)) console.log(`${a.id}\t${a.title}`);
    });
  program.command('attach <pageId> <paths...>')
    .description('Upload file(s) as page attachments')
    .action(async (pageId: string, paths: string[]) => {
      const url = `${baseUrl()}/wiki/rest/api/content/${pageId}/child/attachment`;
      let n = 0;
      for (const p of paths) { await uploadMultipart(url, p, 'file', confluenceAuthHeader()); n++; }
      console.log(`Attached ${n} file(s) to page ${pageId}`);
    });
  program.command('download <pageId> [attachmentId]')
    .description('Download one page attachment (by id) or --all')
    .option('--all', 'Download every attachment')
    .option('--out <dir>', 'Output directory (default cwd)', '.')
    .action(async (pageId: string, attachmentId: string | undefined, opts: { all?: boolean; out: string }) => {
      const listed = await listPageAttachments(pageId, opts.all ? undefined : attachmentId);
      const picked = pickPageAttachments(listed, attachmentId, Boolean(opts.all));
      for (const a of picked) {
        const out = join(opts.out, basename(a.title));
        const n = await downloadTo(`${baseUrl()}${a.downloadLink}`, out, confluenceAuthHeader());
        console.log(`${out} (${n}b)`);
      }
    });
}
