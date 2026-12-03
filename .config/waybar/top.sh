#!/usr/bin/env bash
# Waybar custom/cpu and custom/memory modules: usage on the bar and, on
# hover, the apps using the most of it.
#
#   top.sh cpu    [interval] : CPU usage; tooltip = top apps by CPU.
#   top.sh memory [interval] : RAM usage; tooltip = top apps by memory.
#   top.sh names             : print "pid  app  comm" for every process,
#                              to check the app names below.
#
# Replaces the built-in cpu/memory modules, whose tooltips can't list
# processes. A continuous script (no `interval` in config.jsonc): one gawk
# process per module stays up and prints a JSON line every interval seconds
# (default 3), so CPU deltas and app names stay in memory and a refresh
# forks nothing: gawk's bundled readdir, filefuncs and time extensions read
# /proc and sleep.
#
# Processes are grouped by app, named from argv[0] rather than the 15-char
# comm, so Nix wrappers (comm .ferdium-wrappe → ferdium) and helper
# processes (chrome's renderers) fold into their app. Runtimes are looked
# through to what they run:
#   java … -jar …/eca server            → eca
#   java … clojure.main -m foo.main     → foo
#   java … clojure.main -i init.clj     → its project dir (lein, REPLs)
#   java … com.intellij.idea.Main       → idea
#   python3 …/bin/.udiskie-wrapped      → udiskie
#   node …/node_modules/.bin/vite       → vite
#   bash …/bin/.lein-wrapped            → lein
#   electron --app-path=…/eca-desktop   → eca-desktop
# and a runtime's helper that names no app (electron's zygote) belongs to
# its parent's app.
#
# CPU: each app's share of the whole machine (all threads), so the rows add
# up to the number on the bar.
# Memory: RssAnon + RssShmem, the resident memory that isn't a shared file
# mapping. Summed over an app's processes it stays within a few % of PSS,
# while plain RSS counts chrome's shared libraries once per process
# (doubling it), and PSS itself (smaps_rollup) costs ~0.3 s of kernel time
# per scan. Swapped-out memory is noted apart, it isn't using RAM.

set -euo pipefail

ROWS=8 # apps listed in the tooltips

mode=${1:-}
interval=${2:-3}
case $mode in
  cpu | memory | names) ;;
  *)
    echo "usage: ${0##*/} cpu|memory|names [interval]" >&2
    exit 2
    ;;
esac

# argv[0] "waybar-top": how these monitors show up in their own tooltips.
exec -a waybar-top gawk -v mode="$mode" -v interval="$interval" -v rows="$ROWS" \
  -f /dev/stdin <<'AWK'
@load "filefuncs" # stat(): readlink of /proc/<pid>/cwd
@load "readdir"   # read /proc as a file: one "inode/name/type" per entry
@load "time"      # sleep()

BEGIN {
  if (mode == "names") {
    print_names()
    exit
  }
  if (mode == "cpu") { # a first sample for the first report to diff against
    read_cpu()
    scan()
    remember()
    sleep(1)
  }
  for (;;) {
    print(mode == "cpu" ? cpu_report() : memory_report())
    fflush()
    sleep(interval)
  }
}

# ------------------------------------------------------------- reports

function cpu_report(    total, idle, used, pid, key, d, name, out, shown, pct) {
  total = CpuTotal
  idle = CpuIdle
  read_cpu()
  scan()
  total = CpuTotal - total
  idle = CpuIdle - idle
  used = total > 0 ? 100 * (total - idle) / total : 0
  delete Load
  delete Count
  for (pid in Ticks) {
    name = app_of(pid)
    Count[name]++
    key = pid SUBSEP Start[pid]
    d = Ticks[pid] - ((key in Prev) ? Prev[key] : 0)
    if (d > 0)
      Load[name] += d
  }
  remember()
  prune()
  out = sprintf("<b>CPU %d%%</b> · %d threads · load %s", used + 0.5, Threads, load1())
  PROCINFO["sorted_in"] = "@val_num_desc"
  for (name in Load) {
    if (++shown > rows)
      break
    pct = 100 * Load[name] / total
    out = out sprintf("\n%5.1f%%  %s", pct > 100 ? 100 : pct, label(name))
  }
  delete PROCINFO["sorted_in"]
  return json_line(used, out)
}

