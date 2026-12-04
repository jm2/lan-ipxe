#!/usr/bin/env bash
# Mocked, CI-safe checks for the standalone games profile of the Arch and
# Fedora workstation scripts: lib/select-games.awk (with whatever awk the host
# has: mawk on Ubuntu CI, gawk elsewhere), the pacman and dnf metadata readers
# that feed it, and the offline dry-run plans.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SELECT=${REPO_ROOT}/lib/select-games.awk
TEST_ROOT=$(mktemp -d -p "${TMPDIR:-/var/tmp}" games-profile.XXXXXX)
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() { printf 'ASSERT: %s\n' "$*" >&2; exit 1; }

# The exclusion list both scripts use (they must agree).
arch_exclude=$(sed -n "s/^GAMES_EXCLUDE='\(.*\)'$/\1/p" "${REPO_ROOT}/setup-arch-workstation.sh")
fedora_exclude=$(sed -n "s/^GAMES_EXCLUDE='\(.*\)'$/\1/p" "${REPO_ROOT}/setup-fedora-workstation.sh")
[[ -n ${arch_exclude} && ${arch_exclude} == "${fedora_exclude}" ]] \
  || fail 'the Arch and Fedora scripts must share one GAMES_EXCLUDE'
arch_prefer=$(sed -n "s/^GAMES_PREFER='\(.*\)'$/\1/p" "${REPO_ROOT}/setup-arch-workstation.sh")
fedora_prefer=$(sed -n "s/^GAMES_PREFER='\(.*\)'$/\1/p" "${REPO_ROOT}/setup-fedora-workstation.sh")
[[ -n ${arch_prefer} && ${arch_prefer} == "${fedora_prefer}" ]] \
  || fail 'the Arch and Fedora scripts must share one GAMES_PREFER'
arch_swap=$(sed -n "s/^GAMES_SWAP='\(.*\)'$/\1/p" "${REPO_ROOT}/setup-arch-workstation.sh")
fedora_swap=$(sed -n "s/^GAMES_SWAP='\(.*\)'$/\1/p" "${REPO_ROOT}/setup-fedora-workstation.sh")
[[ -n ${arch_swap} && ${arch_swap} == "${fedora_swap}" ]] \
  || fail 'the Arch and Fedora scripts must share one GAMES_SWAP'
