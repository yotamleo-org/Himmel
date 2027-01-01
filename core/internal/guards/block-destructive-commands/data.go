package destructive

import "himmel/core/internal/shell"

const (
	exePrefix  = `["']?([a-z]:)?(([^[:space:]|;&(` + "`" + `"')]|[)][^({[:space:]])*[)]?[/\\])?`
	exePrefixX = `["']?([a-z]:)?([^[:space:]|;&` + "`" + `"']*[/\\])?`
	assign     = `[[:alnum:]_]+=('[^']*'|"[^"]*"|[^[:space:]|;&]*)`
	keyword    = `(do|then|else|elif|if|while|until|function[[:space:]]+[^[:space:]]+|[!]|[{])`

	singleQuoted = `'[^']*'`
	doubleQuoted = `"([^"\\]|\\.)*"`
	escaped      = `\\.`
	ansiQuoted   = `\$'([^'\\]|\\.)*'`
	bareChar     = `[^[:space:]'"\\$]`
	wordPart     = `(` + singleQuoted + `|` + doubleQuoted + `|` + escaped + `|` + bareChar + `|\$*` + ansiQuoted + `|\$+(` + doubleQuoted + `|` + escaped + `|` + bareChar + `))`
	wordStart    = `(` + singleQuoted + `|` + doubleQuoted + `|` + escaped + `|[^-[:space:]'"\\$]|\$*` + ansiQuoted + `|\$+(` + doubleQuoted + `|` + escaped + `|` + bareChar + `))`
	optValue     = `[[:space:]]+(` + wordStart + wordPart + `*\$*|` + singleQuoted + `|"[^"]*"|[^-[:space:]][^[:space:]]*)`
	optFlag      = `-(` + wordPart + `+\$*|[^[:space:]]+)`

	wrappers = `sudo([[:space:]]+` + optFlag + `(` + optValue + `)?)*` +
		`|env([[:space:]]+(` + optFlag + `(` + optValue + `)?|` + assign + `))*` +
		`|exec([[:space:]]+(-a` + optValue + `|` + optFlag + `))*` +
		`|timeout([[:space:]]+` + optFlag + `(` + optValue + `)?)*` + optValue +
		`|nohup([[:space:]]+--)?` +
		`|nice([[:space:]]+(-n` + optValue + `|--a[a-z-]*` + optValue + `|` + optFlag + `))*` +
		`|time([[:space:]]+(-[of]` + optValue + `|--[of][a-z-]*` + optValue + `|` + optFlag + `))*` +
		`|xargs([[:space:]]+(-[adeilnps]` + optValue + `|--[admp][a-z-]*` + optValue + `|` + optFlag + `))*` +
		`|cmd(\.exe)?([[:space:]]+/[[:alnum:]]+(:[[:alnum:]]+)?)*[[:space:]]+/c` +
		`|(powershell|pwsh)(\.exe)?([[:space:]]+-[^[:space:]]+)*[[:space:]]+-c[[:alnum:]]*`

	cmdPrefix  = `((` + assign + `|` + keyword + `|` + exePrefix + `(` + wrappers + `))[[:space:]]+)*` + exePrefix
	cmdPrefixX = `((` + assign + `|` + keyword + `|` + exePrefixX + `(` + wrappers + `))[[:space:]]+)*` + exePrefixX
	cmdPos     = `(^|[|;&(` + "`" + `]|[)][[:space:]]*[{])[[:space:]]*` + cmdPrefix

	rmPosFlag   = `[[:space:]]-(exec|execdir|ok|okdir|x|-exec|-exec-batch)[[:space:]]+` + cmdPrefixX
	rmPosPlain  = `(` + cmdPos + `)`
	rmPosBroad  = `(` + cmdPos + `|` + rmPosFlag + `)`
	moreWrapper = `(busybox(\.exe)?|command(\.exe)?([[:space:]]+-[-[:alnum:]]*)*|eval(\.exe)?|xargs\.exe([[:space:]]+(-[adeilnps]` + optValue +
		`|--[admp][a-z-]*` + optValue + `|` + optFlag + `))*|((ba|da|k|mk|z|a)?sh|fish)(\.exe)?([[:space:]]+` + optFlag + `(` + optValue +
		`)?)*[[:space:]]+-[[:alnum:]]*c[[:alnum:]]*)[[:space:]]+`
	massPrefix = cmdPrefixX + `(` + moreWrapper + cmdPrefixX + `)*`
	massPos    = cmdPos + `(` + moreWrapper + cmdPrefixX + `)*`

	schedVerbs = `(register|unregister|set|start|stop|disable|enable)-scheduledtask([^[:alnum:]_.-]|$)`
	gitPrefix  = cmdPos + `git(\.exe)?[[:space:]]+([^;&|]*[[:space:]])?`

	assignArg    = `[a-z_][a-z0-9_]*=[^[:space:]]*[[:space:]]+`
	pipePrefix   = `\|[[:space:]]*((sudo|env)[[:space:]]+((-[^[:space:]]+|` + assignArg + `)[[:space:]]*)*)*(` + assignArg + `)*`
	pipeShell    = `(ba|z|da|k|c|tc)?sh(\.exe)?([^[:alnum:]_.-]|$)`
	pipeInterp   = `(python[0-9.]*|nodejs|node|perl|ruby|php|deno|bun)(\.exe)?([[:space:]]+-[a-z]?)*[[:space:]]*($|[;&|)<>]|[0-9]+>)`
	pipeSink     = `(` + pipeShell + `|` + pipeInterp + `)`
	download     = `(^|[^[:alnum:]_.-])(curl|wget)(\.exe)?`
	notPathAfter = `([^[:alnum:]_./~-]|$)`

	runInterp = `(^|[^[:alnum:]_.-])(source|\.|(ba|z|da|k)?sh|python[0-9.]*|nodejs|node|perl|ruby)(\.exe)?[[:space:]]+(-[^[:space:]]+[[:space:]]+)*["']?(\./)?`
	runBare   = `(^|[;&|])[[:space:]]*["']?(\./)?`

	notWord = `[^a-z0-9_-]`
	gitArgs = `(^|[^[:alnum:]_.-])git(\.exe)?[[:space:]]+`
)

