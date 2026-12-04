# select-games.awk - choose what the `games` and `big-games` profiles install
# from the LAN game-packages repository. Shared by setup-arch-workstation.sh and
# setup-fedora-workstation.sh; setup-win11-workstation.ps1 carries the same
# rules in Select-GamePackage. POSIX awk (mawk on Ubuntu CI, gawk on Arch and
# Fedora).
#
# Input, tab-separated; list fields are space-separated bare names (version
# constraints and rich dependencies already stripped by the caller):
#   R <name> <installed size in bytes> <provides> <conflicts> <depends>
#       a package the repository publishes (one record per name)
#   I <name> <provides> <conflicts>
#       an installed package, from any repository
# Variables:
#   exclude  ERE matching whole names that are not games (tools, servers,
#            libraries and runtimes; the games pull in what they need)
#   prefer   ERE matching whole names that win over every other source of
#            their game (the build that plays over the LAN with the others)
#   swap     ERE matching whole names (also in `prefer`) that replace an
#            installed alternative instead of deferring to it
#   avail    free bytes on the filesystem the games install to (/opt)
#   total    size in bytes of that filesystem
#   reserve  percent of total that must stay free once everything installed
#   split_at size in bytes from which a game is big (0 or unset: no split)
#   side     "small" (games: big games left out) or "big" (big-games: only
#            big games); unset selects everything
#
# Rules:
#   - Everything the repository publishes except `exclude` is a candidate,
#     limited to one side of the size split when `side` is set.
#   - A game is big when its installed size is at least `split_at`. Its other
#     sources (alternatives) are big too, and so is anything that needs
#     something only big packages provide (its DLC, an engine for its data),
#     and so is a <game>-dlcN named after a big <game> (GooGet packages declare
#     no dependencies), so a game and its add-ons always land in the same
#     profile.
#   - Installed candidates are kept, so earlier choices win, except that a
#     `swap` package replaces the installed alternatives of its game (removed
#     right before it installs), along with their installed add-ons: a
#     package needing something only replaced packages provide (and the
#     replacement does not), or a <game>-dlcN named after a replaced <game>.
#     If it ends up not installing, they all stay.
#   - Alternatives of one game (declared conflicts or provides, or names
#     that differ only in a trailing -gog/-steam/-archiveorg/-revoltio/-hib
#     source) resolve to a `prefer` match first, then GOG, then Steam, then
#     any other source.
#   - A candidate conflicting with any installed package, or another source
#     of a game installed from a source the repository no longer publishes,
#     is skipped.
#   - A <game>-dlcN that declares no dependencies (GooGet) needs its <game>
#     when the repository publishes it.
#   - A candidate needing something that only a skipped candidate provides
#     is skipped too (a GOG DLC once the GOG game lost, an engine whose
#     data package was dropped), so no unwanted alternative is pulled in.
#   - When the new packages would leave less than `reserve` percent free,
#     the largest are dropped until they fit (a ballpark: dependencies from
#     the distribution and download caches are not counted).
#
# Output, one line each, installs in dependency order (providers first):
#   keep <name>
#   replace <installed name> <name of the new package that replaces it>
#   install <name> <size> [<new package it depends on>...]
#   skip <name> <reason>
#   space <bytes needed> <avail> <total> <bytes kept free>

BEGIN { FS = "\t"; nr = 0; ni = 0 }

$1 == "R" {
  if ($2 in rsize) next
  rname[++nr] = $2
  rsize[$2] = $3 + 0
  rprov[$2] = $2 " " $4
  rconf[$2] = $5
  rdep[$2] = $6
  next
}

$1 == "I" {
  iname[++ni] = $2
  inst[$2] = 1
  iprov[$2] = $2 " " $3
  iconf[$2] = $4
  next
}

function has(list, word,   parts, k, m) {
  m = split(list, parts, " ")
  for (k = 1; k <= m; k++) if (parts[k] == word) return 1
  return 0
}

function overlap(a, b,   parts, k, m) {
  m = split(a, parts, " ")
  for (k = 1; k <= m; k++) if (parts[k] != "" && has(b, parts[k])) return 1
  return 0
}

function source_rank(n) {
  if (prefer != "" && n ~ ("^(" prefer ")$")) return -1
  if (n ~ /(^|-)gog(-|$)/) return 0
  if (n ~ /(^|-)steam(-|$)/) return 1
  return 2
}

function game_key(n,   k) {
  k = n
  sub(/-(gog|steam|archiveorg|revoltio|hib)$/, "", k)
  return k
}

# alternatives: the same game from two sources, or a declared conflict.
function alternatives(a, b) {
  if (game_key(a) != a && game_key(a) == game_key(b)) return 1
  return overlap(rconf[a], rprov[b]) || overlap(rconf[b], rprov[a])
}