for name in ${arch_swap//|/ }; do
  [[ "|${arch_prefer}|" == *"|${name}|"* ]] || fail "GAMES_SWAP lists ${name}, which GAMES_PREFER does not"
done
for name in broforce-steam serioussam2-wine-steam trine-wine-gog trine2-wine-gog trine3-wine-gog wreckfest-wine-steam; do
  [[ "|${arch_prefer}|" == *"|${name}|"* && "|${arch_swap}|" == *"|${name}|"* ]] \
    || fail "GAMES_PREFER and GAMES_SWAP list ${name}"
done
arch_split=$(sed -n 's/^GAMES_SPLIT_BYTES=\(.*\)$/\1/p' "${REPO_ROOT}/setup-arch-workstation.sh")
fedora_split=$(sed -n 's/^GAMES_SPLIT_BYTES=\(.*\)$/\1/p' "${REPO_ROOT}/setup-fedora-workstation.sh")
[[ ${arch_split} == '$(( 50 * 1024 * 1024 * 1024 ))' && ${arch_split} == "${fedora_split}" ]] \
  || fail 'the Arch and Fedora scripts must share one 50 GiB GAMES_SPLIT_BYTES'

# select <avail> <total> [small|big] < records: run the selector with a 20%
# reserve (RESERVE overrides it, as --keep-free does) and, with a side, the
# 50 GiB split.
select_games() {
  awk -v exclude="${arch_exclude}" -v prefer="${arch_prefer}" -v swap="${arch_swap}" -v avail="$1" -v total="$2" -v reserve="${RESERVE:-20}" \
    -v split_at=$(( 50 * 1024 * 1024 * 1024 )) -v side="${3:-}" -f "${SELECT}"
}

GB=1073741824
records() {
  # R name size provides conflicts depends
  printf 'R\t%s\t%s\t%s\t%s\t%s\n' \
    crossdock-bin $((GB / 100)) crossdock crossdock '' \
    lib32-openal $((GB / 100)) libopenal.so '' '' \
    ut2004-data-archiveorg $((5 * GB)) ut2004-data ut2004-data '' \
    ut2004-data-gog $((5 * GB)) ut2004-data ut2004-data '' \
    ut2004-data-steam $((5 * GB)) ut2004-data ut2004-data '' \
    ut2004-bin $((GB / 7)) ut2004 'ut2004-gog ut2004-steam' 'sdl2 ut2004-data' \
    racer-wine-gog $((30 * GB)) '' '' 'gamelaunch umu-launcher' \
    racer-wine-steam $((30 * GB)) '' '' 'gamelaunch gbe-fork-bin' \
    racer-gog-dlc1 1000 '' '' racer-wine-gog \
    doom3-data-gog $((2 * GB)) 'doom3-data doom3xp-data' 'doom3-data doom3xp-data' '' \
    doom3-data-steam $((GB + GB / 2)) doom3-data doom3-data '' \
    doom3xp-data-steam $((GB / 2)) doom3xp-data doom3xp-data '' \
    dhewm3 $((GB / 80)) '' '' 'openal doom3-data' \
    quake3-data-gog $((GB * 4 / 5)) quake3-data quake3-data '' \
    quake3-data-steam $((GB * 4 / 5)) quake3-data quake3-data '' \
    cro-mag-rally-net-bin $((GB / 6)) 'cro-mag-rally-net cro-mag-rally' 'cro-mag-rally-net cro-mag-rally' ''
}

# The 50 GiB split: big games, their other sources, DLC and engines go to
# big-games; everything else stays in games, and nothing is in both.
big_records() {
  records
  printf 'R\t%s\t%s\t%s\t%s\t%s\n' \
    doom2016-wine-gog $((69 * GB)) '' doom2016-wine-steam 'gamelaunch umu-launcher' \
    doom-eternal-wine-gog $((89 * GB)) '' '' 'gamelaunch umu-launcher' \
    aoe3de-wine-steam $((46 * GB)) '' '' 'gamelaunch' \
    grid2019-wine-gog $((55 * GB)) grid2019 grid2019 '' \
    grid2019-wine-steam $((45 * GB)) grid2019 grid2019 '' \
    grid2019-gog-dlc1 $((GB / 10)) '' '' grid2019-wine-gog \
    doom-eternal-wine-gog-dlc1 1000 '' '' '' \
    bigengine-data-gog $((60 * GB)) bigengine-data bigengine-data '' \
    bigengine $((GB / 100)) '' '' bigengine-data \
    edge-wine-gog $((50 * GB)) '' '' ''
}

test_split() {
  local small big all name
  small=$(big_records | select_games $((10000 * GB)) $((20000 * GB)) small | awk '$1 == "install" { print $2 }' | sort)
  big=$(big_records | select_games $((10000 * GB)) $((20000 * GB)) big | awk '$1 == "install" { print $2 }' | sort)
  all=$(big_records | select_games $((10000 * GB)) $((20000 * GB)) | awk '$1 == "install" { print $2 }' | sort)
  for name in doom2016-wine-gog doom-eternal-wine-gog doom-eternal-wine-gog-dlc1 grid2019-wine-gog grid2019-gog-dlc1 bigengine-data-gog bigengine edge-wine-gog; do
    grep -qx "${name}" <<<"${big}" || fail "big-games installs ${name} (got: $(tr '\n' ' ' <<<"${big}"))"
    ! grep -qx "${name}" <<<"${small}" || fail "games leaves out ${name}"
  done
  for name in aoe3de-wine-steam racer-wine-gog doom3-data-gog dhewm3 ut2004-bin; do
    grep -qx "${name}" <<<"${small}" || fail "games installs ${name} (got: $(tr '\n' ' ' <<<"${small}"))"
    ! grep -qx "${name}" <<<"${big}" || fail "big-games leaves out ${name}"
  done
  # A small source of a big game goes with the game, not into games.
  ! grep -qx grid2019-wine-steam <<<"${small}" || fail 'a small source of a big game stays out of games'
  # Together the two sides install what an unsplit run does.
  [[ $(sort <<<"${small}"$'\n'"${big}" | sed '/^$/d') == "${all}" ]] \
    || fail 'games and big-games together cover every game exactly once'
}

# --keep-free: the reserve the largest games are dropped for. 39 GiB of games
# on a 50 GiB filesystem with 40 GiB free: 20% (10 GiB) fits two of them, 1%
# (0.5 GiB) and 0% all three; with 0% they must still fit the free space.
test_keep_free() {
  local out
  keep_free_records() {
    printf 'R\t%s\t%s\t\t\t\n' game-one $((15 * GB)) game-two $((15 * GB)) game-three $((9 * GB))
  }
  out=$(keep_free_records | select_games $((40 * GB)) $((50 * GB)))
  [[ $(grep -c '^install ' <<<"${out}") == 2 ]] && grep -q '^skip .* would leave less than 20% of the disk free' <<<"${out}" \
    || fail "a 20% reserve drops the largest game (got: ${out})"
  out=$(keep_free_records | RESERVE=1 select_games $((40 * GB)) $((50 * GB)))
  [[ $(grep -c '^install ' <<<"${out}") == 3 ]] && grep -q "^space $((39 * GB)) $((40 * GB)) $((50 * GB)) $((GB / 2))\$" <<<"${out}" \
    || fail "--keep-free 1 installs all three and keeps 0.5 GiB free (got: ${out})"
  out=$(keep_free_records | RESERVE=0 select_games $((40 * GB)) $((50 * GB)))
  [[ $(grep -c '^install ' <<<"${out}") == 3 ]] && grep -q ' 0$' <<<"$(grep '^space ' <<<"${out}")" \
    || fail "--keep-free 0 installs all three (got: ${out})"
  out=$(keep_free_records | RESERVE=0 select_games $((38 * GB)) $((50 * GB)))
  [[ $(grep -c '^install ' <<<"${out}") == 2 ]] && grep -q '^skip .* would leave less than 0% of the disk free' <<<"${out}" \
    || fail "--keep-free 0 still keeps the games within the free space (got: ${out})"
}

test_selector() {
  local out installs
  # Plenty of space, quake3-data-steam and an AUR cro-mag-rally-net installed.
  out=$({ records; printf 'I\tquake3-data-steam\tquake3-data\tquake3-data\n'
          printf 'I\tcro-mag-rally-net\tcro-mag-rally\t\n'; } | select_games $((1000 * GB)) $((2000 * GB)))
  installs=$(awk '$1 == "install" { print $2 }' <<<"${out}" | tr '\n' ' ')
  grep -qx 'keep quake3-data-steam' <<<"${out}" || fail 'an installed alternative is kept'
  [[ " ${installs}" != *' quake3-data-gog '* ]] || fail 'an installed Steam copy is not replaced by GOG'
  [[ " ${installs}" != *' crossdock-bin '* && " ${installs}" != *' lib32-openal '* ]] \
    || fail 'tools and libraries are not installed as games'
  [[ " ${installs}" == *' ut2004-data-gog '* && " ${installs}" != *' ut2004-data-steam '* && " ${installs}" != *' ut2004-data-archiveorg '* ]] \
    || fail "GOG wins a declared conflict (got: ${installs})"
  [[ " ${installs}" == *' racer-wine-gog '* && " ${installs}" != *' racer-wine-steam '* ]] \
    || fail 'GOG wins between same-named sources'
  [[ " ${installs}" == *' racer-gog-dlc1 '* ]] || fail 'the GOG game brings its DLC'
  [[ " ${installs}" == *' doom3-data-gog '* && " ${installs}" != *' doom3xp-data-steam '* && " ${installs}" != *' doom3-data-steam '* ]] \
    || fail 'a package providing what the GOG data provides is skipped'
  grep -q '^skip cro-mag-rally-net-bin conflicts with installed cro-mag-rally-net$' <<<"${out}" \
    || fail 'a conflict with an installed package skips the game'
  [[ ${installs%%ut2004-bin*} == *ut2004-data-gog* && ${installs%%dhewm3*} == *doom3-data-gog* ]] \
    || fail "providers install before their users (got: ${installs})"
  grep -qx "install ut2004-bin $((GB / 7)) ut2004-data-gog" <<<"${out}" \
    || fail 'ut2004-bin lists the provider it needs'

  # A preferred source (broforce-steam: LAN play) beats GOG, natives and Wine
  # twins alike (conflicts as game-packages declares them), and replaces an
  # installed alternative unless there is no room for it.
  broforce() {
    printf 'R\t%s\t%s\t%s\t%s\t%s\n' \
      broforce-gog $((GB / 2)) broforce 'broforce-steam broforce-wine-gog' gamelaunch \
      broforce-wine-gog $((GB / 2)) broforce 'broforce-gog broforce-steam broforce-wine-steam' gamelaunch \
      broforce-steam $((GB / 2)) broforce broforce-gog 'gamelaunch gbe-fork-bin' \
      broforce-wine-steam $((GB / 2)) '' 'broforce-steam broforce-gog broforce-wine-gog' 'gamelaunch gbe-fork-bin'
  }
  out=$(broforce | select_games $((1000 * GB)) $((2000 * GB)))
  installs=$(awk '$1 == "install" { print $2 }' <<<"${out}" | tr '\n' ' ')
  [[ ${installs} == 'broforce-steam ' ]] || fail "the preferred source wins over GOG (got: ${installs})"
  out=$({ broforce; printf 'I\tbroforce-gog\tbroforce\tbroforce-steam broforce-wine-gog\n'; } | select_games $((1000 * GB)) $((2000 * GB)))
  grep -qx 'replace broforce-gog broforce-steam' <<<"${out}" && grep -qx "install broforce-steam $((GB / 2))" <<<"${out}" \
    && ! grep -q '^keep' <<<"${out}" || fail "the swap game replaces an installed GOG copy (got: ${out})"
  out=$({ broforce; printf 'I\tbroforce-wine-steam\t\tbroforce-steam broforce-gog broforce-wine-gog\n'; } | select_games $((1000 * GB)) $((2000 * GB)))
  grep -qx 'replace broforce-wine-steam broforce-steam' <<<"${out}" || fail "the swap game replaces a declared alternative (got: ${out})"
  out=$({ broforce; printf 'I\tbroforce-gog\tbroforce\tbroforce-steam broforce-wine-gog\n'; } | select_games $((GB / 4)) $((1 * GB)))
  grep -qx 'keep broforce-gog' <<<"${out}" && ! grep -q '^replace\|^install' <<<"${out}" \
    || fail "without room for the swap game the installed copy stays (got: ${out})"
  out=$({ broforce; printf 'I\tbroforce-steam\tbroforce\tbroforce-gog\n'; } | select_games $((1000 * GB)) $((2000 * GB)))
  grep -qx 'keep broforce-steam' <<<"${out}" && ! grep -q '^replace\|^install' <<<"${out}" || fail "an installed swap game just stays (got: ${out})"
  # Trine's Windows build: wins on a fresh machine and replaces an installed
  # native copy.
  trine() {
    printf 'R\t%s\t%s\t%s\t%s\t%s\n' \
      trine-gog $GB trine trine-wine-gog gamelaunch \
      trine-wine-gog $GB '' trine-gog 'gamelaunch umu-launcher'
  }
  out=$(trine | select_games $((1000 * GB)) $((2000 * GB)))
  [[ $(awk '$1 == "install" { print $2 }' <<<"${out}") == trine-wine-gog ]] || fail "a preferred Windows build wins on Linux (got: ${out})"
  out=$({ trine; printf 'I\ttrine-gog\ttrine\ttrine-wine-gog\n'; } | select_games $((1000 * GB)) $((2000 * GB)))
  grep -qx 'replace trine-gog trine-wine-gog' <<<"${out}" && ! grep -q '^keep' <<<"${out}" \
    || fail "the Windows build of Trine replaces an installed native copy (got: ${out})"
  # A preferred game outside the swap list leaves an installed copy alone.
  out=$({ trine; printf 'I\ttrine-gog\ttrine\ttrine-wine-gog\n'; } \
    | awk -v prefer=trine-wine-gog -v swap= -v avail=$((1000 * GB)) -v total=$((2000 * GB)) -v reserve=20 -f "${SELECT}")
  grep -qx 'keep trine-gog' <<<"${out}" && ! grep -q '^replace\|^install' <<<"${out}" \
    || fail "without swap an installed copy stays (got: ${out})"

  # Wreckfest's Steam build (Goldberg LAN IDs; GOG's are all "steamuser" under
  # umu) wins on a fresh machine, and replaces an installed GOG copy together
  # with the GOG DLC that needs it, unless there is no room for it.
  wreckfest() {
    printf 'R\t%s\t%s\t%s\t%s\t%s\n' \
      wreckfest-wine-gog $((30 * GB)) '' '' 'gamelaunch umu-launcher' \
      wreckfest-wine-steam $((34 * GB)) '' '' 'gamelaunch gbe-fork-bin' \
      wreckfest-gog-dlc1 1000 '' '' wreckfest-wine-gog \
      wreckfest-gog-dlc2 1000 '' '' wreckfest-wine-gog
  }
  wreckfest_gog() { printf 'I\t%s\t\t\n' wreckfest-wine-gog wreckfest-gog-dlc1 wreckfest-gog-dlc2; }
  out=$(wreckfest | select_games $((1000 * GB)) $((2000 * GB)))
  [[ $(awk '$1 == "install" { print $2 }' <<<"${out}") == wreckfest-wine-steam ]] \
    && grep -qx 'skip wreckfest-wine-gog alternative to wreckfest-wine-steam' <<<"${out}" \
    && grep -qx 'skip wreckfest-gog-dlc1 needs wreckfest-wine-gog, which is not selected' <<<"${out}" \
    || fail "Wreckfest's Steam build wins, without the GOG DLC (got: ${out})"
  out=$({ wreckfest; wreckfest_gog; } | select_games $((1000 * GB)) $((2000 * GB)))
  grep -qx 'replace wreckfest-wine-gog wreckfest-wine-steam' <<<"${out}" \
    && grep -qx 'replace wreckfest-gog-dlc1 wreckfest-wine-steam' <<<"${out}" \
    && grep -qx 'replace wreckfest-gog-dlc2 wreckfest-wine-steam' <<<"${out}" \
    && grep -qx "install wreckfest-wine-steam $((34 * GB))" <<<"${out}" && ! grep -q '^keep' <<<"${out}" \
    || fail "the Steam build replaces the GOG copy and its DLC (got: ${out})"
  out=$({ wreckfest; wreckfest_gog; } | select_games $((20 * GB)) $((50 * GB)))
  [[ $(grep -c '^keep wreckfest-' <<<"${out}") == 3 ]] && ! grep -q '^replace\|^install' <<<"${out}" \
    || fail "without room for the Steam build the GOG copy and its DLC stay (got: ${out})"
  # An add-on whose need the replacement also provides stays.
  out=$({ printf 'R\t%s\t%s\t%s\t%s\t%s\n' \
            racer-wine-gog $GB racer-data '' '' racer-wine-steam $GB racer-data '' '' racer-mod 1000 '' '' racer-data
          printf 'I\t%s\t%s\t\n' racer-wine-gog racer-data racer-mod ''; } \
    | awk -v prefer=racer-wine-steam -v swap=racer-wine-steam -v avail=$((1000 * GB)) -v total=$((2000 * GB)) -v reserve=20 -f "${SELECT}")
  grep -qx 'replace racer-wine-gog racer-wine-steam' <<<"${out}" && grep -qx 'keep racer-mod' <<<"${out}" \
    || fail "an add-on the replacement still satisfies stays (got: ${out})"
  # GooGet DLC declares no dependencies: <game>-dlcN goes with its <game>.
  goo_wreckfest() {
    printf 'R\t%s\t%s\t\t\t\n' wreckfest-gog $((30 * GB)) wreckfest-steam $((34 * GB)) wreckfest-gog-dlc1 1000
  }
  out=$(goo_wreckfest | awk -v prefer=wreckfest-steam -v swap=wreckfest-steam -v avail=$((1000 * GB)) -v total=$((2000 * GB)) -v reserve=20 -f "${SELECT}")
  [[ $(awk '$1 == "install" { print $2 }' <<<"${out}") == wreckfest-steam ]] \
    || fail "dependency-less DLC does not install without its game (got: ${out})"
  out=$({ goo_wreckfest; printf 'I\t%s\t\t\n' wreckfest-gog wreckfest-gog-dlc1; } \
    | awk -v prefer=wreckfest-steam -v swap=wreckfest-steam -v avail=$((1000 * GB)) -v total=$((2000 * GB)) -v reserve=20 -f "${SELECT}")
  grep -qx 'replace wreckfest-gog-dlc1 wreckfest-steam' <<<"${out}" && grep -qx 'replace wreckfest-gog wreckfest-steam' <<<"${out}" \
    || fail "dependency-less DLC is replaced with its game (got: ${out})"

  # A Steam copy the repository no longer publishes still counts as installed.
  out=$(printf 'R\tracer-wine-gog\t%s\t\t\t\nI\tracer-wine-steam\t\t\n' $((30 * GB)) \
    | select_games $((1000 * GB)) $((2000 * GB)))
  grep -qx 'skip racer-wine-gog alternative to installed racer-wine-steam' <<<"${out}" \
    || fail "an installed unpublished source keeps its game (got: ${out})"

  # 40 GiB free of 50: the 30 GiB GOG Racer and its DLC are dropped, and
  # the Steam copy is not substituted.
  out=$(records | select_games $((40 * GB)) $((50 * GB)))
  installs=$(awk '$1 == "install" { print $2 }' <<<"${out}" | tr '\n' ' ')
  [[ " ${installs}" != *' racer-'* ]] || fail "Racer is dropped to keep 20% free (got: ${installs})"
  grep -q '^skip racer-wine-gog would leave less than 20% of the disk free$' <<<"${out}" \
    || fail 'the dropped game names the reserve'
  grep -q '^skip racer-gog-dlc1 needs racer-wine-gog' <<<"${out}" || fail 'its DLC follows it'
  awk '$1 == "space" { exit !($3 - $2 >= $5) }' <<<"${out}" || fail 'the selection leaves the reserve free'

  # Dropping a data package drops the engine that would pull another one.
  out=$(printf 'R\tut2004-data-gog\t%s\tut2004-data\tut2004-data\t\nR\tut2004-data-steam\t%s\tut2004-data\tut2004-data\t\nR\tut2004-bin\t%s\tut2004\t\tut2004-data\n' \
          $((6 * GB)) $((6 * GB)) $((GB / 7)) | select_games $((8 * GB)) $((10 * GB)))
  ! grep -q '^install' <<<"${out}" || fail "no engine without its chosen data (got: ${out})"

  # No room at all.
  out=$(records | select_games $((GB / 2)) $((100 * GB)))
  ! grep -q '^install' <<<"${out}" || fail 'nothing installs when the reserve is used up'
}

test_arch_records() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/setup-arch-workstation.sh")
  local sync=${TEST_ROOT}/arch-sync local_db=${TEST_ROOT}/arch-local out
  mkdir -p "${sync}/quake3-data-gog-1-7" "${sync}/quake3e-2026.10.14-9" "${local_db}/quake3-data-steam-1-5"
  printf '%%FILENAME%%\nquake3-data-gog-1-7-any.pkg.tar.zst\n\n%%NAME%%\nquake3-data-gog\n\n%%ISIZE%%\n831117885\n\n%%PROVIDES%%\nquake3-data\nquake3-ta-data=1\n\n%%CONFLICTS%%\nquake3-data\n\n' \
    >"${sync}/quake3-data-gog-1-7/desc"
  printf '%%FILENAME%%\nquake3e.pkg.tar.zst\n\n%%NAME%%\nquake3e\n\n%%ISIZE%%\n2889698\n\n%%CONFLICTS%%\nquake3e-git\n\n%%DEPENDS%%\ncurl\nquake3-data\nsdl2>=2.0\n\n%%OPTDEPENDS%%\nquake3-ta-data: Team Arena\n\n' \
    >"${sync}/quake3e-2026.10.14-9/desc"
  printf '%%NAME%%\nquake3-data-steam\n\n%%VERSION%%\n1-5\n\n%%PROVIDES%%\nquake3-data\n\n%%CONFLICTS%%\nquake3-data\n\n' \
    >"${local_db}/quake3-data-steam-1-5/desc"
  (cd "${sync}" && bsdtar -czf "${TEST_ROOT}/game-packages.db" -- *)
  out=$(game_records_arch "${TEST_ROOT}/game-packages.db" "${local_db}")
  grep -qxP 'R\tquake3-data-gog\t831117885\tquake3-data quake3-ta-data\tquake3-data\t' <<<"${out}" \
    || fail "Arch sync record (got: ${out})"
  grep -qxP 'R\tquake3e\t2889698\t\tquake3e-git\tcurl quake3-data sdl2' <<<"${out}" \
    || fail 'Arch versioned dependencies lose their constraint; optional ones are left out'
  grep -qxP 'I\tquake3-data-steam\tquake3-data\tquake3-data' <<<"${out}" || fail 'Arch local record'
)

