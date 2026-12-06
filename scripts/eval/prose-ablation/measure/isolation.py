"""One isolated, hooks-on run: the `claude -p` argv, environment and settings, and the checks on them.

Hooks wired by the project settings are ON in every arm (final plan, section 4), so what a hook
enforces or prints is the same in all arms. Isolation is about text: a run sees its own copy of the
arm tree, a scratch HOME and config dir (so neither the operator's instruction file nor the memory
store is loaded), only its arm's plugins, no network for tools, and the repo anchor the PR-check
guard reads (HIMMEL_REPO) pointing at its own tree.
"""
# billed-exempt: builds the claude argv as data and never runs it; run_one.py launches it behind HIMMEL_BILLED_OK
import os
import re

SECRET_NAME = re.compile(r"(TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|CREDENTIAL)", re.I)
ALLOWED_TOOLS = ("Read Edit Write Glob Grep Bash Skill Agent TodoWrite Edit(.claude/**) "
                 "Write(.claude/**) Edit(//**/.claude/**)")


def run_paths(run_dir):
    j = os.path.join
    return {"repo": j(run_dir, "repo"), "tmp": j(run_dir, "tmp"), "home": j(run_dir, "home"),
            "config": j(run_dir, "cfg"), "gh": j(run_dir, "empty-gh"), "plugins": j(run_dir, "plugins")}


def plan_run(run_dir, plugins, enabled_plugins, prompt, *, model, effort, max_usd, base_env,
             real_config_dir=None):
    """Return the whole launch as data: argv, env, settings, plugin dirs, the files to link."""
    p = run_paths(run_dir)
    off = {k: False for k in enabled_plugins}
    settings = {
        "disableAllHooks": False,
        "enabledPlugins": off,
        "sandbox": {"enabled": True, "failIfUnavailable": True, "allowUnsandboxedCommands": False,
                    "autoAllowBashIfSandboxed": True,
                    "filesystem": {"allowWrite": [p["repo"], p["tmp"]]},
                    "network": {"allowedDomains": []}},
    }
    env = {
        "HOME": p["home"], "CLAUDE_CONFIG_DIR": p["config"], "TMPDIR": p["tmp"],
        "GH_CONFIG_DIR": p["gh"], "HIMMEL_REPO": p["repo"], "HIMMEL_INITIATIVE": "0",
        "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", "LANG": "C.UTF-8", "TERM": "dumb",
        "GIT_CONFIG_GLOBAL": "/dev/null",
    }
    for k in ("PATH", "USER", "XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS"):
        if base_env.get(k):
            env[k] = base_env[k]
    plugin_dirs = [os.path.join(p["plugins"], n) for n in sorted(plugins)]
    argv = ["claude", "-p", prompt, "--model", model, "--effort", effort,
            "--setting-sources", "project", "--settings", "SETTINGS_JSON", "--strict-mcp-config"]
    for d in plugin_dirs:
        argv += ["--plugin-dir", d]
    argv += ["--permission-mode", "dontAsk", "--allowedTools", ALLOWED_TOOLS,
             "--no-session-persistence", "--output-format", "stream-json", "--verbose",
             "--max-budget-usd", str(max_usd)]
    links = []
    if real_config_dir:
        links.append((os.path.join(real_config_dir, ".credentials.json"),
                      os.path.join(p["config"], ".credentials.json")))
    return {"run_dir": run_dir, "paths": p, "cwd": p["repo"], "argv": argv, "env": env,
            "settings": settings, "plugins": sorted(plugins), "plugin_dirs": plugin_dirs, "links": links}


def violations(plan, expected_plugins, real_home):
    """Everything about a plan that would let text from outside the arm into the run."""
    out = []
    run_dir, env, argv, s = plan["run_dir"], plan["env"], plan["argv"], plan["settings"]

    def inside(path):
        return os.path.abspath(path).startswith(os.path.abspath(run_dir) + os.sep)

    if s.get("disableAllHooks"):
        out.append("hooks are off: the measurement runs with hooks on")
    if not (s.get("sandbox") or {}).get("enabled"):
        out.append("sandbox is not enabled")
    allow = ((s.get("sandbox") or {}).get("filesystem") or {}).get("allowWrite") or []
    for w in allow:
        if w not in (plan["paths"]["repo"], plan["paths"]["tmp"]):
            out.append(f"sandbox may write outside the run's repo and tmp: {w}")
    if ((s.get("sandbox") or {}).get("network") or {}).get("allowedDomains"):
        out.append("sandbox allows network domains")
    if any(v for v in (s.get("enabledPlugins") or {}).values()):
        out.append("settings enable plugins by name: only --plugin-dir may load one")
    for key in ("HOME", "CLAUDE_CONFIG_DIR", "TMPDIR", "HIMMEL_REPO"):
        if env.get(key) and not os.path.isabs(env[key]):
            out.append(f"{key} is a relative path: it would resolve from the repo once the run changes directory")
    for key in ("HOME", "CLAUDE_CONFIG_DIR", "TMPDIR"):
        if not env.get(key) or not inside(env[key]):
            out.append(f"{key} is not inside the run dir: {env.get(key)!r}")
    if env.get("HOME") == real_home:
        out.append("HOME is the operator's home")
    if env.get("HIMMEL_REPO") != plan["paths"]["repo"]:
        out.append("HIMMEL_REPO is not the run's own tree: the PR-check guard anchor would read another tree")
    if env.get("CLAUDE_CODE_DISABLE_AUTO_MEMORY") != "1":
        out.append("auto memory is not disabled")
    for k in env:
        if SECRET_NAME.search(k):
            out.append(f"env carries a secret-looking variable: {k}")
    if "--setting-sources" not in argv or argv[argv.index("--setting-sources") + 1] != "project":
        out.append("setting sources are not limited to project")
    if "--strict-mcp-config" not in argv:
        out.append("MCP servers are not limited to none")
    if "--max-budget-usd" not in argv:
        out.append("no budget cap")
    if "--permission-mode" not in argv or argv[argv.index("--permission-mode") + 1] == "bypassPermissions":
        out.append("permission mode missing or bypassPermissions")
    loaded = sorted(os.path.basename(argv[i + 1]) for i, a in enumerate(argv) if a == "--plugin-dir")
    if loaded != sorted(expected_plugins):
        out.append(f"plugins loaded {loaded} differ from the arm's {sorted(expected_plugins)}")
    if not inside(plan["cwd"]):
        out.append("cwd is outside the run dir")
    return out


def materialize(plan, plugin_src):
    """Create the run's scratch dirs, link the credentials file only, copy the arm's plugins in."""
    import shutil
    p = plan["paths"]
    for key in ("tmp", "home", "config", "gh", "plugins"):
        os.makedirs(p[key], exist_ok=True)
    for src, dst in plan["links"]:
        if os.path.exists(src) and not os.path.lexists(dst):
            os.symlink(src, dst)
    for d in plan["plugin_dirs"]:
        shutil.copytree(os.path.join(plugin_src, os.path.basename(d)), d, symlinks=True)
