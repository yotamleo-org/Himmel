package blockeditlivesettings

import "himmel/core/internal/shell"

var (
	assignRE           = shell.NewERE(`^[A-Za-z_][A-Za-z0-9_]*=`)
	sedAddressRE       = shell.NewERE(`^([0-9]+(,([0-9]+|\$))?|\$)`)
	agyConversationRE  = shell.NewERE(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
	t3WorktreeRE       = shell.NewERE(`\.t3/worktrees/([^[:space:];&|<>()]*)`)
	t3DirRE            = shell.NewERE(`(^|[^a-z0-9_.-])\.t3([^a-z0-9_.-]|$)`)
	settingsLeafGlobRE = shell.NewERE(`userdata/[^/[:space:];&|<>()]*[*?[{$]`)
	t3HomeRE           = shell.NewERE(`(~|\$home|\$\{home\})/\.t3(/userdata)?(/\.?)?([[:space:];&|)<>]|$)`)
	t3VarRE            = shell.NewERE(`\$\{?t3code_home\}?(/userdata)?(/\.?)?([[:space:];&|)<>]|$)`)
	registryHomeRE     = shell.NewERE(`(~[a-z0-9._-]*|\$home|\$\{home\}|[)` + "`" + `])/\.claude/sessions([^a-z0-9_.-]|$)`)
	registryVarRE      = shell.NewERE(`\$\{?claude_config_dir\}?/sessions([^a-z0-9_.-]|$)`)
	geminiRE           = shell.NewERE(`(~[a-z0-9._-]*|\$home|\$\{home\}|[)` + "`" + `])/\.gemini/config([^a-z0-9_.-]|$)`)
	t3AgyRE            = shell.NewERE(`(\.t3|\$\{?t3code_home\}?)/userdata/providers/antigravity([^a-z0-9_.-]|$)`)
	braceSequenceRE    = shell.NewERE(`^(-?[0-9]+\.\.-?[0-9]+|[A-Za-z]\.\.[A-Za-z])(\.\.-?[0-9]+)?$`)
	agyAssignRE        = shell.NewERE(`^[a-z_][a-z0-9_]*\+?=`)
	agyRedirectRE      = shell.NewERE(`&?[0-9]*[<>]+[&|]?[[:space:]]*[^[:space:]<>;&|()` + "`" + `]*`)
	agyGroupRE         = shell.NewERE(`[^[:space:];&|<>()$=][(]`)
	writeAPIRE         = shell.NewERE(`write_text|write_bytes|\.[[:space:]]*write(r|v|lines)?([[:space:]]*\(|[[:space:]])|writefile|appendfile|createwritestream|copyfile|cpsync|renamesync|symlink|hardlink|syswrite|json[[:space:]]*\.[[:space:]]*dump[[:space:]]*\(|shutil[[:space:]]*\.|fileutils[[:space:]]*\.|io[[:space:]]*\.[[:space:]]*write|os[[:space:]]*\.[[:space:]]*(replace|rename|link)|\.[[:space:]]*rename([[:space:]]*\(|[[:space:]])|\.[[:space:]]*touch[[:space:]]*\(|o_(wronly|rdwr|creat|trunc|append)|(open|fileio|fdopen|new|zipfile)(sync)?[[:space:]]*\((.*,)?[[:space:]]*(mode[[:space:]]*=[[:space:]]*)?['"][rbt]*[wax+][rbt+]*['"]|open[[:space:]]*\(?[^;]*['"](\+?>|\+<)|os[[:space:]]*\.[[:space:]]*(f?truncate|remove|unlink|rmdir|[lf]?chmod|l?chown|mkdir|makedirs|mknod|mkfifo)|\.[[:space:]]*(unlink|rmdir|[lf]?chmod|l?chown|mkdir|makedirs|f?truncate|rm|cp|link|mknod)(sync)?[[:space:]]*\(|\.[[:space:]]*replace[[:space:]]*\(([^,()]|\(([^()]|\(([^()]|\([^()]*\))*\))*\))*\)|(file|dir|pathname)[[:space:]]*\.[[:space:]]*(delete|unlink|truncate|l?chmod|l?chown|rename|mkfifo|mkdir|rmdir)|(f?truncate|unlink|rm|rmdir|link|[lf]?chmod|l?chown|mkdir|cp|write|writev)sync|(^|[^a-z0-9_.])(unlink|f?truncate|rename|chmod|chown|rmdir|mkdir|rm|cp|link|symlink|copy|move|rmtree|remove_tree|make_path|mkpath)[[:space:]]*\(|(^|[^a-z0-9_.])(unlink|f?truncate|rename)[[:space:]]+[$'"]|(^|[^a-z0-9_.])chmod[[:space:]]+[0-7]+[[:space:]]*,|file[[:space:]]*\.[[:space:]]*(open|new)[[:space:]]+[^;]*,[[:space:]]*['"][rbt]*[wax+]|inplace[[:space:]]*=[[:space:]]*(true|1)|\$\^i[[:space:]]*=|copy_stream|binwrite|::(wronly|rdwr|creat|trunc|append)|deno[[:space:]]*\.[[:space:]]*(write[a-z]*|remove|f?truncate|rename|copyfile|create|symlink|link|chmod|chown|mkdir)`)
	interpreterRE      = shell.NewERE(`(^|[^a-z0-9_.-])(python[0-9.]*|pypy[0-9.]*|node|nodejs|bun|deno|perl[0-9.]*|ruby[0-9.]*)([^a-z0-9_.-]|$)`)
	homeAPIRE          = shell.NewERE(`expanduser[[:space:]]*\(|expandvars[[:space:]]*\(|expand_path[[:space:]]*\(|homedir[[:space:]]*\(|(path|dir)[[:space:]]*\.[[:space:]]*home([^a-z0-9_]|$)|env[[:space:]]*\.[[:space:]]*home([^a-z0-9_]|$)|(environ|env|getenv)([[:space:]]*\.[[:space:]]*(get|fetch))?[[:space:]]*[[({][[:space:]]*['"]?home['"]?[[:space:]]*[])},]`)
	dynamicAPIRE       = shell.NewERE(`eval|exec|compile|getattr|setattr|__import__|importlib|__builtins__|function[[:space:]]*\(|require[[:space:]]*\(|import[[:space:]]*\(|subprocess|system|popen|spawn|child_process|fork|runpy|pickle|marshal|ctypes|runin`)
	interpreterWordRE  = shell.NewERE(`^(python[0-9.]*|pypy[0-9.]*|node|nodejs|bun|deno|perl[0-9.]*|ruby[0-9.]*)$`)
	pyFirstLineRE      = shell.NewERE(`^(python[0-9.]*)([[:space:]]+-[IBuEsSOq]+)*([[:space:]]+-)?[[:space:]]*<<[[:space:]]*('([A-Za-z_][A-Za-z0-9_]*)'|"([A-Za-z_][A-Za-z0-9_]*)")[[:space:]]*$`)
	pyExtraRE          = shell.NewERE(`filehandler|zipfile|tarfile|sqlite3|shelve|dbm|fileinput|mmap|logging|tempfile|builtins|operator|functools|contextlib|globals|locals|vars|__dict__|__class__|__subclasses__|__getattribute__|__getitem__|modules|methodcaller|attrgetter|redirect_|shutil|fileio|gzip|bz2|lzma|urlretrieve|dump[[:space:]]*\(|stream[[:space:]]*=|std(out|err)[[:space:]]*=([^=]|$)`)
	pyFromRE           = shell.NewERE(`(^|[;[:space:]])from[[:space:]]+[a-z0-9_.]+[[:space:]]+import`)
	pyBareOpenRE       = shell.NewERE(`(^|[^a-z0-9_])open($|[^a-z0-9_])`)
	pyDotOpenRE        = shell.NewERE(`\.[[:space:]]*open`)
	bareHeredocRE      = shell.NewERE(`<<([^-[:blank:]'"\\]|(-|-?[[:blank:]]+)[^[:blank:]'"\\])`)
	devicePathRE       = shell.NewERE(`^/+(dev|proc)/`)
	homeTargetRE       = shell.NewERE(`^(~|[$](HOME|PWD|[{](HOME|PWD)…[}])|"[$](HOME|PWD|[{](HOME|PWD)…[}])(/([^"$Z-a]|[_Za^]|\[|\])*)?")((/|"([^"$Z-a]|[_Za^]|\[|\])*"|'[^']*')(([^ -*;<>?Z-a{|}]|[#%_Za])|"([^"$Z-a]|[_Za^]|\[|\])*"|'[^']*')*)?$`)
	fileOptionRE       = shell.NewERE(`^(-[A-Za-z]*F|--fi)`)
	messageNameRE      = shell.NewERE(`\.(txt|md|msg)$`)
	unsafeMessageRE    = shell.NewERE(`(^|/)\.git/|^/(dev|proc)/`)
	pyOpenRE           = shell.NewERE(`open[[:space:]]*\([^(),*]*(\([^()]*\)[^(),]*)*(,[[:space:]]*['"][rbt]+['"][[:space:]]*)?(,[[:space:]]*encoding[[:space:]]*=[[:space:]]*['"][a-z0-9_-]+['"][[:space:]]*)?\)`)
	pyWriteOpenRE      = shell.NewERE(`open[[:space:]]*\([[:space:]]*['"]([^'"]*)['"][[:space:]]*,[[:space:]]*['"][wa][bt]?['"][[:space:]]*\)`)
	pyVarOpenRE        = shell.NewERE(`open[[:space:]]*\([[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*,[[:space:]]*['"][wa][bt]?['"][[:space:]]*\)`)
	gitWordRE          = shell.NewERE(`(^|[^a-z0-9_])git([^a-z0-9_]|$)`)
	nameRE             = shell.NewERE(`^[A-Za-z_][A-Za-z0-9_]*$`)
	printfNRE          = shell.NewERE(`%[-+ #0-9.*'hlLjzqt]*n`)
	namePrefixRE       = shell.NewERE(`^[A-Za-z_][A-Za-z0-9_]*`)
	foldRE             = shell.NewERE(`(^-[A-Za-z0-9]*|[[:space:]]-[A-Za-z0-9]*|^|[/[:space:]=:<>|;&(` + "`" + `])(([.{*?]|\[[^]/[:space:]]*\]|[@+!]?\(([^/[:space:];&<>()` + "`" + `]|\([^/[:space:];&<>()` + "`" + `]*\))*\)|\$\(([^()]|\([^()]*\))*\)|\$\{[^}/]*\}|` + "`" + `[^` + "`" + `]*` + "`" + `)([^/[:space:];&|<>()` + "`" + `]|\[[^]/[:space:]]*\]|\$\(([^()]|\([^()]*\))*\)|` + "`" + `[^` + "`" + `]*` + "`" + `|\(([^/[:space:];&<>()` + "`" + `]|\([^/[:space:];&<>()` + "`" + `]*\))*\))*)`)
	foldGateRE         = shell.NewERE(`[.{][^/[:space:]]*[][*?{}$(#^~` + "`" + `]|[*?[` + "`" + `]|\$[({]|/[@+!]?\(`)
	foldMainRE         = shell.NewERE(`(^-[A-Za-z0-9]*|[[:space:]]-[A-Za-z0-9]*|^|[/[:space:]=:<>|;&(` + "`" + `])([.{]([^/[:space:];&|<>()` + "`" + `]|\[[^]/[:space:]]*\]|\(([^/[:space:];&<>()` + "`" + `]|\([^/[:space:];&<>()` + "`" + `]*\))*\))*)`)
	foldMainGateRE     = shell.NewERE(`[.{][^/[:space:]]*[][*?{}$(#^~]`)
	hereToDescriptorRE = shell.NewERE(`>&[[:space:]]*([^12[:space:]-]|[12][^[:space:];&|)<>])`)
	quotedHereRE       = shell.NewERE(`<<-?[[:space:]]*['"\\]([A-Za-z0-9_]+)`)
	plainHereRE        = shell.NewERE(`<<-?[[:space:]]*([A-Za-z0-9_]+)`)
	openHereRE         = shell.NewERE(`(^|[^<])<<-?[[:space:]]*([A-Za-z0-9_]+)([[:space:];&|)>][^<]*)?$`)
	lastHereRE         = shell.NewERE(`<<(-?)[[:space:]]*([a-z0-9_]+)([[:space:];&|)>][^<]*)?$`)
	dataRunsRE         = shell.NewERE(`(^|[^-a-z0-9_./{$])(path|source|eval)([^-a-z0-9_./]|$)`)
	dataDotRE          = shell.NewERE(`(^|[;&|({[:space:]])\.[[:space:]]+[^=!<>|&[:space:]]`)
	dataShellRE        = shell.NewERE(`(^|[^-a-z0-9_.])(bash|sh|zsh|dash|ksh|mksh|ash|fish|python[0-9.]*|node|nodejs|perl|ruby|php|deno|bun|lua|tclsh|osascript)([^-a-z0-9_]|$)`)
	ghWriteRE          = shell.NewERE(`(^|[^a-z0-9_])gh([^a-z0-9_].*)?[^a-z0-9_-]((release|run|attestation)[[:space:]]+([^;&|]*[[:space:]])?download|(gist|repo)[[:space:]]+([^;&|]*[[:space:]])?clone)([^a-z0-9_-]|$)`)
	writeVerbRE        = shell.NewERE(`(^|[^a-z0-9_])(cp|mv|install|rsync|dd|tee|truncate)([^a-z0-9_]|$)`)
	linkVerbRE         = shell.NewERE(`(^|[^a-z0-9_])ln([^a-z0-9_]|$)`)
	tarVerbRE          = shell.NewERE(`(^|[^a-z0-9_])(g?tar|bsdtar)([^a-z0-9_]|$)`)
	unzipVerbRE        = shell.NewERE(`(^|[^a-z0-9_])unzip([^a-z0-9_]|$)`)
	checkoutVerbRE     = shell.NewERE(`(^|[^a-z0-9_])(checkout|restore)([^a-z0-9_]|$)`)
	ghWordRE           = shell.NewERE(`(^|[^a-z0-9_])gh([^a-z0-9_]|$)`)
	zshNameRE          = shell.NewERE(`(^|[/[:space:]=:<>|;&(` + "`" + `])([.{*?[][^/[:space:];&|<>()` + "`" + `]*[(#^~` + "`" + `]|\$\(([^()]|\([^()]*\))*\)[^/[:space:];&|<>()` + "`" + `$])|/[@+!]?\([^/[:space:];&<>()` + "`" + `]*[|)#^~]`)
)

var (
	subscriptRE     = shell.NewERE(`^[A-Za-z_][A-Za-z0-9_]*\[`)
	plainPairRE     = shell.NewERE(`\{[^{}]*\}`)
	upperAssign     = shell.NewERE(`^[A-Za-z_][A-Za-z0-9_]*=`)
	optionWordRE    = shell.NewERE(`[[:space:]+-]o[[:space:]]`)
	foldStripRE     = shell.NewERE(`\$\{[^}]*\}|\$[A-Za-z_0-9]+|\[[^]]*\]`)
	hereTargetRE    = shell.NewERE(`>[>|]?[[:space:]]*([^[:space:];&|<>()]+)`)
	groupPipedRE    = shell.NewERE(`(^|[;&[:space:]])(\}|\)|done|fi|esac)[[:space:]]*([0-9]*[<>]|\|)`)
	definesRE       = shell.NewERE(`(^|[^a-z0-9_])(alias|hash|enable|function|exec|coproc)([^a-z0-9_]|$)`)
	redefinesRE     = shell.NewERE(`(^|[^a-z0-9_])(cat|tee|git|gh)[[:space:]]*\([[:space:]]*\)`)
	projectKeyRE    = shell.NewERE(`^JIRA_PROJECT_KEY=[A-Za-z0-9_]+$`)
	pyNotPlainRE    = shell.NewERE("[^\t\n -~]")
	pyAliasRE       = shell.NewERE("(^|[;[:space:]])import[[:space:]][^;\n]*[[:space:]]as[[:space:]]")
	pyFolderRE      = shell.NewERE(`^cd[[:space:]]+([^[:space:]]+)[[:space:]]*&&[[:space:]]*(python.*)$`)
	pyAnyOpenRE     = shell.NewERE(`open[[:space:]]*\(`)
	pyStringRE      = shell.NewERE(`'[^']*'|"[^"]*"`)
	pyWriteCallRE   = shell.NewERE(`\.[[:space:]]*write(lines)?[[:space:]]*\(`)
	pyImportLineRE  = shell.NewERE(`^[[:space:]]*import[[:space:]]+` + pyModules + `([[:space:]]*,[[:space:]]*` + pyModules + `)*[[:space:]]*$`)
	pyImportRE      = shell.NewERE(`(^|;)[[:space:]]*import[[:space:]]+` + pyModules + `([[:space:]]*,[[:space:]]*` + pyModules + `)*[[:space:]]*(;|$)`)
	pyFromImportRE  = shell.NewERE(`(^|[;[:space:]])from[[:space:]]+(pathlib|json|collections|itertools|datetime|re|sys|os\.path)[[:space:]]+import[[:space:]]+[a-z0-9_, ]+`)
	pyOSNameRE      = shell.NewERE(`(^|[^a-z0-9_.])os\.(path|environ|getenv|getcwd|listdir|stat|sep|walk|scandir|fspath)([^a-z0-9_]|$)`)
	pyTextReplaceRE = shell.NewERE(`\.[[:space:]]*replace[[:space:]]*\([[:space:]]*('[^']*'|"[^"]*")[[:space:]]*,[[:space:]]*('[^']*'|"[^"]*")[[:space:]]*\)`)
	teeBashRE       = shell.NewERE(`(^|[^a-z0-9_.-])tee($|[^a-z0-9_./-])`)
	teeRE           = shell.NewERE(`(^|[^a-z0-9_])tee($|[^a-z0-9_])`)
	rgPreRE         = shell.NewERE(`[[:space:]]--pre(-glob)?($|[[:space:]=])`)
	traversalRE     = shell.NewERE(`(^|[^a-z0-9_])\.\.|\.\.([^a-z0-9_]|$)`)
	dotClaudeRE     = shell.NewERE(`\.claude([^a-z0-9_.-]|$)`)
	homeClaudeRE    = shell.NewERE(`(~[a-z0-9._-]*|\$home|\$\{home([^a-z0-9_}][^}]*)?\}|[)` + "`" + `])/\.claude([^a-z0-9_.-]|$)`)
	changeFolderRE  = shell.NewERE(`(^|[^a-z0-9_])(cd|pushd|popd)([^a-z0-9_]|$)`)
	folderOptionRE  = shell.NewERE(`(^|[^A-Za-z0-9_-])(-C|--chdir)([^A-Za-z0-9_-]|$)`)
	braceGroupRE    = shell.NewERE(`\{[^{}]*,[^{}]*\}`)
	braceDotRE      = shell.NewERE(`\{[^{}]*\.[^{}]*\}`)
	braceEmptyRE    = shell.NewERE(`\{,|,\}|,,`)
	dashWordRE      = shell.NewERE(`^-[a-z0-9]+$`)
	tarAnyCaseRE    = shell.NewERE(`(^|[^a-zA-Z0-9_])(g?tar|bsdtar)([^a-zA-Z0-9_]|$)`)
)

var reservedWords = []string{"!", "{", "if", "then", "else", "elif", "while", "until", "do", "coproc", "nocorrect", "noglob", "-", "time"}

var shells = []string{"bash", "sh", "zsh", "dash", "ksh", "mksh", "ash", "fish"}

var sensitiveNames = []string{
	"PATH", "IFS", "HOME", "SHELL", "ENV", "CDPATH", "TMPDIR", "TZ", "LANG", "LANGUAGE", "POSIXLY_CORRECT",
	"EDITOR", "VISUAL", "PAGER", "GCONV_PATH", "LOCPATH", "NLSPATH", "GLIBC_TUNABLES", "SHELLOPTS",
	"GLOBIGNORE", "EXECIGNORE", "FIGNORE", "FUNCNEST", "OPTIND", "OPTERR", "TIMEFORMAT", "INPUTRC",
	"TERM", "TERMINFO", "TERMCAP", "COLUMNS", "LINES", "MAIL", "MAILPATH", "HOSTFILE", "auto_resume", "histchars",
	"BASH*", "LD_*", "DYLD_*", "MALLOC*", "LESS*", "*PAGER*", "GIT_*", "SSH*", "GREP*", "RIPGREP*", "JQ_*",
	"TAR_*", "UNZIP*", "ZIPINFO*",
	"LC_*", "XDG_*", "_POSIX*", "HIST*", "COMP*", "PS0", "PS1", "PS2", "PS3", "PS4", "PS5", "PS6", "PS7", "PS8", "PS9", "PROMPT*",
}

var wrappers = []string{
	"env", "sudo", "doas", "xargs", "command", "builtin", "exec", "nohup", "nice", "ionice", "timeout", "stdbuf",
	"setsid", "taskset", "chrt", "unbuffer", "time", "noglob", "nocorrect",
}

var valueOptions = map[string][]string{
	"sudo": {"-u", "-g", "-h", "-p", "-c", "-d", "-r", "-t", "-a", "--user", "--group", "--host", "--prompt", "--close-from",
		"--chdir", "--role", "--type", "--other-user", "--command-timeout", "--chroot", "--auth-type", "--login-class"},
	"doas":    {"-u", "-c"},
	"env":     {"-u", "-c", "-s", "-a"},
	"timeout": {"-s", "-k", "--signal", "--kill-after"},
	"nice":    {"-n", "--adjustment"},
	"ionice":  {"-c", "-n", "-p", "-u", "--class", "--classdata"},
	"stdbuf":  {"-i", "-o", "-e"},
	"xargs": {"-i", "-l", "-n", "-p", "-s", "-d", "-e", "-a", "--arg-file", "--delimiter", "--max-args", "--max-procs",
		"--max-chars", "--max-lines", "--process-slot-var"},
	"exec":    {"-a"},
	"time":    {"-f", "-o", "--format", "--output"},
	"taskset": {"-c"},
	"chrt":    {"-p"},
}

var envOptions = []string{
	"ignore-environment", "null", "unset", "chdir", "split-string", "argv0", "debug",
	"default-signal", "ignore-signal", "block-signal", "list-signal-handling", "help", "version",
}
