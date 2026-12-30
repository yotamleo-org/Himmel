import type { Command } from 'commander';
import { request } from '../client.js';
import { browseLine } from '../browse-line.js';
import { writeJiraBreadcrumb } from '../breadcrumb.js';
import type { JiraTransition } from '../types.js';
import { CreatePartial, runCreate, type CreateOptions } from '../operations/create.js';
import { assertBacklogDecision } from './create.js';
import { fetchAllComments } from './comments.js';
import { closeTargetGuard, findTransition, isUnfulfilled, TransitionNotFound, transitionIssue, unfulfilledStatus } from './transition.js';
import { DROP_ONLY, isDropClose, keepCheck, KeepRecordRefused, KeepUsage, openOnly } from './keep-gate.js';

const MOVE_HINT = 'A move files a new key and these pointers do not follow it: re-point them first, or have the operator waive them with --operator-waive "<reason>". Nothing was written.';

function checkCloseGuard(srcKey: string, closing: JiraTransition | undefined, operatorWaive: string | undefined): void {
  if (!closing || !isUnfulfilled(closing)) {
    if (closing && operatorWaive !== undefined) {
      console.error('--operator-waive applies only to a wont do, wont fix, Closed, cancelled, duplicate or rejected --target-status');
      process.exit(2);
    }
    return;
  }
  try {
    for (const line of closeTargetGuard(srcKey, unfulfilledStatus(closing), { operatorWaive }, MOVE_HINT)) console.log(line);
  } catch (e) {
    if (e instanceof KeepRecordRefused) {
      console.error(`jira move: nothing was written:\n${e.message}`);
      process.exit(4);
    }
    if (e instanceof KeepUsage) {
      console.error(e.message);
      process.exit(2);
    }
    throw e;
  }
}

export interface AdfNode {
  type: string;
  version?: number;
  content?: AdfNode[];
  text?: string;
  marks?: Array<{ type: string }>;
  [key: string]: unknown;
}

export interface AdfDoc {
  type: 'doc';
  version: number;
  content: AdfNode[];
}

export interface JiraIssueDetailed {
  key: string;
  fields: {
    summary: string;
    issuetype: { name: string };
    description?: AdfDoc | null;
    priority?: { name: string } | null;
    labels?: string[];
  };
}

export interface JiraComment {
  id: string;
  author: { displayName: string };
  created: string;
  body: AdfDoc;
}

/**
 * Safely extract the content array from an ADF doc. Returns [] for null,
 * undefined, or malformed shapes (e.g. legacy issues where `content` is a
 * string, missing, or any non-array). Guards against the malformed-ADF
 * passthrough class. Without this, prependSupersedesNote could produce a doc
 * Jira renders broken.
 */
export function safeContent(
  node: { content?: unknown } | null | undefined,
): AdfNode[] {
  if (!node || !Array.isArray(node.content)) return [];
  return node.content as AdfNode[];
}

/**
 * Prepend a "Originally filed as <srcKey>, moved <date>" italic paragraph to
 * the source ADF description. Exported for unit testing. The inner request()
 * orchestration is integration territory.
 *
 * When source description is null/undefined/malformed, returns a doc with only
 * the supersedes note (still well-formed for the Jira create payload).
 *
 * `now` is injected so tests can pin a deterministic timestamp.
 */
export function prependSupersedesNote(
  srcKey: string,
  originalDesc: AdfDoc | null | undefined,
  now: Date = new Date(),
): AdfDoc {
  const dateStr = now.toISOString().slice(0, 10);
  const note: AdfNode = {
    type: 'paragraph',
    content: [
      {
        type: 'text',
        text: `Originally filed as ${srcKey} — moved ${dateStr} via jira move.`,
        marks: [{ type: 'em' }],
      },
    ],
  };
  return { type: 'doc', version: 1, content: [note, ...safeContent(originalDesc)] };
}

/**
 * Wrap a source comment's ADF body with a "Original by <author> on <date>:"
 * italic prefix paragraph. Returns a fresh doc safe to POST to the target.
 */
export function wrapMovedComment(comment: JiraComment): AdfDoc {
  const prefix: AdfNode = {
    type: 'paragraph',
    content: [
      {
        type: 'text',
        text: `Original by ${comment.author.displayName} on ${comment.created.slice(0, 10)}:`,
        marks: [{ type: 'em' }],
      },
    ],
  };
  return { type: 'doc', version: 1, content: [prefix, ...safeContent(comment.body)] };
}

/**
 * Find a transition by name, case-insensitive. Defensively accepts the raw
 * response wrapper so missing/malformed `transitions` arrays do not crash on
 * the subsequent `.find()`.
 */
export function findTransitionByName(
  transitions: JiraTransition[] | undefined | null,
  targetName: string,
): JiraTransition | undefined {
  if (!Array.isArray(transitions)) return undefined;
  return transitions.find((t) => t.name.toLowerCase() === targetName.toLowerCase());
}