test_fedora_records() (
  set --
  rpm() {
    case $1 in
      -E) printf '45\n' ;;
      -qa) printf 'quake3-data-steam\tquake3-data quake3-data-steam \tquake3-data \n' ;;
    esac
  }
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/setup-fedora-workstation.sh")
  local cache=${TEST_ROOT}/libdnf5 out
  # shellcheck disable=SC2034 # both read by the sourced game_records_fedora
  DNF_SYSTEM_CACHE=${cache} ARCH=x86_64
  mkdir -p "${cache}/game-packages-0123/repodata"
  cat <<'XML' | gzip >"${cache}/game-packages-0123/repodata/abc-primary.xml.gz"
<?xml version="1.0" encoding="UTF-8"?>
<metadata xmlns="http://linux.duke.edu/metadata/common" xmlns:rpm="http://linux.duke.edu/metadata/rpm" packages="3">
<package type="rpm">
  <name>quake3e</name>
  <arch>aarch64</arch>
  <size package="1" installed="999" archive="1"/>
</package>
<package type="rpm">
  <name>quake3e</name>
  <arch>x86_64</arch>
  <size package="1183339" installed="2889698" archive="2900000"/>
  <format>
    <rpm:provides>
      <rpm:entry name="quake3e" flags="EQ" epoch="0" ver="2026.10.14" rel="9.fc45"/>
      <rpm:entry name="quake3e(x86-64)" flags="EQ" epoch="0" ver="2026.10.14" rel="9.fc45"/>
    </rpm:provides>
    <rpm:requires>
      <rpm:entry name="/usr/bin/sh"/>
      <rpm:entry name="(libX11 if glibc(x86-64))"/>
      <rpm:entry name="quake3-data"/>
      <rpm:entry name="gamelaunch" flags="GE" epoch="0" ver="1.2.0"/>
    </rpm:requires>
    <rpm:conflicts>
      <rpm:entry name="quake3e-git"/>
    </rpm:conflicts>
  </format>