var (
	guestExec     = shell.NewERE(`^bash[ 	]+([A-Za-z0-9_./~-]*/)?scripts/vm/guest-exec\.sh[ 	]+[A-Za-z0-9_-]+([ 	]+--sudo|[ 	]+--timeout[ 	]+[0-9]+)*[ 	]+--([ 	]+'[^']*')+[ 	]*$`).Needs("guest-exec")
	leadExpansion = shell.NewERE(`(^[[:space:]]*|[;&|(` + "`" + `][[:space:]]*)(\$(\{[^}]*\}|[a-z_][a-z0-9_]*(:[a-z]|\[[^]]*\])*|[0-9#?*@!$-]))+[[:space:]]*`).Needs("$")
	vmPort        = shell.NewERE(`(^|[^[:alnum:]_.-])(ssh|scp|sftp)(\.exe)?[[:space:]][^;&|]*(-[[:alnum:]]*p[[:space:]]*|-o[[:space:]]*["']?port[=[:space:]]+|(ssh|scp|sftp)://[^[:space:]/]*:)(222[2-9]|22[3-9][0-9])([^0-9]|$)`).Needs("ssh", "scp", "sftp")
	plainText     = shell.NewERE(`^[[:space:]]*(echo|printf|:)([[:space:]][^];&|<>(){}` + "`" + `$\"*?[!#~']*)?$`)
	findVerb      = shell.NewERE(massPos + `find(\.exe)?[[:space:]]`).Needs("find")
	findRm        = shell.NewERE(`[[:space:]]-(exec|execdir|ok|okdir|x|-exec|-exec-batch)[[:space:]]+` + massPrefix + `rm(\.exe)?([^[:alnum:]_.-]|$)`).Needs("rm")
	xargsRm       = shell.NewERE(massPos + `xargs(\.exe)?([[:space:]]+(-[adeilnps]` + optValue + `|--[admp][a-z-]*` + optValue + `|` + optFlag + `))*[[:space:]]+` + massPrefix + `rm(\.exe)?([^[:alnum:]_.-]|$)`).Needs("xargs")
	openSingle    = shell.NewERE(`<<(-)?[[:space:]]*'([[:alnum:]_]+)'`).Needs("<<")
	openDouble    = shell.NewERE(`<<(-)?[[:space:]]*"([[:alnum:]_]+)"`).Needs("<<")
	commandRm     = shell.NewERE(`command( -[-[:alnum:]]*)* rm`).Needs("command")
	rmAnsiEscape  = shell.NewERE(`(^|[^[:alnum:]_.-])rm(\.exe)?([^|;&]*)\$'[^']*\\`).Needs("rm")

	rmShort     = `rm(\.exe)?([^[:alnum:]_.-][^|;&]*)?([[:space:]]|\$\{ifs\})['"]?-[[:alnum:]_]*r`
	rmLong      = `rm(\.exe)?([^[:alnum:]_.-]|$).*--r[a-z-]*([^[:alnum:]_-]|$)`
	rmDollar    = `rm(\.exe)?([^[:alnum:]_.-][^|;&]*)?([[:space:]]|\$\{ifs\})-[^[:space:]|;&]*\$`
	rmContinued = `rm(\.exe)?[[:space:]]*\\[[:space:]]*;+[[:space:]]*-[[:alnum:]_]*r`
	rmPlain     = newRmPatterns(rmPosPlain)
	rmBroad     = newRmPatterns(rmPosBroad)

	cdWord       = shell.NewERE(`(^|[^[:alnum:]_.-])cd([^[:alnum:]_.-]|$)`).Needs("cd")
	branchDelete = shell.NewERE(gitPrefix + `branch[[:space:]]+([^;&|]*[[:space:]])?-[a-z]*d`).Needs("branch")
	upperD       = shell.NewERE(`[[:space:]]-[A-Za-z]*D`)

	unresFilter     = shell.NewERE(notWord + `filter-branch` + notWord).Needs("filter-branch")
	unresReset      = shell.NewERE(notWord + `reset` + notWord).Needs("reset")
	unresHard       = shell.NewERE(`[[:space:]=]--h`).Needs("--h")
	unresClean      = shell.NewERE(notWord + `clean` + notWord).Needs("clean")
	unresCleanForce = shell.NewERE(`[[:space:]]-[a-z0-9]*f|[[:space:]]--f|requireforce`)
	unresPush       = shell.NewERE(notWord + `push` + notWord).Needs("push")
	unresPushForce  = shell.NewERE(`--force|[[:space:]]-[a-z0-9]*f|[[:space:]:=]\+`)
	gitOrGh         = shell.NewERE(`(^|[^a-z0-9_.-])(git|gh)(\.exe)?([^a-z0-9_-]|$)`).Needs("git", "gh")
	expansion       = shell.NewERE(`\$(\{[^}]*\}|[a-z_][a-z0-9_]*|[0-9#?*@!$-])`).Needs("$")
	configPair      = shell.NewERE(`^[a-z0-9-]+\.[^=/]+=`).Needs("=")

	unresGh       = shell.NewERE(`[^a-z0-9_-](secret|variable)[[:space:]]+(set|delete|remove)[^a-z0-9_-]|[^a-z0-9_-]workflow[[:space:]]+(disable|enable)[^a-z0-9_-]|[^a-z0-9_-]repo[[:space:]]+(delete|archive|unarchive|rename|transfer|edit)[^a-z0-9_-]|[^a-z0-9_-]release[[:space:]]+(delete|delete-asset)[^a-z0-9_-]|[^a-z0-9_-](ssh|gpg)-key[[:space:]]+(add|delete)[^a-z0-9_-]|[^a-z0-9_-]auth[[:space:]]+(logout|token)[^a-z0-9_-]|[^a-z0-9_-]pr[[:space:]]+merge[[:space:]].*--admin`).Needs("secret", "variable", "workflow", "repo", "release", "-key", "auth", "merge")
	unresGhMethod = shell.NewERE(`[^a-z0-9_-]api[[:space:]].*(-x[[:space:]]*|--method[[:space:]=]+)(delete|put|patch|post)`).Needs("api")
	unresGhPath   = shell.NewERE(`protection|rulesets|secrets|variables|/disable|/enable|/hooks|/keys|/transfer|/environments|repos/[^[:space:]/]+/[^[:space:]/]+([[:space:]]|/?$)`)

	bodyReset  = shell.NewERE(gitArgs + `reset[[:space:]]+--hard([^[:alnum:]_-]|$)`).Needs("reset")
	bodyClean  = shell.NewERE(gitArgs + `clean[[:space:]]+-[[:alnum:]_]*f`).Needs("clean")
	bodyFilter = shell.NewERE(gitArgs + `filter-branch([^[:alnum:]_-]|$)`).Needs("filter-branch")
	bodyPush   = shell.NewERE(gitArgs + `push([^[:alnum:]_.-].*)?$`).Needs("push")
	bodyPlus   = shell.NewERE(`[[:space:]]\+[^[:space:]]`).Needs("+")
	bodyOpener = shell.NewERE(`(^|[^<])<<(-?)[[:space:]]*([^[:space:]<>|&;()]+)`).Needs("<<")

	downloadTo = shell.NewERE(download+`[[:space:]]([^;&|]*[[:space:]])?(-[a-z]*o|--output|--output-document)[[:space:]=]*(["']([^"']+)["']|([[:alnum:]_./~-]+))`).Needs("curl", "wget")
)

