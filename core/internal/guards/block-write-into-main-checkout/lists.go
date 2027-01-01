package maincheckout

const (
	keywordRE  = `(^|[[:space:];|])(!|time|coproc|if|then|elif|else|fi|while|until|for|select|case|esac|do|done|function|\{|\}|\[\[|\]\])([[:space:];|]|$)`
	maskableRE = `^[[:space:]]*[A-Za-z0-9_./:,+@%-]+([[:space:]]+[A-Za-z0-9_./:,+@%-]+)*[[:space:]]*$`

	maskKeepWords    = ` if then else elif fi do done case esac while until for select function in coproc export unset declare typeset readonly local alias unalias set shopt source . eval exec builtin enable hash trap `
	maskGitReadWords = ` log status diff show rev-parse ls-files describe blame shortlog cat-file rev-list `

	armVerbRE = `^([^[:space:]]*/)?(sed|eval|bash|sh|zsh|dash|ksh|install|rsync|dd|cp|mv|rm|touch|truncate|tar|gtar|bsdtar|ln|git)(\.exe)?$`
	wrapRE    = `(^|[[:space:]/]|[[:space:]]-[a-z]*s|[[:space:]]--split-string=)(bash|sh|zsh|dash|ksh|su|runuser|flock|eval)(\.exe)?([[:space:]]|$)`
	extractRE = `(^|[^[:alnum:]_.-])(tar|bsdtar|gtar|star|cpio|bsdcpio|pax|unzip|funzip|bsdunzip|7z|7za|7zr|ar|unar|atool|jar|busybox|toybox|python[0-9.]*|perl|ruby|node|php|xargs|bash|sh|zsh|dash|ksh|fish|eval|source|exec|ln|link|cp|mv|rsync|install)(\.exe)?([^[:alnum:]_-]|$)`

	homeAssignRE = `(^|[^A-Za-z0-9_$])HOME[+]?=`
	homeSubstRE  = `(\$\([^)]*\)|` + "`[^`]*`" + `)*`

	gitMessageRE = `(^|[;&|(][[:space:]]*)git[[:space:]]+commit[[:space:]]([^;&|<>$` + "`" + `]*[[:space:]])?(-[a-zA-Z]*m|--message)[=[:space:]]*"[$][(]cat[[:space:]]*$`
	caseWordRE   = `(^|[^A-Za-z0-9_])(case|esac)([^A-Za-z0-9_]|$)`
	assignTailRE = `(^|[^A-Za-z0-9_])[A-Za-z_][A-Za-z0-9_]*\+?=$`
	assignWordRE = `^[A-Za-z_][A-Za-z0-9_]*\+?=`
	plainAssRE   = `^[A-Za-z_][A-Za-z0-9_]*=`
	mutWordRE    = `(^|[[:space:];\&\|\(])(rm|rmdir|mv|chmod|unlink|find|xargs)([[:space:];\&\|\)]|$)`
	holdKeyRE    = `^[A-Za-z][A-Za-z0-9]*-[0-9]+$`
	oneCdRE      = `(^|[^A-Za-z0-9_])(cd|pushd|popd|chdir)([^A-Za-z0-9_]|$)`
	arithOpenRE  = `(^|[^$])\(\(`
	hereWordRE   = `^("[A-Za-z_][A-Za-z0-9_]*"|'[A-Za-z_][A-Za-z0-9_]*'|[A-Za-z_][A-Za-z0-9_]*)$`
	timeFormatRE = `^TIMEFORMAT=("[^"$` + "`" + `\\]*"|[A-Za-z0-9_.%:+,@/-]*)$`
	nameOrTimeRE = `^(TIMEFORMAT=|[A-Za-z_][A-Za-z0-9_]*$)`
	forNameRE    = `^[a-z][a-z0-9_]*$`
	newBranchRE  = `^-[fdq]*[bB].`

	guestExecRE     = `^bash[ ]+([A-Za-z0-9_./-]*scripts/vm/guest-exec\.sh)[ ]+[A-Za-z0-9_-]+([ ]+(--sudo|--timeout[ ]+[0-9]+))*[ ]+--[ ]+(.+)$`
	guestExecArgsRE = `^([A-Za-z0-9_./:,+@%=-]|'[^']*'|[ ])+$`

	armSedRE      = `^[[:space:]]*sed(\.exe)?[[:space:]]+`
	armEvalRE     = `^[[:space:]]*eval([[:space:]]|$)`
	armShellRE    = `^[[:space:]]*([^[:space:]]*/)?(bash|sh|zsh|dash|ksh)(\.exe)?([[:space:]]+[^[:space:]]+)*[[:space:]]+-[a-z]*c[a-z]*([[:space:]]|$)`
	armInstallRE  = `^[[:space:]]*(install|rsync)(\.exe)?[[:space:]]+`
	armDdRE       = `^[[:space:]]*dd(\.exe)?([[:space:]]|$)`
	armCpRE       = `^[[:space:]]*(cp|mv)(\.exe)?[[:space:]]+`
	armRmRE       = `^[[:space:]]*(rm|touch|truncate)(\.exe)?[[:space:]]+`
	armTarRE      = `^[[:space:]]*([^[:space:]]*/)?(tar|gtar|bsdtar)(\.exe)?[[:space:]]+`
	armTeeRE      = `^[[:space:]]*([^[:space:]]*/)?tee(\.exe)?[[:space:]]+`
	armLnRE       = `^[[:space:]]*ln(\.exe)?[[:space:]]+`
	armGitRE      = `^[[:space:]]*git(\.exe)?([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]]+)?)*[[:space:]]+commit([[:space:]]|$)`
	armPSWriterRE = `^[[:space:]]*(set-content|out-file|add-content)([[:space:]]|$)`

	keptCwdWords = `echo printf cat tee touch rm mkdir rmdir cp mv ln install sed awk grep head tail sort uniq wc cut tr paste diff cmp comm find xargs tar gzip gunzip zip unzip make python3 node git ls stat test [ true false read sleep chmod basename dirname date jq sha256sum md5sum od hexdump base64 seq expr for done fi esac } )`

	keywordCase = `'!'|time|coproc|if|then|elif|else|"fi"|while|until|for|select|"case"|"esac"|do|"done"|function|'{'|'}'|'[['|']]'`
	leadCase    = `"{"|"!"|"("|""|if|then|else|elif|do|while|until|builtin`
	prefixCase  = `'{'|'!'|if|then|elif|else|while|until|do`
	mutVerbCase = `rm|rmdir|mv|chmod|unlink|rename|chown|chgrp|setfacl`
	mutFindCase = `-delete|-exec|-execdir|-ok|-okdir`
	bodyCase    = `*cp*|*mv*|*rm*|*touch*|*truncate*|*tar*|*unzip*|*ln*|*tee*|*sed*|*install*|*rsync*|*dd*|*cd*|*pushd*|*git*|*commit*|*mktemp*`
	bodySkip    = `'!'|'{'|'}'|if|then|elif|else|fi|while|until|do|done`

	installValueCase = `-m|--mode|-o|--owner|-g|--group|-S|--suffix|--strip-program`
	rsyncValueCase   = `-e|-f|--filter|--exclude|--exclude-from|--include|--include-from|--files-from|--temp-dir|-T|--backup-dir|--link-dest|--compare-dest|--copy-dest|--partial-dir|--log-file|--log-file-format|--out-format|--password-file|--bwlimit|--timeout|--contimeout|--port|--address|--sockopts|--usermap|--groupmap|--chown|--rsync-path|--rsh|--protocol|--checksum-seed|--max-size|--min-size|--modify-window|--skip-compress|--chmod|-B|--block-size|-M|--remote-option|--suffix|--max-delete|--iconv|--compress-level|--checksum-choice|--write-batch|--only-write-batch|--read-batch|--stop-after`
	tarValueLetters  = `fCbLNTXFHIKVg`

	repointKeyCase = `remote.*.url|remote.*.pushurl|remote.*.receivepack|remote.*.uploadpack|\
        remote.*.vcs|url.*.insteadof|url.*.pushinsteadof|core.sshcommand|protocol.*`
	safeConfigCase = `color.*|column.*|advice.*|pretty.*|format.pretty|safe.directory|\
        user.name|user.email|core.quotepath|core.abbrev|init.defaultbranch|\
        i18n.logoutputencoding|log.date|log.decorate|log.abbrevcommit|log.follow|\
        log.showroot|log.mailmap|diff.renames|diff.renamelimit|diff.noprefix|\
        diff.mnemonicprefix|diff.algorithm|diff.context|diff.interhunkcontext|\
        diff.indentheuristic|diff.colormoved|diff.colormovedws|diff.statgraphwidth|\
        diff.relative|diff.suppressblankempty|grep.linenumber|grep.column|\
        grep.patterntype|grep.extendedregexp|grep.fullname|status.short|\
        status.branch|status.showuntrackedfiles|status.relativepaths|\
        status.aheadbehind|status.renames|gc.auto|maintenance.auto`
	pagerCase       = `""|cat|less|more|"less -R"|"less -FRX"`
	pagerSwitchCase = `true|false|yes|no|on|off|0|1`
	envProgramCase  = `GIT_EXTERNAL_DIFF|GIT_EXEC_PATH|GIT_CONFIG_PARAMETERS|GIT_SSH|\
        GIT_SSH_COMMAND|GIT_ASKPASS|GIT_PROXY_COMMAND|HOME|XDG_CONFIG_HOME|\
        SSH_ASKPASS|SSH_ASKPASS_REQUIRE|LESSOPEN|LESSCLOSE|LD_PRELOAD|\
        LD_AUDIT|LD_LIBRARY_PATH|BASH_ENV|ENV|PATH`
	gitReadCase = `""|status|log|diff|show|rev-parse|rev-list|ls-files|ls-tree|ls-remote|\
        cat-file|blame|annotate|grep|describe|shortlog|whatchanged|for-each-ref|\
        merge-base|name-rev|show-ref|show-branch|cherry|range-diff|diff-tree|\
        diff-files|diff-index|var|version|help|check-ignore|check-attr|\
        check-mailmap|check-ref-format|count-objects|fsck|verify-commit|\
        verify-tag|worktree|gc|prune|repack|pack-refs|\
        maintenance|commit-graph|multi-pack-index`
	tagReadCase = `-l|--list|--list=*|-v|--verify|--contains*|--no-contains*|\
                    --points-at*|--merged*|--no-merged*`
	branchWriteCase = `-u|--set-upstream-to|--set-upstream-to=*|--set-upstream|--unset-upstream|\
                    -t|--track|--track=*|-f|--force|-m|-M|--move|-c|-C|--copy|--edit-description|\
                    -d|-D|--delete`
	branchReadCase = `-l|--list|--show-current|--contains*|--no-contains*|--points-at*|--merged*|--no-merged*`
	configReadCase = `--get|--get-all|--get-regexp|--get-urlmatch|--get-color|--get-colorbool|-l|--list`
	configSetCase  = `--add|--unset|--unset-all|--replace-all|--rename-section|--remove-section|-e|--edit`
	configSkipCase = `-f|--file|--blob|--type|--default|--comment`
	pullFlagCase   = `-q|--quiet|-v|--verbose|--prune|--no-rebase|--tags|--no-tags|\
                    --stat|--no-stat|-n|--progress|--no-progress`
	xargsSafeCase = `add|stage|rm|checkout|restore|merge-base|ls-tree|ls-files|rev-parse|cat-file|status`
	gitValueCase  = `-C|-c|--git-dir|--work-tree|--namespace|--config-env|--super-prefix`

	tarNameCase = `tar|bsdtar|gtar|/usr/bin/tar|/bin/tar|/usr/bin/bsdtar`
	tarFlagCase = `-v|--verbose|-z|--gzip|--gunzip|-j|--bzip2|-J|--xz|--zstd|-p|\
            --preserve-permissions|-o|--no-same-owner|--no-same-permissions|\
            -k|--keep-old-files|--skip-old-files|-m|--touch`
	sinkCase       = `wc|head|tail|cksum|md5sum|sha1sum|sha256sum|sha512sum|b2sum|od|hexdump`
	secretNoCase   = `.env.example|.env.sample|.env.template|.env.dist`
	secretNameCase = `.env|.env.*|.envrc|id_rsa|id_ed25519|credentials.json|secrets.yaml|secrets.yml`
	secretMoreCase = `adc.json|application_default_credentials.json|credentials.db|access_tokens.db`
	secretExtCase  = `*.pem|*.key|*.p12|*.pfx`

	extractNoCase = `*'$('*|*'` + "`" + `'*|*'<('*|*'>('*|*PATH=*|*TAR_OPTIONS*|*alias*|*hash*|*enable*|*'()'*|*function*`
	moduleCase    = `*.py|*.pyc|*.pyo|*.so|*.pyd`
	flatStopCase  = `*'#'*|*'<<'*|*'` + "`" + `'*|*cd*|*pushd*|*popd*`
	tempCase1     = `/dev/null|/dev/null/*`
	tempCase2     = `/tmp|/tmp/*|/var/tmp|/var/tmp/*`
	tempCase3     = `/private/tmp|/private/tmp/*|/private/var/tmp|/private/var/tmp/*`
	tempCase4     = `/var/folders|/var/folders/*|/private/var/folders|/private/var/folders/*`
	tempCase5     = `*appdata/local/temp*`
	tempCase6     = `'$tmp'*|'$temp'*|'%temp%'*|'%tmp%'*`
)