</package>
<package type="rpm">
  <name>quake3-data-gog</name>
  <arch>noarch</arch>
  <size package="1" installed="831117885" archive="1"/>
  <format>
    <rpm:provides>
      <rpm:entry name="quake3-data"/>
      <rpm:entry name="quake3-data-gog" flags="EQ" epoch="0" ver="1" rel="7.fc45"/>
    </rpm:provides>
    <rpm:conflicts>
      <rpm:entry name="quake3-data"/>
    </rpm:conflicts>
  </format>
</package>
</metadata>
XML
  out=$(game_records_fedora)
  [[ $(grep -c '^R' <<<"${out}") == 2 ]] || fail "Fedora records skip other architectures (got: ${out})"
  grep -qxP 'R\tquake3e\t2889698\tquake3e\tquake3e-git\tquake3-data gamelaunch' <<<"${out}" \
    || fail "Fedora record keeps plain names only (got: ${out})"
  grep -qxP 'R\tquake3-data-gog\t831117885\tquake3-data quake3-data-gog\tquake3-data\t' <<<"${out}" \
    || fail 'Fedora noarch record'
  grep -qxP 'I\tquake3-data-steam\tquake3-data quake3-data-steam \tquake3-data ' <<<"${out}" \
    || fail 'Fedora installed record'
)

