package maincheckout

import (
	"regexp"
	"strings"
)

// The patterns and word lists of the script's jq program, unchanged. In jq
// `$` also stands before a newline at the end of the text, and `\s` knows
// every Unicode space.
const (
	astDottedRE     = `^(/|\./|\.\./|\.$|\.\.$)`
	astDirNameRE    = `(/|/\.|/\.\.)$|^\.\.?$`
	astGlobTailRE   = `[*?\[].*$`
	astChangingRE   = `(^|[\s;&|(])(rm|rmdir|mv|chmod|unlink|find|xargs)([\s;&|)]|$)`
	astWritingRE    = `>|(^|[^A-Za-z0-9_-])(tee|sed|cp|mv|rm|touch|truncate|ln|install|rsync|dd|tar|git|eval|bash|sh|zsh|dash|ksh|cd|pushd)([^A-Za-z0-9_-]|$)`
	astVariableRE   = `\$[A-Za-z_{@*#?0-9!-]`
	astDescriptorRE = `^([0-9]+|-)$`
	astSedValueRE   = `^-[ef].|^--expression=|^--file=`
	astDashRE       = `^-.`
	astInstallDirRE = `^-t.`
	astTarFlagsRE   = `^[a-zA-Z]+$`
	astCdOptionRE   = `^-[PLe@]+$`
	astCdPhysicalRE = `^-[a-zA-Z@]*P`
	astCdStackRE    = `^[+-][0-9]`
	astShowsRE      = `^-[a-zA-Z]*[vV]`
	astTaskPidRE    = `^-[a-z]*p`
	astEnvOptionRE  = `^-[i0v]*([CSua].*)?$`
	astEnvPartsRE   = `^-(?<f>[i0v]*)(?<l>[CSua]?)(?<v>.*)$`
	astAssignRE     = `^[A-Za-z_][A-Za-z0-9_]*=`
	astSudoOptionRE = `^-[AbBEeHiKklnPSsVv]*([CDghpRrTtUu].*)?$`
	astSudoPartsRE  = `^-(?<f>[AbBEeHiKklnPSsVv]*)(?<l>[CDghpRrTtUu]?)(?<v>.*)$`
	astMovesRE      = `(^|[^A-Za-z0-9_])(cd|pushd|popd)([^A-Za-z0-9_]|$)`
	astCommandRE    = `^-[a-zA-Z]*c$`
	astShellBodyRE  = `^-[a-zA-Z]*c[a-zA-Z]*$`
	astGrepWriteRE  = `^--(filter|save-config)`
	astGitDirRE     = `/\.git/*$`

	readerWords    = `"cat", "head", "tail", "tac", "less", "more", "nl", "od", "xxd", "strings", "base64", "sed", "awk", "cut", "sort", "uniq", "tr", "grep", "jq", "yq", "rev", "paste"`
	gitReaderWords = `"log", "show", "cat-file", "blame", "grep", "diff", "rev-list", "notes", "var", "config", "describe", "for-each-ref", "shortlog", "format-patch", "archive"`
	shellWords     = `"bash","sh","zsh","dash","ksh","rbash","mksh","ash","busybox"`
	xargsWords     = `"-I","-L","-n","-P","-s","-d","-E","-a","--arg-file","--delimiter","--max-args","--max-procs","--max-chars","--max-lines","--replace","--eof"`
	sudoWords      = `"--user","--group","--close-from","--host","--prompt","--other-user","--role","--type","--command-timeout"`
	tarWriteWords  = `"--create","--append","--update","--catenate","--concatenate","--delete"`
	gitSkipWords   = `"--work-tree","-c","--namespace","--config-env","--exec-path","--super-prefix"`
)

var (
	astDotted     = jqPattern(astDottedRE)
	astDirName    = jqPattern(astDirNameRE)
	astGlobTail   = jqPattern(astGlobTailRE)
	astChanging   = jqPattern(astChangingRE)
	astWriting    = jqPattern(astWritingRE)
	astVariable   = jqPattern(astVariableRE)
	astDescriptor = jqPattern(astDescriptorRE)
	astSedValue   = jqPattern(astSedValueRE)
	astDash       = jqPattern(astDashRE)
	astInstallDir = jqPattern(astInstallDirRE)
	astTarFlags   = jqPattern(astTarFlagsRE)
	astCdOption   = jqPattern(astCdOptionRE)
	astCdPhysical = jqPattern(astCdPhysicalRE)
	astCdStack    = jqPattern(astCdStackRE)
	astShows      = jqPattern(astShowsRE)
	astTaskPid    = jqPattern(astTaskPidRE)
	astEnvOption  = jqPattern(astEnvOptionRE)
	astEnvParts   = jqPattern(astEnvPartsRE)
	astAssign     = jqPattern(astAssignRE)
	astSudoOption = jqPattern(astSudoOptionRE)
	astSudoParts  = jqPattern(astSudoPartsRE)
	astMoves      = jqPattern(astMovesRE)
	astCommand    = jqPattern(astCommandRE)
	astShellBody  = jqPattern(astShellBodyRE)
	astGrepWrite  = jqPattern(astGrepWriteRE)
	astGitDir     = jqPattern(astGitDirRE)

	readerSet    = jqWords(readerWords)
	gitReaderSet = jqWords(gitReaderWords)
	shellSet     = jqWords(shellWords)
	xargsValues  = jqWords(xargsWords)
	sudoSkipSet  = jqWords(sudoWords)
	tarWriteSet  = jqWords(tarWriteWords)
	gitSkipSet   = jqWords(gitSkipWords)
)

// jqPattern compiles a jq pattern. The newline `$` may leave behind is group 1
// of a pattern without groups of its own.
func jqPattern(text string) *regexp.Regexp {
	var b strings.Builder
	class := false
	for i := 0; i < len(text); i++ {
		switch c := text[i]; {
		case c == '\\' && i+1 < len(text):
			i++
			if text[i] == 's' {
				b.WriteString(`\t-\r \x{85}\p{Z}`)
				continue
			}
			b.WriteByte('\\')
			b.WriteByte(text[i])
		case c == '[' && !class:
			class = true
			b.WriteByte(c)
		case c == ']' && class:
			class = false
			b.WriteByte(c)
		case c == '$' && !class:
			b.WriteString(`(\n?)\z`)
		default:
			b.WriteByte(c)
		}
	}
	return regexp.MustCompile(b.String())
}

type wordList []string

func (l wordList) has(w string) bool { return oneOf(w, l...) }

func jqWords(text string) (out wordList) {
	for w := range strings.SplitSeq(text, ",") {
		out = append(out, strings.Trim(w, ` "`))
	}
	return out
}