export function registerMove(program: Command): void {
  program
    .command('move <key>')
    .description(
      'Move a Jira issue to another project (close source + create target with content). ' +
        'Encapsulates the close-and-recreate pattern Jira Cloud requires for cross-project moves.',
    )
    .requiredOption('--to-project <key>', 'Target Jira project key')
    .option('--type <type>', 'Override issue type in target (default: same as source)')
    .option(
      '--target-status <name>',
      'Name of the terminal transition on the source after the move (default: Done). ' +
        'Use this when the source workflow has no Done — e.g. Closed, Resolved, Completed.',
      'Done',
    )
    .option('--ruling <ref>', 'The operator disposition ref that lets a wont do, wont fix or Closed --target-status through on a kept source')
    .option('--operator-waive <reason>', 'The operator-given reason to close the source as wont do, wont fix, Closed, cancelled, duplicate or rejected while deferrals or proofs still point at it')
    .option('--parent <key>', "The target's parent epic, in the target project (the source's epic is never copied)")
    .option('--labels <labels>', "The target's labels, comma-separated; `standalone` marks a target with no parent epic")
    .option('--sector <s>', "The target's Sector, when the target project uses sectors")
    .option('--fix-version <name>', "The target's fixVersion, in the target project")
    .option('--priority <name>', "The target's priority")
    .option('--backlog', 'File the target to the backlog (needs --proposed-version backlog and --why)')
    .option('--proposed-version <v>', 'The target is filed with a proposed version and its INTAKE request')
    .option('--why <why>', 'One line: why the target waits in the backlog')
    .option('--decision <n>', 'The operator decision that places an operator-directed or High target into a version; needs --words')
    .option('--words <text>', 'The operator\'s exact words in that decision file; recorded as an O- record the INTAKE request cites')
    .option('--gate <reason>', 'Why the target may enter a version')
    .option('--dry-run', 'Run every check of the target create and print the plan; no mutations', false)
    .action(
      async (
        srcKey: string,
        options: {
          toProject: string;
          type?: string;
          targetStatus: string;
          dryRun: boolean;
          ruling?: string;
          operatorWaive?: string;
        } & Pick<CreateOptions, 'parent' | 'labels' | 'sector' | 'fixVersion' | 'priority' | 'backlog' | 'proposedVersion' | 'why' | 'decision' | 'words' | 'gate'>,
      ) => {
        let stepLabel = 'pre-flight';
        let created: { key: string } | undefined;
        let copiedCount = 0;
        let totalComments = 0;
        const failedComments: string[] = [];

        const printPartialStateHint = (extraHint: string): void => {
          console.error('  PARTIAL MOVE STATE:');
          if (created) {
            const failedBit = failedComments.length
              ? ` (failed: ${failedComments.join(', ')})`
              : '';
            console.error(`    target ${created.key} CREATED`);
            console.error(`    comments copied: ${copiedCount}/${totalComments}${failedBit}`);
          } else {
            console.error('    no target created');
          }
          console.error(`  ${extraHint}`);
        };

        try {
          stepLabel = 'pre-flight (--to-project validation)';
          try {
            await request('GET', `/project/${options.toProject}`);
          } catch (e) {
            throw new Error(
              `target project ${options.toProject} not found or no permission: ${(e as Error).message}`,
            );
          }

          stepLabel = 'GET source issue';
          const src = await request<JiraIssueDetailed>(
            'GET',
            `/issue/${srcKey}?fields=summary,issuetype,description,priority,labels`,
          );
          const srcType = options.type ?? src.fields.issuetype.name;
          const targetSummary = src.fields.summary;
          const targetDesc = prependSupersedesNote(srcKey, src.fields.description ?? null);

          stepLabel = 'GET source comments';
          let reported = 0;
          const counting = (async <T>(method: string, path: string) => {
            const page = await request<T>(method, path);
            reported = Math.max(reported, (page as { total?: number }).total ?? 0);
            return page;
          }) as typeof request;
          const comments = (await fetchAllComments(srcKey, counting)) as JiraComment[];
          totalComments = comments.length;
          if (totalComments < reported) {
            throw new Error(`read ${totalComments} of ${reported} comment(s) on ${srcKey}, nothing was written`);
          }

          const target: CreateOptions = {
            type: srcType, title: targetSummary, adf: targetDesc, project: options.toProject, blocks: [], attach: [],
            parent: options.parent, labels: options.labels, sector: options.sector, fixVersion: options.fixVersion,
            priority: options.priority, backlog: options.backlog, proposedVersion: options.proposedVersion, why: options.why,
            decision: options.decision, words: options.words, gate: options.gate,
          };
          stepLabel = 'CHECK target create';
          try {
            const checked = await runCreate(target, { check: true });
            if (checked.disposition === 'checked' && checked.backlog) {
              if (/^bug$/i.test(src.fields.issuetype.name) && (!src.fields.priority?.name || !Array.isArray(src.fields.labels))) {
                throw new Error(`Cannot check ${srcKey} for backlog placement: missing source priority or labels.`);
              }
              assertBacklogDecision({ type: src.fields.issuetype.name, decision: options.decision,
                priority: src.fields.priority?.name, labels: src.fields.labels?.join(',') || undefined });
              assertBacklogDecision({ type: src.fields.issuetype.name, decision: options.decision,
                priority: options.priority, labels: options.labels });
            }
          } catch (e) {
            console.error(`jira move: the target create was refused, nothing was written: ${(e as Error).message}`);
            process.exit(1);
          }

          stepLabel = 'CHECK keep record';
          const listed = await request<{ transitions?: JiraTransition[] }>('GET', `/issue/${srcKey}/transitions`);
          const closing = findTransition(listed?.transitions ?? [], options.targetStatus);
          const drop = closing && isDropClose(closing) ? closing : undefined;
          if (options.ruling !== undefined && !drop) {
            console.error(DROP_ONLY);
            process.exit(2);
          }
          if (drop) {
            const issue = await request<{ key?: string; fields?: { status?: { name?: string; statusCategory?: { key?: string } } } }>(
              'GET', `/issue/${srcKey}?fields=status`);
            const now = issue.fields?.status;
            if (now?.statusCategory?.key !== 'done') {
              try {
                await keepCheck(issue.key ?? srcKey, drop,{ ruling: options.ruling, req: request, env: process.env });
              } catch (e) {
                if (e instanceof KeepRecordRefused) {
                  console.error(`jira move: ${srcKey} carries an operator keep record, nothing was written:\n${e.message}`);
                  process.exit(4);
                }
                if (e instanceof KeepUsage) {
                  console.error(e.message);
                  process.exit(2);
                }
                throw e;
              }
            } else if (options.ruling !== undefined) {
              console.error(openOnly(srcKey, now.name));
              process.exit(2);
            }
          }

          checkCloseGuard(srcKey, closing, options.operatorWaive);

          if (options.dryRun) {
            console.log(`DRY-RUN jira move: ${srcKey} → ${options.toProject}`);
            console.log(`  create: type=${srcType} summary="${targetSummary}" (checks passed)`);
            console.log(`  copy ${totalComments} comment(s)`);
            console.log(`  comment + transition ${srcKey} → ${options.targetStatus}`);
            return;
          }

          stepLabel = 'CREATE target issue';
          try {
            const r = await runCreate(target);
            if (r.disposition !== 'created') throw new Error(`the target create returned ${r.disposition}`);
            created = { key: r.key };
          } catch (e) {
            if (e instanceof CreatePartial) created = { key: e.key };
            throw e;
          }
          writeJiraBreadcrumb(srcKey);

          stepLabel = 'COPY comments';
          for (const c of comments) {
            try {
              await request('POST', `/issue/${created.key}/comment`, {
                body: wrapMovedComment(c),
              });
              copiedCount += 1;
            } catch (e) {
              failedComments.push(c.id);
              console.error(`  comment ${c.id} copy failed: ${(e as Error).message}`);
            }
          }
          if (totalComments > 0) {
            console.log(`Copied ${copiedCount}/${totalComments} comment(s) to ${created.key}`);
          }

          stepLabel = 'COMMENT source (Moved-to note)';
          const movedNote: AdfDoc = {
            type: 'doc',
            version: 1,
            content: [
              {
                type: 'paragraph',
                content: [{ type: 'text', text: `Moved to ${created.key}. Closing.` }],
              },
            ],
          };
          await request('POST', `/issue/${srcKey}/comment`, { body: movedNote });
          console.log(`Comment added to ${srcKey}`);

          stepLabel = 'POST source transition';
          let closed: string;
          try {
            const result = await transitionIssue(srcKey, options.targetStatus, { version: false, ruling: options.ruling, guarded: true });
            if (result.cleared) console.log(result.cleared);
            closed = result.name;
          } catch (e) {
            if (!(e instanceof TransitionNotFound)) throw e;
            const avail = e.available.length ? e.available.join(', ') : '(none)';
            console.error(
              `jira move: source ${srcKey} has no '${options.targetStatus}' transition. Available: ${avail}`,
            );
            printPartialStateHint(
              `Finish manually: jira transition ${srcKey} <available-status>`,
            );
            process.exit(2);
          }
          console.log(`${srcKey} → ${closed}`);

          if (failedComments.length > 0) {
            console.error(
              `jira move: PARTIAL SUCCESS — ${failedComments.length} comment(s) failed to copy: ${failedComments.join(', ')}`,
            );
            console.error(
              `  Retry failed comments manually with: jira comment ${created.key} '<text>'`,
            );
            process.exit(2);
          }
          console.log(`Moved ${srcKey} → ${created.key}`);
          const browse = browseLine(created.key);
          if (browse) console.log(browse);
        } catch (e) {
          console.error(`jira move: step '${stepLabel}' failed: ${(e as Error).message}`);
          printPartialStateHint(
            'Re-run after fixing the underlying cause; do NOT re-run the full move (target may exist).',
          );
          process.exit(2);
        }
      },
    );
}