function memory_report(    pid, name, used, out, shown, row) {
  read_meminfo()
  scan()
  delete Mem
  delete Swapped
  delete Count
  for (pid in VSize) {
    if (VSize[pid] == 0 || !read_status(pid)) # kernel thread, or gone
      continue
    name = app_of(pid)
    Mem[name] += Anon + Shmem
    Swapped[name] += SwapKB
    Count[name]++
  }
  prune()
  used = MemTotal - MemAvail
  out = sprintf("<b>Memory %.1f / %.1f GiB</b>", used / 1048576, MemTotal / 1048576)
  if (SwapTotal > 0)
    out = out sprintf(" · swap %.1f / %.1f GiB", (SwapTotal - SwapFree) / 1048576, SwapTotal / 1048576)
  PROCINFO["sorted_in"] = "@val_num_desc"
  for (name in Mem) {
    if (++shown > rows || Mem[name] <= 0)
      break
    row = sprintf("\n%5s  %s", size(Mem[name]), label(name))
    if (Swapped[name] >= 102400) # 100 MiB
      row = row " <span alpha=\"55%\">+" size(Swapped[name]) " swap</span>"
    out = out row
  }
  delete PROCINFO["sorted_in"]
  return json_line(MemTotal > 0 ? 100 * used / MemTotal : 0, out)
}

function print_names(    pid) {
  scan()
  PROCINFO["sorted_in"] = "@ind_num_asc"
  for (pid in Comm)
    printf "%d\t%s\t%s\n", pid, app_of(pid), Comm[pid]
  delete PROCINFO["sorted_in"]
}

# "chrome ×42": the app, markup-safe, and its process count, dimmed.
function label(name,    s) {
  s = length(name) > 24 ? substr(name, 1, 23) "…" : name
  s = markup(s)
  if (Count[name] > 1)
    s = s " <span alpha=\"55%\">×" Count[name] "</span>"
  return s
}

# kB → "839M", "2.1G".
function size(kb) {
  return kb >= 1048576 ? sprintf("%.1fG", kb / 1048576) : sprintf("%dM", kb / 1024)
}

function markup(s) {
  gsub(/&/, "\\&amp;", s)
  gsub(/</, "\\&lt;", s)
  gsub(/>/, "\\&gt;", s)
  return s
}

function json_line(value, tooltip) {
  value = int(value + 0.5)
  return "{\"text\": \"" value "\", \"percentage\": " value ", \"tooltip\": \"" json(tooltip) "\"}"
}