function before(a, b) {
  if (source_rank(a) != source_rank(b)) return source_rank(a) < source_rank(b)
  return a < b
}

function provided(d,   n) {
  for (n in chosen) if (has(rprov[n], d)) return 1
  for (n in inst) if (has(iprov[n], d)) return 1
  return 0
}

function candidate_provides(d,   n) {
  for (n in cand) if (has(rprov[n], d)) return 1
  return 0
}

# Drops chosen packages whose dependencies only a skipped candidate provides,
# until nothing changes.
function close_deps(   changed, n, deps, k, m) {
  do {
    changed = 0
    for (n in fresh) {
      m = split(rdep[n], deps, " ")
      for (k = 1; k <= m; k++) {
        if (deps[k] == "" || provided(deps[k]) || !candidate_provides(deps[k])) continue
        reason[n] = "needs " deps[k] ", which is not selected"
        delete fresh[n]; delete chosen[n]; changed = 1
        break
      }
    }
  } while (changed)
}

# providers <name>: " <provider>..." for the new packages that satisfy its
# dependencies, so the caller can skip it when one of them failed instead of
# letting the package manager substitute another alternative.
function providers(n,   deps, k, m, o, out) {
  out = ""
  m = split(rdep[n], deps, " ")
  for (k = 1; k <= m; k++)
    for (o in fresh) if (o != n && has(rprov[o], deps[k]) && !has(out, o)) out = out " " o
  return out
}

function excluded(n) {
  return exclude != "" && n ~ ("^(" exclude ")$")
}

# mark_big: isbig[] for every candidate on the big side of the split.
function mark_big(   i, j, k, m, n, o, d, deps, changed, anyprov, allbig, base) {
  if (split_at + 0 <= 0) return
  for (i = 1; i <= nr; i++) {
    n = rname[i]
    if (!excluded(n) && rsize[n] >= split_at + 0) isbig[n] = 1
  }
  do {
    changed = 0
    for (i = 1; i <= nr; i++) {
      n = rname[i]
      if (excluded(n) || (n in isbig)) continue
      for (j = 1; j <= nr; j++) {
        o = rname[j]
        if ((o in isbig) && alternatives(n, o)) { isbig[n] = 1; break }
      }
      if (!(n in isbig) && match(n, /-dlc[0-9]+$/)) {
        base = substr(n, 1, RSTART - 1)
        if (base in isbig) isbig[n] = 1
      }
      if (!(n in isbig)) {
        m = split(rdep[n], deps, " ")
        for (k = 1; k <= m && !(n in isbig); k++) {
          d = deps[k]
          if (d == "") continue
          anyprov = 0; allbig = 1
          for (j = 1; j <= nr; j++) {
            o = rname[j]
            if (o == n || excluded(o) || !has(rprov[o], d)) continue
            anyprov = 1
            if (!(o in isbig)) { allbig = 0; break }
          }
          if (anyprov && allbig) isbig[n] = 1
        }
      }
      if (n in isbig) changed = 1
    }
  } while (changed)
}

function swapping(n) {
  return swap != "" && n ~ ("^(" swap ")$")
}

# installed_alternative <candidate> <installed>: the installed package is
# another source of the candidate's game, or conflicts with it.
function installed_alternative(n, o) {
  if (overlap(rconf[n], iprov[o]) || overlap(iconf[o], rprov[n])) return 1
  return game_key(n) != n && game_key(o) == game_key(n)
}

# addon_owner <installed>: the package replacing what the installed package is
# an add-on of (it needs something that only replaced packages provide and
# their replacement does not, or it is a <game>-dlcN named after a replaced
# <game>: GooGet packages declare no dependencies), or "".
function addon_owner(o,   base, deps, k, m, d, p, by, kept) {
  base = o
  if (sub(/-dlc[0-9]+$/, "", base) && (base in replaced)) return replaced[base]
  m = split((o in rdep) ? rdep[o] : "", deps, " ")
  for (k = 1; k <= m; k++) {
    d = deps[k]; by = ""; kept = 0
    if (d == "") continue
    for (p in inst) {
      if (p == o || !has(iprov[p], d)) continue
      if (p in replaced) { if (by == "") by = replaced[p] }
      else kept = 1
    }
    if (by != "" && !kept && !has(rprov[by], d)) return by
  }
  return ""
}

# restore_replaced: an installed package whose replacement was dropped stays
# installed after all, so it is kept again, and a new package conflicting
# with it is dropped.
function restore_replaced(   o, n, changed) {
  do {
    changed = 0
    for (o in replaced) {
      if (replaced[o] in fresh) continue
      delete replaced[o]
      if (o in cand) chosen[o] = 1
      for (n in fresh) {
        if (!installed_alternative(n, o)) continue
        reason[n] = "alternative to installed " o
        delete fresh[n]; delete chosen[n]; changed = 1
      }
    }
    if (changed) close_deps()
  } while (changed)
}