var (
	sudoOptions    = []string{"ugpChDrRtTU", "AbEHiKknPSsB", "lVve", "user group host prompt close-from chdir role type command-timeout other-user chroot", "askpass background preserve-env set-home login non-interactive preserve-groups stdin shell reset-timestamp bell", "list version validate remove-timestamp edit help", "D", "chdir", "i", "login", "R", "chroot"}
	envOptions     = []string{"uCa", "i0v", "S", "unset chdir argv0", "ignore-environment null debug block-signal default-signal ignore-signal list-signal-handling", "split-string help version", "C", "chdir"}
	commandOptions = []string{"", "p", "vV", "", "", ""}
	execOptions    = []string{"a", "cl", "", "", "", ""}
	nohupOptions   = []string{"", "", "", "", "", "help version"}
	niceOptions    = []string{"n", "", "", "adjustment", "", "help version"}
	timeoutOptions = []string{"ks", "fpv", "", "kill-after signal", "foreground preserve-status verbose", "help version"}
	stdbufOptions  = []string{"ioe", "", "", "input output error", "", "help version"}
	chrootOptions  = []string{"", "", "", "groups userspec", "skip-chdir", "help version", "", "", "", "skip-chdir"}
)

var denyReasons = map[string]string{
	"main":                  `its repo is on main/master`,
	"primary-feature":       `its repo is the PRIMARY checkout on a feature branch`,
	"unreadable":            `its repo's branch state could not be read (failing closed)`,
	"cannot-canonicalise":   `the target path could not be canonicalised (failing closed)`,
	"unresolved-git-target": `a git -C/--git-dir/--work-tree/GIT_* env or cd target could not be resolved (failing closed)`,
	"repointed-remote":      `it runs a remote operation in a command that repoints a remote (a -c remote/url/protocol/core.sshCommand key, a GIT_CONFIG_COUNT/PARAMETERS/KEY_* env, or git remote add|set-url), which can reach the primary under an innocent name (failing closed)`,
	"unresolved-heredoc":    `a heredoc opener's terminator was never found in the command (failing closed — text after it cannot be safely classified)`,
	"home-reassigned":       `the command assigns HOME itself, so this ~ / \$HOME target cannot be resolved (failing closed)`,
	"unresolved-cd":         `a cd/pushd target in this command could not be resolved (failing closed — a later relative write cannot be classified against an unknown cwd)`,
	"marker-byte":           `the command carries a raw control byte (0x01-0x06 or 0x0e) the scanner uses as an internal marker, so its targets cannot be classified (failing closed; spell the byte as \$'\\xNN' instead)`,
	"shell-ambiguous":       `bash and zsh (or bash versions) read a \$'…' span in it differently, so its target cannot be classified (failing closed)`,
	"unclosed-expansion":    `a \${…} or \$[…] span never closes and a separator follows it, so the command after it cannot be read (failing closed)`,
	"unresolved-chroot":     `it runs behind a chroot (chroot DIR, sudo -R/--chroot) whose new root could not be resolved, so its targets cannot be classified (failing closed)`,
	"chroot-git":            `it runs a git write behind a chroot (chroot DIR, sudo -R/--chroot) other than /: its -C, --git-dir, --work-tree and GIT_* paths are not mapped into the new root, so its repo cannot be classified (failing closed)`,
	"unsafe-interp-body":    `an eval/bash -c/sh -c/zsh -c argument contains a write-shaped token whose target cannot be proven to stay outside the primary (failing closed)`,
	"ast-unresolved":        `the AST engine could not read the command (shfmt missing, a parse error, an unknown node kind or a control byte in a target), so its targets cannot be classified (failing closed)`,
	"worker-marker":         `it writes the repo-root .single-writer marker from a worker session, and that marker switches the single-writer barrier and this fence off for the whole repo`,
}