# JSON string body: \ and " escaped, newlines as \n, other controls dropped.
function json(s) {
  gsub(/\\/, "&&", s)
  gsub(/"/, "\\\\&", s)
  gsub(/\n/, "\\n", s)
  gsub(/[\001-\037\177]/, "", s)
  return s
}

# ------------------------------------------------------------- sampling

# /proc/stat: jiffies of all CPUs (CpuTotal, of which CpuIdle idle or
# waiting on I/O), and how many CPUs there are (Threads).
function read_cpu(    line, f) {
  Threads = 0
  while ((getline line < "/proc/stat") > 0) {
    if (line ~ /^cpu /) {
      split(line, f, " ") # guest time is already part of user time
      CpuTotal = f[2] + f[3] + f[4] + f[5] + f[6] + f[7] + f[8] + f[9]
      CpuIdle = f[5] + f[6]
    } else if (line ~ /^cpu[0-9]/)
      Threads++
    else
      break
  }
  close("/proc/stat")
}

# Every process's /proc/<pid>/stat: Comm, PPid, Ticks (CPU time, all its
# threads), Start (start time) and VSize (0 for kernel threads).
# Processes are keyed by their /proc entry and a slash, "1234/", not by
# their pid: gawk 5.4 leaks ~40 bytes per element of an array with
# sparse integer indices, like pids, each time it deletes one, and these
# arrays are rebuilt at each refresh (a GiB a day).
function scan(    entry, e, pid, f, line, o, n, p, r) {
  delete Comm
  delete PPid
  delete Ticks
  delete Start
  delete VSize
  while ((getline entry < "/proc") > 0) {
    split(entry, e, "/")
    if (e[2] !~ /^[0-9]+$/)
      continue
    pid = e[2] "/"
    f = "/proc/" pid "stat"
    # "pid (comm) state ppid …": comm may hold spaces and parens, so the
    # fields start after the last ") " (split is twice as fast as a
    # greedy match here).
    if ((getline line < f) > 0 && (o = index(line, "("))) {
      n = split(line, p, "\\) ")
      Comm[pid] = substr(line, o + 1, length(line) - length(p[n]) - o - 2)
      split(p[n], r, " ")
      PPid[pid] = r[2] "/"
      Ticks[pid] = r[12] + r[13]
      Start[pid] = r[20]
      VSize[pid] = r[21]
    }
    close(f)
  }
  close("/proc")
}

# The CPU time of each process, for the next report's deltas.
function remember(    pid) {
  delete Prev
  for (pid in Ticks)
    Prev[pid SUBSEP Start[pid]] = Ticks[pid]
}

# Forget the names of processes that are gone.
function prune(    key) {
  for (key in Name)
    if (!(key in Seen))
      delete Name[key]
  delete Seen
}

function load1(    line, w) {
  getline line < "/proc/loadavg"
  close("/proc/loadavg")
  split(line, w, " ")
  return w[1]
}

# MemTotal, MemAvail, SwapTotal and SwapFree, in kB.
function read_meminfo(    line, w) {
  while ((getline line < "/proc/meminfo") > 0) {
    split(line, w, " ")
    if (w[1] == "MemTotal:")
      MemTotal = w[2]
    else if (w[1] == "MemAvailable:")
      MemAvail = w[2]
    else if (w[1] == "SwapTotal:")
      SwapTotal = w[2]
    else if (w[1] == "SwapFree:") {
      SwapFree = w[2]
      break
    }
  }
  close("/proc/meminfo")
}

# Anon, Shmem and SwapKB (kB) of a process; false if it's gone.
function read_status(pid,    f, line, w, ok) {
  Anon = Shmem = SwapKB = 0
  f = "/proc/" pid "status"
  while ((getline line < f) > 0) {
    ok = 1
    if (line ~ /^(RssAnon|RssShmem|VmSwap):/) {
      split(line, w, " ")
      if (w[1] == "RssAnon:")
        Anon = w[2]
      else if (w[1] == "RssShmem:")
        Shmem = w[2]
      else {
        SwapKB = w[2] # the last of the three
        break
      }
    }
  }
  close(f)
  return ok
}

# --------------------------------------------------------------- names

# App of a process, resolved once per program it runs: the key changes
# with the pid, its start time, or its comm (which exec changes, e.g. the
# clojure CLI script exec-ing java).
function app_of(pid,    key) {
  key = pid SUBSEP Start[pid] SUBSEP Comm[pid]
  Seen[key] = 1
  if (!(key in Name))
    Name[key] = resolve(pid)
  return Name[key]
}

function resolve(pid,    n, title, base, name, ppid) {
  n = read_argv(pid)
  if (n == 1 && Argv[1] ~ / /) { # title rewritten (chrome, electron): "prog --arg …"
    title = Argv[1]
    n = split(title, Argv, " ")
  }
  base = n ? argv0_name(Argv[1]) : ""
  if (base == "") # kernel thread, zombie
    return comm_name(Comm[pid])
  name = look_through(pid, base, n)
  if (name != "")
    return name
  # A runtime's helper that names no app (electron's zygote and gpu
  # process) is part of its parent's.
  ppid = PPid[pid]
  if (ppid != pid && (ppid in Comm) && Comm[ppid] == Comm[pid])
    return app_of(ppid)
  return base
}

# Argv[1..n] from /proc/<pid>/cmdline; returns n.
function read_argv(pid,    f, a, n) {
  delete Argv
  n = 0
  f = "/proc/" pid "cmdline"
  RS = "\0"
  while ((getline a < f) > 0)
    Argv[++n] = a
  RS = "\n"
  close(f)
  return n
}

# Program named by an argv[0]: "/nix/store/…/bin/emacs" → emacs, "-zsh" →
# zsh, "sshd: greg@pts/0" → sshd, "C:\…\game.exe" (wine) → game.
function argv0_name(s) {
  if (s ~ /^[A-Za-z]:\\/) {
    sub(/^.*\\/, "", s)
    sub(/\.[eE][xX][eE]$/, "", s)
    return s
  }
  sub(/^-/, "", s)
  sub(/ .*$/, "", s)
  sub(/:$/, "", s)
  return prog_name(s)
}

# Basename of a program or script path, Nix wrapper undone:
# "…/bin/.lein-wrapped" → lein, "(sd-pam)" → sd-pam.
function prog_name(s) {
  sub(/\/+$/, "", s)
  sub(/^.*\//, "", s)
  if (s ~ /^\(.*\)$/ || s ~ /^\[.*\]$/)
    s = substr(s, 2, length(s) - 2)
  while (s ~ /^\..+-wrapped$/)
    s = substr(s, 2, length(s) - 9)
  return s
}

# Name from comm alone: "kworker/u64:2" → kworker, ".ferdium-wrappe" (comm
# is cut to 15 chars) → ferdium.
function comm_name(c) {
  sub(/\/.*$/, "", c)
  if (c ~ /^\./ && length(c) == 15) {
    c = substr(c, 2)
    sub(/-w(r(a(p(p(ed?)?)?)?)?)?$/, "", c)
  }
  return c
}

# The app a runtime runs ("" when its arguments don't say); any other
# program is its own app.
function look_through(pid, base, n) {
  if (base ~ /^javaw?$/)
    return from_java(pid, n)
  if (base ~ /^(python|pypy)[0-9.]*$/)
    return from_python(n)
  if (base ~ /^node(js)?$/)
    return from_node(n)
  if (base ~ /^electron[0-9]*$/)
    return from_electron(pid, n)
  if (base ~ /^(ba|da|k|z|fi)?sh$/)
    return from_shell(n)
  if (base ~ /^(bb|perl|ruby|php|lua(jit)?[0-9.]*|Rscript|tclsh[0-9.]*)$/)
    return from_runner(pid, n)
  return base
}

# java [options] (-jar file | -m module[/class] | class) [args]
function from_java(pid, n,    i, a) {
  for (i = 2; i <= n; i++) {
    a = Argv[i]
    if (a == "-jar")
      return jar_app(Argv[i + 1])
    if (a == "-m" || a == "--module")
      return class_app(module_class(Argv[i + 1]))
    if (a ~ /^--module=/)
      return class_app(module_class(substr(a, 10)))
    if (a ~ /^(-cp|-classpath|--class-path|-p|--module-path|--upgrade-module-path|--add-modules|--limit-modules|--add-reads|--add-exports|--add-opens|--patch-module|--enable-native-access|-d|--describe-module|--source)$/) {
      i++ # an option and its value
      continue
    }
    if (a ~ /^[-@]/) # -D…, -X…, -server, @argfiles
      continue
    if (a == "clojure.main")
      return from_clojure(pid, n, i + 1)
    return class_app(a)
  }
  return ""
}

# "module/class" → class, "module" → module.
function module_class(m) {
  sub(/^[^\/]*\//, "", m)
  return m
}

# Jar → app: …/leiningen-2.12.0-standalone.jar → leiningen, …/eca → eca.
function jar_app(p) {
  p = prog_name(p)
  sub(/\.jar$/, "", p)
  sub(/-standalone$/, "", p)
  sub(/-v?[0-9]+(\.[0-9]+)+.*$/, "", p)
  return p
}

# Main class → app: com.intellij.idea.Main → idea, org.gradle.… → gradle.
function class_app(c,    s, k) {
  if (c ~ /(^|\.)gradle\./)
    return "gradle"
  if (c ~ /^org\.codehaus\.plexus\.classworlds\./)
    return "maven"
  if (c ~ /\.kotlin\.daemon\./)
    return "kotlin-daemon"
  k = split(c, s, ".")
  while (k > 1 && s[k] ~ /^(Main|Launcher|Bootstrap|Boot|App|Application|Server|Runner|Starter|Start|Cli|EntryPoint)$/)
    k--
  return s[k]
}

# clojure.main [-i file | -e expr]… [-m ns | script | -r] [args]: -m and
# scripts name the app; a REPL, or an -i/-e only JVM (lein's project JVM),
# is its project dir's.
function from_clojure(pid, n, i,    a) {
  for (; i <= n; i++) {
    a = Argv[i]
    if (a == "-m" || a == "--main")
      return ns_app(pid, Argv[i + 1])
    if (a ~ /^(-i|--init|-e|--eval|--report)$/) {
      i++
      continue
    }
    if (a ~ /^-/)
      break
    return prog_name(a)
  }
  return cwd_app(pid, "clojure")
}

# Namespace → app: eca.main → eca, mcp-server-sample.main →
# mcp-server-sample, com.acme.billing.core → billing, leiningen.core.main
# → lein; a REPL server is its project's.
function ns_app(pid, ns,    s, k) {
  if (ns ~ /^leiningen\./)
    return "lein"
  if (ns ~ /^(nrepl|rebel-readline|cider)\./)
    return cwd_app(pid, "clojure")
  k = split(ns, s, ".")
  if (s[1] !~ /^(com|org|net|io|dev|me|co|br|ai)$/)
    return s[1]
  while (k > 1 && s[k] ~ /^(main|core|cli|server|app|system|start|run)$/)
    k--
  return s[k]
}

# Name of the process's working directory (the project of a dev JVM, or
# of `electron .`), or fallback when unknown or not a project.
function cwd_app(pid, fallback,    st, d) {
  if (stat("/proc/" pid "cwd", st) < 0 || !("linkval" in st))
    return fallback
  d = st["linkval"]
  sub(/ \(deleted\)$/, "", d)
  if (d == "/" || d == "/tmp" || d == ENVIRON["HOME"] || d ~ /^\/proc\//)
    return fallback
  return prog_name(d)
}

# python [options] (-m module | -c code | script)
function from_python(n,    i, a) {
  for (i = 2; i <= n; i++) {
    a = Argv[i]
    if (a == "-m")
      return Argv[i + 1]
    if (a == "-c")
      return ""
    if (a ~ /^(-W|-X|--check-hash-based-pycs)$/) {
      i++
      continue
    }
    if (a ~ /^-/)
      continue
    return script_app(a)
  }
  return ""
}

# node [options] (script | -e code)
function from_node(n,    i, a) {
  for (i = 2; i <= n; i++) {
    a = Argv[i]
    if (a ~ /^(-e|--eval|-p|--print)$/)
      return ""
    if (a ~ /^(-r|--require|--import|--loader|--experimental-loader|--env-file|-C|--conditions|--input-type|--title)$/) {
      i++
      continue
    }
    if (a ~ /^-/)
      continue
    return script_app(a)
  }
  return ""
}

# sh [options] (script | -c command); -c may be clustered (-ec, -lc).
function from_shell(n,    i, a) {
  for (i = 2; i <= n; i++) {
    a = Argv[i]
    if (a ~ /^-[[:alpha:]]*c[[:alpha:]]*$/)
      return ""
    if (a ~ /^[-+][oO]$/ || a == "--rcfile" || a == "--init-file") {
      i++
      continue
    }
    if (a ~ /^[-+]/)
      continue
    return script_app(a)
  }
  return ""
}

# bb/perl/ruby/… [options] (script | -e code | -m ns | task)
function from_runner(pid, n,    i, a) {
  for (i = 2; i <= n; i++) {
    a = Argv[i]
    if (a ~ /^(-e|-E|--eval)$/)
      return ""
    if (a == "-m" || a == "--main")
      return ns_app(pid, Argv[i + 1])
    if (a ~ /^(-cp|--classpath|--config|--deps-root)$/) {
      i++
      continue
    }
    if (a ~ /^-/)
      continue
    return a ~ /[\/.]/ ? script_app(a) : "" # a bare word: bb task, subcommand
  }
  return ""
}

# Script → app: …/node_modules/.bin/vite → vite, …/node_modules/@x/pkg/… →
# pkg, …/bin/.udiskie-wrapped → udiskie, …/proj/src/main.py → proj,
# /tmp/nix-shell-…/rc → nix-shell, …/waybar/wifi.sh → wifi.sh.
function script_app(p,    s, k, b) {
  if (p ~ /\/nix-shell[^\/]*\/rc$/)
    return "nix-shell"
  if (p ~ /node_modules\/\.bin\/[^\/]+$/)
    return prog_name(p)
  if (match(p, /.*node_modules\/(@[^\/]+\/)?[^\/]+/))
    return prog_name(substr(p, 1, RLENGTH))
  k = split(p, s, "/")
  b = prog_name(s[k])
  if (b ~ /^(__main__|main|index|cli|app|server|run|start)(\.[[:alnum:]]+)?$/) {
    k-- # a generic entry point: name the dir it's in
    while (k > 0 && (s[k] == "" || s[k] ~ /^(bin|dist|lib|libexec|src|build|out)$/))
      k--
    if (k > 0)
      return s[k]
  }
  return b
}

# electron [options] app; its renderers carry --app-path=app.
function from_electron(pid, n,    i) {
  for (i = 2; i <= n; i++)
    if (Argv[i] ~ /^--app-path=/)
      return electron_app(pid, substr(Argv[i], 12))
  for (i = 2; i <= n; i++)
    if (Argv[i] !~ /^-/)
      return electron_app(pid, Argv[i])
  return ""
}

# App path → name: …/Ferdium/resources/app.asar → Ferdium; relative (`.`)
# → the working directory's.
function electron_app(pid, p,    s, k) {
  if (p !~ /^\//)
    return cwd_app(pid, "")
  k = split(p, s, "/")
  while (k > 1 && (s[k] == "" || s[k] ~ /^(app|app\.asar|resources|Resources)$/))
    k--
  return s[k]
}
AWK