type rmPatterns struct {
	short, long, dollar, continued *shell.ERE
}

func newRmPatterns(pos string) rmPatterns {
	return rmPatterns{
		short: shell.NewERE(pos + rmShort).Needs("rm"), long: shell.NewERE(pos + rmLong).Needs("rm"),
		dollar: shell.NewERE(pos + rmDollar).Needs("rm"), continued: shell.NewERE(pos + rmContinued).Needs("rm"),
	}
}

type rule struct {
	message  string
	patterns []*shell.ERE
}

func newRule(message string, needs []string, patterns ...string) rule {
	r := rule{message: message}
	for _, p := range patterns {
		r.patterns = append(r.patterns, shell.NewERE(p).Needs(needs...))
	}
	return r
}

var beforeGit = []rule{
	newRule("recursive Windows delete", []string{"/s"}, `(^|[^[:alnum:]_.-])(del|erase|rd|rmdir)(\.exe)?([^[:alnum:]_.-]|$)[^|;&]*/s([^[:alnum:]_.-]|$)`),
	newRule("disk/boot mutation", []string{"format", "diskpart", "bcdedit", "mkfs"}, cmdPos+`((format|diskpart|bcdedit)(\.exe)?([^[:alnum:]_.-]|$)|mkfs)`),
	newRule("disk wipe", []string{"cipher"}, `(^|[^[:alnum:]_.-])cipher(\.exe)?[[:space:]]+/w`),
	newRule("scheduled-task mutation", []string{"schtasks"}, cmdPos+`schtasks(\.exe)?[[:space:]]+(/create|/change|/delete|/end|/run|/config)([^[:alnum:]_.-]|$)`),
	newRule("scheduled-task mutation", []string{"-scheduledtask"}, cmdPos+schedVerbs, `(^|[{])[[:space:]]*["']?`+schedVerbs),
	newRule("scheduled-task mutation (com)", []string{"new-object"}, `(^|[|;&(={`+"`"+`])[[:space:]]*new-object[^|;&]*-c[[:alnum:]]*[[:space:]]*[:=]?[[:space:]]*[("']*schedule\.service([^[:alnum:]_.-]|$)`),
	newRule("process termination", []string{"taskkill", "stop-process", "pskill"}, cmdPos+`(taskkill|stop-process|pskill)(\.exe)?([^[:alnum:]_.-]|$)`),
	newRule("process termination", []string{"kill"}, `(^|[^[:alnum:]_.-])kill(\.exe)?[[:space:]]+-9`),
	newRule("process termination", []string{"kill"}, `(^|[^[:alnum:]_.-])kill[[:space:]]+(-(sig)?kill|(-[sn][[:space:]]*|--signal[=[:space:]][[:space:]]*)["']?((sig)?kill|9))([^[:alnum:]_]|$)`),
	newRule("system shutdown", []string{"shutdown", "reboot", "logoff"}, cmdPos+`(shutdown|reboot|logoff)(\.exe)?([^[:alnum:]_.-]|$)`),
	newRule("registry mutation", []string{"reg"}, `(^|[^[:alnum:]_.-])reg(\.exe)?[[:space:]]+(add|delete)([[:space:]]|$)`),
	newRule("permission mutation", []string{"icacls", "takeown"}, cmdPos+`(icacls|takeown)(\.exe)?([^[:alnum:]_.-]|$)`),
}