const (
	retryCase = `unresolved-cd|unresolved-heredoc|marker-byte|shell-ambiguous|unclosed-expansion|unresolved-git-target|ast-unresolved`

	gitAllowedText = `rewrites a protected checkout's tree, index, HEAD,
     refs or config. Allowed there: read-only git, fetch <remote>,
     pull --ff-only [<remote> [main|master]].)`

	featureText = `
    Feature work belongs in a worktree per CLAUDE.md, not a write into the
    PRIMARY checkout from a Bash/PowerShell-mediated command —
    the destination-based twin of block-edit-on-main.sh, covering the
    redirect/tee/sed -i/cp/mv/rm/touch/ln/git-commit surface that guard,
    wired only on Edit|Write|MultiEdit|NotebookEdit, cannot see.
      - run the command from a type/slug worktree, or
`
	workerText = `      - ask your chief by SendMessage if this repo should commit to main by design
        (a worker session cannot create the .single-writer marker), or
`
	bypassText = `      - set EDIT_ON_MAIN_OK=1 in the LAUNCHING shell (a per-call prefix cannot
        reach a hook process).
`
	retryText = `    Retry (shape, not destination): one write per Bash call, an absolute
    worktree path as the target, no cd/heredoc/$(…)/$VAR — body via a file.
`
	xargsText = `    xargs words land among git's arguments and may be options (--output=, -O):
    feed a target instead (xargs -I{} git -C {} log -1) or a cat-file object
    (xargs -I{} git cat-file -p {}), or loop over the words in a script file.
`
	programText = ` (runs a program: a -c/--config-env key off the safe list, a pager, --exec-path, --ext-diff/--textconv, --upload-pack, an ext:: URL or a program env such as GIT_EXTERNAL_DIFF/HOME, in any earlier statement)`
)
