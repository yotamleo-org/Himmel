# The reference extractor: the same model as parse.Extract, computed from
# `shfmt -ln bash --to-json`. gen-golden.sh runs it; the Go test compares.
def unbare: gsub("\\\\(?<c>(.|\n))"; if .c == "\n" then "" else .c end);
def undbl: gsub("\\\\(?<c>[$`\"\\\\\n])"; if .c == "\n" then "" else .c end);
def litpart:
  (.Type == "Lit")
  or (.Type == "SglQuoted" and (.Dollar | not))
  or (.Type == "DblQuoted" and (.Dollar | not) and all((.Parts // [])[]; .Type == "Lit"));
def wlit:
  if all(.Parts[]; litpart) then
    [.Parts[] | if .Type == "Lit" then (.Value // "") | unbare
                elif .Type == "SglQuoted" then .Value // ""
                else [(.Parts // [])[] | (.Value // "") | undbl] | join("") end] | join("")
  else null end;
def word: {lit: wlit, pos: (.Pos.Offset // 0), end: (.End.Offset // 0)};
def hdoc:
  {lit: (if all((.Parts // [])[]; .Type == "Lit") then [(.Parts // [])[] | .Value // ""] | join("") else null end),
   pos: (.Pos.Offset // 0), end: (.End.Offset // 0)};
{
  commands: [.. | objects | select(.Type == "CallExpr")
    | {assigns: [(.Assigns // [])[] | select(.Name) | .Name.Value], args: [(.Args // [])[] | word]}],
  redirects: [.. | objects | select(has("Redirs")) | .Redirs[]
    | {op: .Op, n: (if .N then .N.Value // "" else null end),
       word: (if .Word then .Word | word else null end),
       hdoc: (if .Hdoc then .Hdoc | hdoc else null end)}]
}
