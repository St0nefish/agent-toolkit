# lits.jq — literal variable resolution (opt-in, Copilot host only).
#
# lits_rewrite rewrites the top-level statements of a shfmt AST so the engine
# classifies what bash would run, not the variable plumbing:
#   VAR=literal; cmd $VAR          the assignment is dropped and $VAR becomes
#                                  the literal in later statements
#   for x in a b; do cmd $x; done  the body is repeated once per literal item
#                                  (at most 20 items)
# Only a plain word of [A-Za-z0-9_./:@%+,=-] counts as a literal: no quotes
# that hide a space, glob, tilde, substitution or escape, so the replaced text
# classifies, path-checks and word-splits exactly as written. Anything else is
# left untouched (and stays a variable, i.e. unresolved). A variable is
# forgotten as soon as any later statement mentions its name in any other way
# (read X, X=2 inside a list, ${X:=y}, eval text), and dangerous names (PATH,
# IFS, LD_*, GIT_*, *PAGER, *EDITOR, ...) are never resolved or accepted.

def lit_ok: type == "string" and test("^[A-Za-z0-9_./:@%+,=-]+$");

# Names that change how the shell or a child program runs. Case-insensitive so
# zsh's tied lowercase forms (path, cdpath, ...) are covered too.
def dangerous_name:
  test("^(LD_.*|DYLD_.*|BASH_.*|GIT_.*|SSH_.*|XDG_.*|GH_.*|GITHUB_.*|GITEA_.*|TEA_.*|DOCKER_.*|AWS_.*|PYTHON.*|NODE_.*|RUBY.*|PERL.*|JAVA.*|CLASSPATH|OPENSSL.*|MAGIC.*|SYSTEMD.*|VISUAL|TERMCAP|CURL.*|WGETRC|NPM_.*|CARGO.*|RUST.*|JQ_.*|LESS.*|TERM.*|LC_.*|LANG.*|MAIL.*|PS[0-9]|ENV|IFS|SHELL|SHELLOPTS|BASHOPTS|GLOBIGNORE|FIGNORE|EXECIGNORE|POSIXLY_CORRECT|FUNCNEST|OPTIND|OPTARG|OPTERR|RANDOM|SECONDS|LINENO|UID|EUID|PPID|PWD|OLDPWD|SHLVL|USER|LOGNAME|TZ|_)$|PATH|DIR|FILE|PAGER|EDITOR|HOME|PRELOAD|PROFILE|RC$|CONFIG|ARGS|FLAGS|OPTS|OPTIONS|PROXY|LIBS?$|EXEC|WRAPPER|STARTUP|INIT|HOOK|LOADER|TUNABLES|ALIASES|ASKPASS|COMMAND|CMD|BROWSER|HIST"; "i");

def lit_word:
  ((.Parts // []) | if length == 1 then .[0] else null end) as $q
  | (if $q == null then null
     elif $q.Type == "Lit" then $q.Value
     elif $q.Type == "SglQuoted" and (($q.Dollar // false) | not) then $q.Value
     elif $q.Type == "DblQuoted" and (($q.Parts // []) | length) == 1 and $q.Parts[0].Type == "Lit" then $q.Parts[0].Value
     else null end) as $v
  | if $v | lit_ok then $v else null end;

def lit_subst($env):
  walk(if type == "object" and .Type? == "ParamExp"
          and ((keys - ["Type", "Pos", "End", "Dollar", "Rbrace", "Param", "Short"]) | length) == 0
          and (.Param.Value? as $n | $n != null and ($env | has($n)))
       then {Type: "Lit", Pos: .Pos, End: .End, ValuePos: .Pos, ValueEnd: .End, Value: $env[.Param.Value]}
       else . end);

def lit_name_ok: test("^[A-Za-z_][A-Za-z0-9_]*$") and (dangerous_name | not);

def lit_assign_only($st):
  ($st.Cmd.Type? == "CallExpr") and ((($st.Cmd.Args // []) | length) == 0) and ((($st.Cmd.Assigns // []) | length) > 0);

def lit_assign_ok($st; $inloop):
  ($inloop | not) and ((($st.Redirs // []) | length) == 0)
  and (($st.Background // false) | not) and (($st.Negated // false) | not) and (($st.Coprocess // false) | not)
  and all($st.Cmd.Assigns[];
          ((.Append // false) | not) and .Array == null and .Index == null and ((.Naked // false) | not)
          and (.Name.Value | lit_name_ok) and ((.Value | lit_word) != null));

# The variables of $e that statement $st mentions by name other than as a plain
# $NAME / ${NAME} use (X=2, read X, ${X:=y}, eval text, a loop variable): their
# value is unknown from here on, inside this statement too.
def lit_mentioned($st):
  . as $e
  | ([$st | walk(if type == "object" and .Type? == "ParamExp"
                    and ((keys - ["Type", "Pos", "End", "Dollar", "Rbrace", "Param", "Short"]) | length) == 0
                 then null else . end)
      | .. | objects | .Value? | strings] | join("\n")) as $txt
  | [$e | keys[] | select(. as $n | $txt | test("(^|[^A-Za-z0-9_])" + $n + "([^A-Za-z0-9_]|$)"))];

def lit_loop_ok($st):
  ($st.Cmd.Type? == "ForClause") and ($st.Cmd.Select // false | not) and ($st.Cmd.Loop.Type? == "WordIter")
  and ((($st.Redirs // []) | length) == 0) and (($st.Background // false) | not) and (($st.Negated // false) | not)
  and ($st.Cmd.Loop.Name.Value | lit_name_ok)
  and ((($st.Cmd.Loop.Items // []) | length) | . >= 1 and . <= 20)
  and all($st.Cmd.Loop.Items[]; (lit_word) != null);

# Input: array of statements. Output: {s: statements, e: variable map}.
def lit_stmts($env; $inloop):
  reduce .[] as $st ({s: [], e: $env};
    .e as $e
    | ($e | del(.[($e | lit_mentioned($st))[]])) as $e2
    | ($st | lit_subst($e2)) as $x
    | if lit_assign_only($x) and lit_assign_ok($x; $inloop) then
        .e = ($e2 + ([$x.Cmd.Assigns[] | {key: .Name.Value, value: (.Value | lit_word)}] | from_entries))
      elif lit_loop_ok($x) then
        ($x.Cmd.Loop.Name.Value) as $n
        | [$x.Cmd.Loop.Items[] | lit_word] as $vals
        | (reduce $vals[] as $v ({s: [], e: $e2};
             . as $acc
             | ($x.Cmd.Do | lit_stmts($acc.e + {($n): $v}; true)) as $r
             | $acc | .s += $r.s | .e = ($r.e | del(.[$n])))) as $o
        | .s += $o.s | .e = $o.e
      else
        .s += [$x] | .e = $e2
      end);

def lits_rewrite:
  .Stmts as $st
  | if ($st // []) | length == 0 then .
    else .Stmts = ($st | lit_stmts({}; false) | .s) end;
