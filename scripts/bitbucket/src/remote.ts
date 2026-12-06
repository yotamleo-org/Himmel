import { execFileSync } from 'node:child_process';

export interface RepoRef {
  workspace: string;
  repoSlug: string;
}

//   https://bitbucket.org/<workspace>/<repo>(.git)
const BB_REMOTE_RE =
  /^(?:https?:\/\/(?:[^@/]+@)?bitbucket\.org\/|git@bitbucket\.org:)([^/]+)\/(.+?)(?:\.git)?\/?$/i;

export function parseBitbucketRemote(url: string): RepoRef | null {
  const m = BB_REMOTE_RE.exec(url.trim());
  if (!m) return null;
  return { workspace: m[1], repoSlug: m[2] };
}

const REPO_ARG_RE = /^([A-Za-z0-9_-][A-Za-z0-9_.-]*)\/([A-Za-z0-9_-][A-Za-z0-9_.-]*)$/;

export function parseRepoArg(arg: string): RepoRef {
  const m = REPO_ARG_RE.exec(arg.trim());
  if (!m) {
    throw new Error(`bitbucket: --repo must be <workspace>/<repo_slug>, got: ${arg}`);
  }
  return { workspace: m[1], repoSlug: m[2] };
}

export function repoRef(): RepoRef {
  const ws = process.env.BITBUCKET_WORKSPACE;
  const slug = process.env.BITBUCKET_REPO_SLUG;
  if (ws && slug) return { workspace: ws, repoSlug: slug };

  let originUrl: string;
  try {
    originUrl = execFileSync('git', ['remote', 'get-url', 'origin'], {
      encoding: 'utf8',
    }).trim();
  } catch {
    throw new Error(
      'bitbucket: cannot read `git remote get-url origin` — run inside a git repo ' +
        'with a bitbucket.org origin, or set BITBUCKET_WORKSPACE + BITBUCKET_REPO_SLUG.',
    );
  }
  const ref = parseBitbucketRemote(originUrl);
  if (!ref) {
    throw new Error(
      `bitbucket: origin remote (${originUrl}) is not a bitbucket.org URL. ` +
        'Set BITBUCKET_WORKSPACE + BITBUCKET_REPO_SLUG to override.',
    );
  }
  return ref;
}