function need_bytes(   n, sum) {
  sum = 0
  for (n in fresh) sum += rsize[n]
  return sum
}

END {
  # GooGet packages declare no dependencies: a <game>-dlcN needs its <game>
  # when the repository has it, so DLC never installs without its game.
  for (i = 1; i <= nr; i++) {
    n = rname[i]; base = n
    if (rdep[n] == "" && sub(/-dlc[0-9]+$/, "", base) && (base in rsize)) rdep[n] = base
  }
  mark_big()
  for (i = 1; i <= nr; i++) {
    n = rname[i]
    if (excluded(n)) continue
    if (side == "small" && (n in isbig)) continue
    if (side == "big" && !(n in isbig)) continue
    cand[n] = 1
    if (n in inst) chosen[n] = 1
  }

  # A swap package replaces the installed alternatives of its game.
  for (i = 1; i <= nr; i++) {
    n = rname[i]
    if (!(n in cand) || (n in inst) || !swapping(n)) continue
    for (j = 1; j <= ni; j++) {
      o = iname[j]
      if (o != n && installed_alternative(n, o)) { replaced[o] = n; delete chosen[o] }
    }
  }
  # Their add-ons (DLC) go with them.
  do {
    changed = 0
    for (j = 1; j <= ni; j++) {
      o = iname[j]
      if (o in replaced) continue
      owner = addon_owner(o)
      if (owner == "") continue
      replaced[o] = owner; delete chosen[o]; changed = 1
    }
  } while (changed)

  # Candidates still to install, best source first (insertion sort: POSIX awk
  # has no sort, and the repository holds a few hundred packages at most).
  m = 0
  for (i = 1; i <= nr; i++) {
    n = rname[i]
    if (!(n in cand) || (n in inst)) continue
    j = ++m
    while (j > 1 && before(n, order[j - 1])) { order[j] = order[j - 1]; j-- }
    order[j] = n
  }

  for (i = 1; i <= m; i++) {
    n = order[i]
    why = ""
    for (j = 1; j <= ni && why == ""; j++) {
      o = iname[j]
      if (o in replaced) continue
      if (overlap(rconf[n], iprov[o]) || overlap(iconf[o], rprov[n])) why = "conflicts with installed " o
      else if (game_key(n) != n && game_key(o) == game_key(n)) why = "alternative to installed " o
    }
    for (o in chosen) {
      if (why != "") break
      if (alternatives(n, o)) why = "alternative to " o
    }
    if (why != "") { reason[n] = why; continue }
    chosen[n] = 1
    fresh[n] = 1
  }
  close_deps()
  restore_replaced()

  reserve_bytes = total * reserve / 100
  while (avail - need_bytes() < reserve_bytes) {
    big = ""
    for (n in fresh) if (big == "" || rsize[n] > rsize[big]) big = n
    if (big == "") break
    reason[big] = "would leave less than " reserve "% of the disk free"
    delete fresh[big]; delete chosen[big]
    close_deps()
    restore_replaced()
  }

  for (i = 1; i <= nr; i++) if ((rname[i] in cand) && (rname[i] in inst) && !(rname[i] in replaced)) print "keep " rname[i]
  for (j = 1; j <= ni; j++) if (iname[j] in replaced) print "replace " iname[j] " " replaced[iname[j]]

  # Providers first: emit a package once every chosen package it depends on
  # has been emitted (cycles, if any, fall through in source order).
  left = 0
  for (n in fresh) left++
  while (left > 0) {
    progress = 0
    for (i = 1; i <= m; i++) {
      n = order[i]
      if (!(n in fresh) || (n in done)) continue
      ready = 1
      k = split(rdep[n], deps, " ")
      for (j = 1; j <= k && ready; j++) {
        for (o in fresh) if (o != n && !(o in done) && has(rprov[o], deps[j])) { ready = 0; break }
      }
      if (!ready) continue
      print "install " n " " rsize[n] providers(n)
      done[n] = 1; left--; progress = 1
    }
    if (!progress) {
      for (i = 1; i <= m; i++) {
        n = order[i]
        if ((n in fresh) && !(n in done)) { print "install " n " " rsize[n] providers(n); done[n] = 1; left-- }
      }
    }
  }

  for (i = 1; i <= m; i++) if (order[i] in reason) print "skip " order[i] " " reason[order[i]]
  printf "space %.0f %.0f %.0f %.0f\n", need_bytes(), avail, total, reserve_bytes
}