# shellcheck disable=SC2034,SC2154 # GAMES_* are read by the sourced install_games; ShellCheck cannot see GAMES_SIZE is associative
test_batches() {
  local script
  for script in setup-arch-workstation.sh setup-fedora-workstation.sh; do
    (
      set --
      rpm() { [[ $1 == -E ]] && printf '45\n'; }
      # shellcheck disable=SC1090
      source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/${script}")
      local log=${TEST_ROOT}/batches.log reachable=1
      : >"${log}"
      note() { :; }
      warn() { :; }
      # Fails any transaction holding "broken"; logs every transaction.
      games_install_cmd() { printf '%s\n' "$*" >>"${log}"; [[ " $* " != *' broken '* ]]; }
      games_clear_cache() { printf 'clear\n' >>"${log}"; }
      games_repo_reachable() { (( reachable )); }
      GB=$((1024 * 1024 * 1024))
      GAMES_SPACE="0 0 0 $((500 * GB))"
      GAMES_INSTALL=(a-data a broken c big d)
      GAMES_SIZE=([a-data]=$((6 * GB)) [a]=$((GB / 10)) [broken]=$((5 * GB)) [c]=$((2 * GB)) [big]=$((90 * GB)) [d]=$GB)
      GAMES_NEEDS=([a]=a-data [c]=broken)
      install_games
      [[ $(grep -v clear "${log}" | tr '\n' '|') == 'a-data a broken c|a-data|a|broken|big|d|' ]] \
        || fail "${script}: batches and retries (got: $(tr '\n' '|' <"${log}"))"
      [[ " ${GAMES_FAILED[*]} " == ' broken c ' ]] || fail "${script}: failed set (got: ${GAMES_FAILED[*]})"
      (( $(grep -c clear "${log}") == 6 )) || fail "${script}: the cache is cleared after every transaction"

      # Stops at the first failure once crossdock is gone.
      : >"${log}"; reachable=0
      GAMES_INSTALL=(broken d)
      GAMES_SIZE=([broken]=$GB [d]=$GB)
      GAMES_NEEDS=()
      ( install_games ) 2>/dev/null && fail "${script}: an unreachable repo stops the run"
      [[ $(grep -v clear "${log}" | tr '\n' '|') == 'broken d|' ]] || fail "${script}: no retries once crossdock is gone"

      # A small reserve shrinks the batches: 2 GiB kept free allows 1 GiB.
      : >"${log}"; reachable=1
      GAMES_SPACE="0 0 0 $((2 * GB))"
      GAMES_INSTALL=(e f g)
      GAMES_SIZE=([e]=$((GB / 2)) [f]=$((GB / 2)) [g]=$((GB / 2)))
      install_games
      [[ $(grep -v clear "${log}" | tr '\n' '|') == 'e f|g|' ]] || fail "${script}: batches stay within half the reserve (got: $(tr '\n' '|' <"${log}"))"
      # --keep-free 0 leaves no room for a batch's downloads: one game each.
      : >"${log}"
      GAMES_SPACE="0 0 0 0"
      install_games
      [[ $(grep -v clear "${log}" | tr '\n' '|') == 'e|f|g|' ]] || fail "${script}: no reserve installs one game per transaction (got: $(tr '\n' '|' <"${log}"))"

      # A swap game removes what it replaces right before its transaction; if
      # that removal fails, it is not installed.
      : >"${log}"
      games_remove_cmd() { printf 'remove %s\n' "$*" >>"${log}"; [[ " $* " != *' stuck '* ]]; }
      GAMES_SPACE="0 0 0 $((500 * GB))"
      GAMES_INSTALL=(h new-a new-b)
      GAMES_SIZE=([h]=$GB [new-a]=$GB [new-b]=$GB)
      GAMES_REPLACES=([new-a]=old-a [new-b]=stuck)
      install_games
      [[ $(grep -v clear "${log}" | tr '\n' '|') == 'remove old-a|remove stuck|h new-a|' ]] \
        || fail "${script}: replaced games are removed first (got: $(tr '\n' '|' <"${log}"))"
      [[ " ${GAMES_FAILED[*]} " == ' new-b ' ]] || fail "${script}: a game whose old copy stays fails (got: ${GAMES_FAILED[*]})"
    )
  done
}