var tagDelete = newRule("git tag -d", []string{"tag"}, gitPrefix+`tag[[:space:]]+([^;&|]*[[:space:]])?(-[a-z]*d[a-z]*|--delete)([^[:alnum:]_.-]|$)`)

var afterGit = []rule{
	newRule("git update-ref -d", []string{"update-ref"}, gitPrefix+`update-ref[[:space:]]+([^;&|]*[[:space:]])?-d([^[:alnum:]_.-]|$)`),
	newRule("git reflog expire", []string{"reflog"}, gitPrefix+`reflog[[:space:]]+expire([^[:alnum:]_.-]|$)`),
	newRule("git gc --prune=now", []string{"--prune=now"}, gitPrefix+`gc[[:space:]]+([^;&|]*[[:space:]])?--prune=now`),
	newRule("git filter-repo", []string{"filter-repo"}, gitPrefix+`filter-repo([^[:alnum:]_.-]|$)`),
	newRule("git --no-verify", []string{"--no-verify"}, gitPrefix+`[^;&|]*--no-verify([^[:alnum:]_.-]|$)`),
	newRule("git core.hooksPath override", []string{"core.hookspath="}, gitPrefix+`-c[[:space:]]*core\.hookspath=`),
	newRule("chmod -x on .git/hooks", []string{"chmod"}, cmdPos+`chmod[[:space:]]+([^;&|]*[[:space:]])?[augo]*-x[^;&|]*\.git/hooks`),
	newRule("pre-commit uninstall", []string{"pre-commit"}, cmdPos+`pre-commit[[:space:]]+uninstall([^[:alnum:]_.-]|$)`),
	newRule("export DESTRUCTIVE_OK", []string{"destructive_ok="}, cmdPos+`export[[:space:]]+destructive_ok=`),
	newRule("remote exec pipe", []string{"curl", "wget"}, download+`[^|;&]*`+pipePrefix+pipeSink, download+`[^|;&]*\|[[:space:]]*tee[^|;&]*`+pipePrefix+pipeSink),
	newRule("remote exec substitution", []string{"curl", "wget"}, `(^|[^[:alnum:]_.-])(source|\.|eval|(ba|z|da|k)?sh|python[0-9.]*|nodejs|node|perl|ruby)(\.exe)?[[:space:]][^;&|]*(<\(|\$\(|`+"`"+`)[[:space:]]*(curl|wget)(\.exe)?([^[:alnum:]_.-]|$)`),
	newRule("remote exec iex", []string{"iex", "invoke-expression"}, `(^|[^[:alnum:]_.-])(iwr|irm|invoke-webrequest|invoke-restmethod|curl|wget)(\.exe)?[^|;&]*\|[[:space:]]*(iex|invoke-expression)([^[:alnum:]_.-]|$)`,
		`(^|[^[:alnum:]_.-])(iex|invoke-expression)[^;&|]*(iwr|irm|invoke-webrequest|invoke-restmethod)([^[:alnum:]_.-]|$)`),
}
var (
	hardOptions     = []string{"--h", "--ha", "--har", "--hard"}
	forceOptions    = []string{"--force", "--f", "--fo", "--for", "--forc"}
	checkoutSafe    = []string{"-b", "--orphan", "--ours", "--theirs", "-m", "--merge"}
	stagedOptions   = []string{"--st", "--sta", "--stag", "--stage", "--staged"}
	worktreeOptions = []string{"--w", "--wo", "--wor", "--work", "--workt", "--worktr", "--worktre", "--worktree"}
	sourceOptions   = []string{"--so", "--sou", "--sour", "--sourc", "--source"}
	sourceValues    = []string{"--so=", "--sou=", "--sour=", "--sourc=", "--source="}

	pushValueOptions = []string{"-o", "--push-option", "--receive-pack", "--exec", "--recurse-submodules"}

	gitValueOptions = []string{"-c", "-C", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env", "--attr-source", "--shallow-file"}
	gitPlaceOptions = []string{"--git-dir=", "--work-tree=", "--namespace=", "--super-prefix=", "--config-env=", "--attr-source=", "--shallow-file="}
	gitPlainOptions = []string{
		"-p", "-P", "--paginate", "--no-pager", "--no-replace-objects", "--literal-pathspecs", "--glob-pathspecs",
		"--noglob-pathspecs", "--icase-pathspecs", "--no-optional-locks", "--no-advice", "--no-lazy-fetch", "--exec-path",
		"--html-path", "--man-path", "--info-path", "-h", "--help", "-v", "--version",
	}
	gitPlainValues = []string{"--exec-path=", "--list-cmds="}
	requireForceOn = []string{
		"-c:clean.requireforce", "-c:clean.requireforce=true", "-c:clean.requireforce=1",
		"-c:clean.requireforce=yes", "-c:clean.requireforce=on",
	}
	remoteConfig = []string{"-c:remote.", "-c:url.", "-c:push.", "-c:branch.", "-c:include", "-c:core.worktree", "-c:core.bare"}

	ghVerbs = map[string][]string{
		"secret":   {"set", "delete", "remove"},
		"variable": {"set", "delete", "remove"},
		"workflow": {"disable", "enable"},
		"repo":     {"delete", "archive", "unarchive", "rename", "transfer", "edit"},
		"release":  {"delete", "delete-asset"},
		"ssh-key":  {"add", "delete"},
		"gpg-key":  {"add", "delete"},
		"auth":     {"logout", "token"},
		"alias":    {"set", "import"},
	}
	apiBodyOptions  = []string{"-f", "--field", "--raw-field", "--input"}
	apiBodyValues   = []string{"--field=", "--raw-field=", "--input=", "-f"}
	apiValueOptions = []string{"-h", "--header", "-q", "--jq", "-t", "--template", "--cache", "--hostname", "-p", "--preview"}
	writeMethods    = []string{"delete", "put", "patch", "post", "unres"}
	settingsRoots   = []string{"actions", "dependabot", "codespaces", "environments", "branches", "rulesets", "hooks", "keys"}

	accountPaths = []string{
		"user/keys", "user/keys/*", "user/gpg_keys", "user/gpg_keys/*", "user/ssh_signing_keys", "user/ssh_signing_keys/*",
		"orgs/*/rulesets", "orgs/*/rulesets/*", "orgs/*/actions/secrets", "orgs/*/actions/secrets/*",
		"orgs/*/actions/variables", "orgs/*/actions/variables/*", "orgs/*/hooks", "orgs/*/hooks/*",
	}
	repositoryPaths = []string{
		"", "rulesets", "rulesets/*", "hooks", "hooks/*", "keys", "keys/*", "collaborators", "collaborators/*",
		"branches/*/protection", "branches/*/protection/*",
		"actions/secrets", "actions/secrets/*", "actions/variables", "actions/variables/*",
		"actions/workflows/*/disable", "actions/workflows/*/enable", "actions/permissions", "actions/permissions/*",
		"dependabot/secrets", "dependabot/secrets/*", "codespaces/secrets", "codespaces/secrets/*",
		"environments", "environments/*", "transfer", "pages", "pages/*", "vulnerability-alerts", "automated-security-fixes",
	}
)