# games-repo apply: the repository setup only. Off the LAN it still succeeds,
# and it never selects, installs or opens anything for games.
# shellcheck disable=SC2034 # the sourced run_games_repo_apply reads these
test_games_repo_apply() {
  local script no_upgrade
  for script in setup-arch-workstation.sh setup-fedora-workstation.sh; do
    for no_upgrade in 0 1; do
      (
        set --
        rpm() { [[ $1 == -E ]] && printf '45\n'; }
        # shellcheck disable=SC1090
        source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/${script}")
        local log=${TEST_ROOT}/games-repo.log
        : >"${log}"
        NO_UPGRADE=${no_upgrade} FEDORA_VERSION=45 ARCH=x86_64
        log() { :; }
        note() { :; }
        sudo() { printf 'sudo %s\n' "$*" >>"${log}"; }
        ensure_multilib() { printf 'multilib %s\n' "$1" >>"${log}"; }
        ensure_game_packages_repo() { printf 'repo\n' >>"${log}"; GAME_PACKAGES_REACHABLE=0; }
        command() { [[ $1 == -v ]] && return 0; builtin command "$@"; }
        setup_games_folder() { printf 'games-folder\n' >>"${log}"; }
        apply_rcac_mirror() { printf 'mirror\n' >>"${log}"; }
        for fn in select_games install_games install_games_steam apply_games_firewall games_sudo_keepalive; do
          eval "${fn}() { fail '${script}: games-repo ran ${fn}'; }"
        done
        run_games_repo_apply >/dev/null
        case ${script}:${no_upgrade} in
          setup-arch*:0) want='sudo -v|mirror|multilib 1|repo|sudo pacman -Syu --noconfirm|games-folder|' ;;
          setup-arch*:1) want='sudo -v|mirror|multilib 1|repo|games-folder|' ;;
          setup-fedora*) want='sudo -v|mirror|repo|games-folder|' ;;
        esac
        [[ $(tr '\n' '|' <"${log}") == "${want}" ]] \
          || fail "${script} (--no-upgrade=${no_upgrade}): games-repo steps (got: $(tr '\n' '|' <"${log}"))"
      )
    done
  done
}

# setup_games_folder (games and games-repo): installs the rendered keyfile and
# compiles dconf, merges the user's saved lists over a session bus, and does
# nothing without GNOME Shell.
test_games_folder_setup() {
  local script
  for script in setup-arch-workstation.sh setup-fedora-workstation.sh; do
    (
      set --
      rpm() { [[ $1 == -E ]] && printf '45\n'; }
      # shellcheck disable=SC1090
      source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/${script}")
      local log=${TEST_ROOT}/games-folder.log
      : >"${log}"
      log() { :; }
      note() { :; }
      sudo() { printf 'sudo %s\n' "$*" >>"${log}"; }
      put_file() { printf 'put %s\n' "${*: -1}" >>"${log}"; PUT_FILE_CHANGED=1; }
      # shellcheck disable=SC2034 # read by the sourced setup_games_folder
      apply_games_folder() { printf 'folder\n' >>"${log}"; PUT_FILE_CHANGED=1; }
      reconcile_user_games_folder() { printf 'user\n' >>"${log}"; }
      session_bus_reachable() { return 0; }
      command() { [[ $1 == -v && $2 == gnome-shell ]] && return 1; builtin command "$@"; }
      setup_games_folder
      [[ ! -s ${log} ]] || fail "${script}: Games folder set up without GNOME Shell"
      command() { [[ $1 == -v ]] && return 0; builtin command "$@"; }
      setup_games_folder
      case ${script} in
        setup-arch*) want='put /etc/dconf/profile/user|folder|sudo dconf update|user|' ;;
        setup-fedora*) want='folder|sudo dconf update|sudo restorecon -R /etc/dconf|user|' ;;
      esac
      [[ $(tr '\n' '|' <"${log}") == "${want}" ]] \
        || fail "${script}: Games folder steps (got: $(tr '\n' '|' <"${log}"))"
    )
  done
}

# install_games_steam: games and big-games install the Steam client the way
# full does, only what is missing, and Fedora only on x86_64.
test_games_steam() {
  local log=${TEST_ROOT}/steam.log
  (
    set --
    rpm() { [[ $1 == -E ]] && { printf '45\n'; return 0; }; [[ $1 == -q ]] || return 1; [[ " ${INSTALLED} " == *" ${3} "* ]]; }
    # shellcheck disable=SC1090
    source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/setup-fedora-workstation.sh")
    log() { :; }
    note() { :; }
    warn() { :; }
    sudo() { printf 'sudo %s\n' "$*" >>"${log}"; }
    put_file() { printf 'put %s\n' "${*: -1}" >>"${log}"; }
    retire_vendor_repo_duplicates() { :; }
    dnf_repo_enabled() { [[ $1 == rpmfusion-nonfree-steam ]]; }
    : >"${log}"
    # shellcheck disable=SC2034 # read by the sourced install_games_steam and the rpm stub
    IS_X86_64=1 INSTALLED='fedora-workstation-repositories vulkan-loader.i686'
    install_games_steam || fail 'Fedora Steam install failed'
    [[ $(tr '\n' '|' <"${log}") == 'put /etc/dnf/repos.override.d/80-rpmfusion-nonfree-steam.repo|sudo dnf -y install -- steam mesa-vulkan-drivers.i686|' ]] \
      || fail "Fedora installs only the missing Steam packages (got: $(tr '\n' '|' <"${log}"))"
    : >"${log}"
    INSTALLED='fedora-workstation-repositories steam mesa-vulkan-drivers.i686 vulkan-loader.i686'
    install_games_steam || fail 'Fedora Steam check failed'
    ! grep -q '^sudo dnf' "${log}" || fail 'an installed Steam client is not reinstalled'
    : >"${log}"
    # shellcheck disable=SC2034 # read by the sourced install_games_steam
    IS_X86_64=0 ARCH=aarch64
    install_games_steam || fail 'aarch64 skips Steam without failing'
    [[ ! -s ${log} ]] || fail 'aarch64 does not touch Steam'
    # shellcheck disable=SC2034 # read by the sourced install_games_steam
    IS_X86_64=1
    dnf_repo_enabled() { return 1; }
    ! install_games_steam || fail 'a disabled Steam repository is a failure'
  )
  (
    set --
    # shellcheck disable=SC1090
    source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/setup-arch-workstation.sh")
    log() { :; }
    note() { :; }
    sudo() { printf 'sudo %s\n' "$*" >>"${log}"; }
    pacman() { [[ $1 == -Q && $2 != steam && $2 != lib32-vulkan-radeon ]]; }
    # shellcheck disable=SC2034 # read by the sourced install_games_steam
    GAMES_CACHE=/cache
    : >"${log}"
    local steam_pkgs
    steam_pkgs=$(games_steam_pkgs)
    grep -qx steam <<<"${steam_pkgs}" || fail 'Arch Steam list lacks steam'
    grep -qx lib32-vulkan-intel <<<"${steam_pkgs}" || fail 'Arch Steam list lacks the lib32 drivers full installs'
    install_games_steam || fail 'Arch Steam install failed'
    grep -qx 'sudo pacman -S --needed --noconfirm --cachedir /cache -- steam lib32-vulkan-radeon' "${log}" \
      || fail "Arch installs only the missing Steam packages (got: $(tr '\n' '|' <"${log}"))"
  )
}

# apply_games_firewall: the games policy also opens Steam streaming and
# installs its service file next to the game services.
test_games_firewall_steam() {
  local script
  for script in setup-arch-workstation.sh setup-fedora-workstation.sh; do
    (
      set --
      rpm() { [[ $1 == -E ]] && printf '45\n'; }
      # shellcheck disable=SC1090
      source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/${script}")
      local log=${TEST_ROOT}/fw.log
      : >"${log}"
      # shellcheck disable=SC2034 # read by the sourced helpers
      FILES=${REPO_ROOT}/files IS_X86_64=1 WORK_DIR=${TEST_ROOT}
      log() { :; }
      note() { :; }
      games_firewall_ready() { return 0; }
      # shellcheck disable=SC2034 # read by the sourced apply_games_firewall
      put_file() { printf 'put %s\n' "${*: -1}" >>"${log}"; PUT_FILE_CHANGED=1; }
      sudo() { printf 'sudo %s\n' "$*" >>"${log}"; }
      firewall-cmd() { games_policy_services | paste -sd ' '; }
      apply_games_firewall
      grep -qx 'put /etc/firewalld/services/steam-streaming.xml' "${log}" \
        || fail "${script}: the games profile installs steam-streaming.xml"
      grep -Fq '<service name="steam-streaming"/>' "${TEST_ROOT}/${GAMES_FIREWALL_POLICY}.xml" \
        || fail "${script}: the games policy opens steam-streaming"
      grep -qx 'sudo firewall-cmd --reload' "${log}" || fail "${script}: firewalld reloads after the change"
    )
  done
}

# firewalld refuses policy names over 18 characters (and then ignores its
# whole user configuration), so every policy the scripts write must fit; the
# invalid policy earlier runs wrote is removed and reported.
test_firewalld_policy_names() {
  local script name
  for script in setup-arch-workstation.sh setup-fedora-workstation.sh; do
    (
      set --
      rpm() { [[ $1 == -E ]] && printf '45\n'; }
      # shellcheck disable=SC1090
      source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/${script}")
      (( ${#GAMES_FIREWALL_POLICY} <= 18 )) || fail "${script}: policy ${GAMES_FIREWALL_POLICY} exceeds firewalld's 18 characters"
      [[ ${GAMES_FIREWALL_POLICY} != "${RETIRED_GAMES_FIREWALL_POLICY}" ]] || fail "${script}: the invalid policy name is still in use"
      local log=${TEST_ROOT}/retire.log
      : >"${log}"
      note() { :; }
      sudo() { printf '%s\n' "$*" >>"${log}"; command "$@"; }
      RETIRED_GAMES_POLICY_FILE=${TEST_ROOT}/workstation-lan-games.xml
      : >"${RETIRED_GAMES_POLICY_FILE}"
      FIREWALL_CHANGED=0
      retire_invalid_games_policy
      [[ ! -e ${RETIRED_GAMES_POLICY_FILE} ]] && (( FIREWALL_CHANGED == 1 )) \
        || fail "${script}: the invalid games policy file is not removed"
      FIREWALL_CHANGED=0
      retire_invalid_games_policy
      (( FIREWALL_CHANGED == 0 )) || fail "${script}: removing a missing file reloads firewalld"
      # Both firewall steps (games and core/full) retire it.
      [[ $(grep -c '^ *retire_invalid_games_policy$' "${REPO_ROOT}/${script}") == 2 ]] \
        || fail "${script}: retire_invalid_games_policy is not called by both firewall steps"
    )
  done
  for name in $(grep -oE 'policies/lan-ipxe-[a-z-]+\.xml' "${REPO_ROOT}/update-pxe-images.sh" | sed 's|policies/||; s|\.xml$||' | sort -u); do
    (( ${#name} <= 18 )) || fail "update-pxe-images.sh: policy ${name} exceeds firewalld's 18 characters"
  done
}

test_dry_runs() {
  local out script
  for script in setup-arch-workstation.sh setup-fedora-workstation.sh; do
    out=$(bash "${REPO_ROOT}/${script}" --profile games --dry-run) || fail "${script} games dry run failed"
    grep -q '^Profile: games; mode: dry-run' <<<"${out}" || fail "${script} games dry run announces itself"
    grep -q 'standalone; nothing from the core or full profiles' <<<"${out}" || fail "${script} games is standalone"
    grep -q 'GOG, Steam, other sources' <<<"${out}" || fail "${script} games dry run states the source order"
    grep -q '20% of the /opt filesystem' <<<"${out}" || fail "${script} games dry run states the reserve"
    ! grep -Eqi 'rustup|antigravity|clamav|firewalld zone' <<<"${out}" || fail "${script} games dry run leaves the workstation alone"
    grep -q 'only games under 50 GiB installed' <<<"${out}" || fail "${script} games dry run states the size split"
    grep -q 'PLAN: Steam client' <<<"${out}" || fail "${script} games dry run installs the Steam client"
    bash "${REPO_ROOT}/${script}" --help | grep -Fq -- '--profile core|full|games|big-games|games-repo' \
      || fail "${script} --help documents games, big-games and games-repo"

    # big-games: the same steps for the games of 50 GiB or more.
    out=$(bash "${REPO_ROOT}/${script}" --profile big-games --dry-run) || fail "${script} big-games dry run failed"
    grep -q '^Profile: big-games; mode: dry-run' <<<"${out}" || fail "${script} big-games dry run announces itself"
    grep -q 'only games of 50 GiB installed or more' <<<"${out}" || fail "${script} big-games dry run states the size split"
    grep -q '20% of the /opt filesystem' <<<"${out}" || fail "${script} big-games dry run states the reserve"
    grep -q 'GNOME app-grid Games folder' <<<"${out}" || fail "${script} big-games dry run adds the Games folder"
    ! grep -Eqi 'rustup|antigravity|clamav|firewalld zone' <<<"${out}" || fail "${script} big-games dry run leaves the workstation alone"

    # games-repo: the same repository setup, and nothing else.
    out=$(bash "${REPO_ROOT}/${script}" --profile games-repo --dry-run) || fail "${script} games-repo dry run failed"
    grep -q '^Profile: games-repo; mode: dry-run' <<<"${out}" || fail "${script} games-repo dry run announces itself"
    grep -q 'standalone; nothing from the core or full profiles' <<<"${out}" || fail "${script} games-repo is standalone"
    grep -q 'game-packages repository: .*38C92DEA894BB3E48C50D6F0B48EFCBE62AAFAB2' <<<"${out}" \
      || fail "${script} games-repo dry run sets up the pinned game-packages repository"
    grep -q 'no games and no firewalld policy' <<<"${out}" || fail "${script} games-repo dry run installs no games"
    grep -q 'GNOME app-grid Games folder' <<<"${out}" || fail "${script} games-repo dry run adds the Games folder"
    grep -q 'RCAC mirror' <<<"${out}" || fail "${script} games-repo dry run sets the RCAC mirror"
    ! grep -Eqi 'GOG, Steam|Steam client|/opt filesystem|stop unless|rustup|antigravity|clamav' <<<"${out}" \
      || fail "${script} games-repo dry run goes beyond the repository setup"
  done
  # --keep-free: 0-99 for the games and big-games profiles only.
  local args rc err
  for script in setup-arch-workstation.sh setup-fedora-workstation.sh; do
    bash "${REPO_ROOT}/${script}" --help | grep -Fq -- '--keep-free PERCENT' || fail "${script} --help documents --keep-free"
    grep -q '1% of the /opt filesystem' <<<"$(bash "${REPO_ROOT}/${script}" --profile games --keep-free 1 --dry-run)" \
      || fail "${script} games --keep-free 1 dry run states the reserve"
    grep -q '0% of the /opt filesystem' <<<"$(bash "${REPO_ROOT}/${script}" --profile big-games --keep-free 0 --dry-run)" \
      || fail "${script} big-games --keep-free 0 dry run states the reserve"
    for args in '--profile games --keep-free' '--profile games --keep-free 100' '--profile games --keep-free -1' \
                '--profile games --keep-free five' '--keep-free 5' '--profile full --keep-free 5' '--profile games-repo --keep-free 5'; do
      rc=0
      # shellcheck disable=SC2086 # deliberate word splitting of the case
      err=$(bash "${REPO_ROOT}/${script}" ${args} --dry-run 2>&1 >/dev/null) || rc=$?
      [[ ${rc} == 1 && ${err} == *Usage:* ]] || fail "${script} ${args}: exited ${rc}, expected 1 with usage"
    done
  done
  out=$(bash "${REPO_ROOT}/setup-arch-workstation.sh" --profile games-repo --dry-run --no-upgrade)
  grep -q 'no pacman -Syu (--no-upgrade)' <<<"${out}" || fail 'Arch games-repo --no-upgrade still syncs'
  bash "${REPO_ROOT}/setup-fedora-workstation.sh" --profile bogus --dry-run >/dev/null 2>&1 \
    && fail 'an unknown profile was accepted'
  return 0
}

test_selector
test_keep_free
test_split
test_arch_records
test_fedora_records
test_batches
test_games_repo_apply
test_games_folder_setup
test_games_steam
test_games_firewall_steam
test_firewalld_policy_names
test_dry_runs
printf 'games profile: PASS (awk: %s)\n' "$(awk -W version 2>/dev/null | head -n 1 || awk --version | head -n 1)"
