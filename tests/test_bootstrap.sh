#!/usr/bin/env bash
# Test of bootstrap.sh in throwaway homes: ./tests/test_bootstrap.sh
# ssh, ssh-add, pbcopy and open are replaced by stubs: real ssh would read the REAL ~/.ssh/config
# (it ignores $HOME) and could log in with real keys; pbcopy/open would touch the real clipboard/browser.

BOOT="$(cd "$(dirname "$0")/.." && pwd)/bootstrap.sh"
S=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/bootstrap-test.XXXX")" && pwd -P)
pass=0 fail=0

check() { # <description> <command...>
    if "${@:2}" > /dev/null 2>&1; then echo "  ok   $1"; ((pass++)); else echo "  FAIL $1"; ((fail++)); fi
}

make_stubs() { # <dir> <ssh output>
    mkdir -p "$1"
    printf '#!/bin/sh\necho "%s" >&2\nexit 1\n' "$2" > "$1/ssh"
    printf '#!/bin/sh\necho "stub: $0 $*" >> "%s/stub-calls.log"\n' "$S" > "$1/ssh-add"
    cp "$1/ssh-add" "$1/pbcopy"; cp "$1/ssh-add" "$1/open"
    chmod +x "$1"/*
}

run_boot() { # <home> <stub dir> <extra env> [pattern=>answer ...]
    local home=$1 stubs=$2 env="NO_COLOR=1 $3"; shift 3
    local script="set timeout 30; log_user 0; log_file -a -noappend $S/out.log; spawn env HOME=$home PATH=$stubs:$PATH SSH_AUTH_SOCK=/nonexistent $env bash $BOOT\n"
    local pair
    for pair in "$@"; do
        script+="expect {${pair%%=>*}} { send -- {${pair#*=>}} } timeout { puts \"TIMEOUT waiting for: ${pair%%=>*}\"; exit 2 }\n"
    done
    script+="expect eof; catch wait result; exit [lindex \$result 3]\n"
    printf "$script" > "$S/dialog.exp"
    expect "$S/dialog.exp"
}

echo "### Fresh Mac, key not yet added to GitHub"
H="$S/home1"; mkdir -p "$H"
make_stubs "$S/stubs-denied" "git@github.com: Permission denied (publickey)."
run_boot "$H" "$S/stubs-denied" "" \
    "Label for this Mac=>testmac\r" "Enter passphrase=>\r" "Enter same passphrase=>\r" \
    "Title: personal@testmac 20=>" "Copy it to the clipboard=>n" "Open GitHub=>n" "test the connection again=>n"
rc=$?
check "stops with an error when the key isn't on GitHub yet" test "$rc" -eq 1
check "key ~/.ssh/id_ed25519_personal with comment personal@testmac YYYY-MM" grep -qE 'personal@testmac [0-9]{4}-[0-9]{2}$' "$H/.ssh/id_ed25519_personal.pub"
check "no Mac label file before a dots repo is cloned" test ! -e "$H/.config/contexts/.machine"
check "~/.ssh is 700, config files 600" bash -c "[[ \$(stat -f %Lp '$H/.ssh') == 700 && \$(stat -f %Lp '$H/.ssh/config') == 600 && \$(stat -f %Lp '$H/.ssh/config.local') == 600 ]]"
check "config.local has github.com with the new key" bash -c "grep -q '^Host github.com' '$H/.ssh/config.local' && grep -q 'IdentityFile ~/.ssh/id_ed25519_personal' '$H/.ssh/config.local'"
check "~/.ssh/config includes config.local" grep -qx 'Include ~/.ssh/config.local' "$H/.ssh/config"
check "GitHub host keys pinned (3 key types)" test "$(grep -c '^github.com ' "$H/.ssh/known_hosts")" -eq 3
check "clipboard & browser untouched when declined" bash -c "! grep -qE 'pbcopy|open' '$S/stub-calls.log' 2> /dev/null"

echo; echo "### Re-run: existing key reused, nothing duplicated"
run_boot "$H" "$S/stubs-denied" "" "Copy it to the clipboard=>n" "Open GitHub=>n" "test the connection again=>n"
check "github.com entry not duplicated" test "$(grep -c '^Host github.com' "$H/.ssh/config.local")" -eq 1
check "host keys not duplicated" test "$(grep -c '^github.com ' "$H/.ssh/known_hosts")" -eq 3

echo; echo "### Key works -> clones the dotfiles (local test repo instead of GitHub)"
git init -q --bare "$S/remote.git"
git clone -q "$S/remote.git" "$S/seed" 2> /dev/null
mkdir -p "$S/seed/setup" && printf '#!/usr/bin/env bash\necho SETUP-RAN > "$HOME/setup-ran"\n' > "$S/seed/setup/setup.sh"
git -C "$S/seed" add -A && git -C "$S/seed" -c user.name=t -c user.email=t@t commit -qm init && git -C "$S/seed" push -q origin HEAD 2> /dev/null
make_stubs "$S/stubs-ok" "Hi tester! You've successfully authenticated, but GitHub does not provide shell access."
run_boot "$H" "$S/stubs-ok" "DOTFILES_REPO_URL=$S/remote.git" "Clone dotfiles=>y" "Run the dotfiles setup=>y"
rc=$?
check "exits cleanly" test "$rc" -eq 0
check "dotfiles cloned to ~/Developer/dotfiles" test -f "$H/Developer/dotfiles/setup/setup.sh"
check "setup.sh ran" grep -q SETUP-RAN "$H/setup-ran"
check "no Mac label file for a repo without dots" test ! -e "$H/.config/contexts/.machine"

echo; echo "### New layout: dots/dots setup is preferred"
mkdir -p "$S/seed/dots" && printf '#!/usr/bin/env bash\necho "DOTS-RAN $*" > "$HOME/dots-ran"\n' > "$S/seed/dots/dots" && chmod +x "$S/seed/dots/dots"
git -C "$S/seed" add -A && git -C "$S/seed" -c user.name=t -c user.email=t@t commit -qm layout && git -C "$S/seed" push -q origin HEAD 2> /dev/null
run_boot "$H" "$S/stubs-ok" "DOTFILES_REPO_URL=$S/remote.git" "Pull latest dotfiles=>y" "Run the dotfiles setup=>y"
check "dots/dots setup ran instead of setup/setup.sh" bash -c "grep -qx 'DOTS-RAN setup' '$H/dots-ran'"
check "Mac label from the key comment shared with contexts.sh" grep -qx testmac "$H/.config/contexts/.machine"

new_remote() { # <name> <file> <content>: bare repo with one file, prints its path
    git init -q --bare "$S/$1.git"
    git clone -q "$S/$1.git" "$S/$1-seed" 2> /dev/null
    mkdir -p "$(dirname "$S/$1-seed/$2")" && printf '%s' "$3" > "$S/$1-seed/$2"
    git -C "$S/$1-seed" add -A && git -C "$S/$1-seed" -c user.name=t -c user.email=t@t commit -qm init
    git -C "$S/$1-seed" push -q origin HEAD 2> /dev/null
    echo "$S/$1.git"
}

echo; echo "### Someone else's dotfiles: own folder, key name & label, install.sh"
H2="$S/home2"; mkdir -p "$H2"
other=$(new_remote other install.sh $'#!/usr/bin/env bash\npwd > "$HOME/install-ran"\n')
run_boot "$H2" "$S/stubs-ok" "DOTFILES_REPO_URL=$other DOTFILES_DIR=$H2/code/dotfiles SSH_KEY_NAME=id_ed25519_me SSH_KEY_LABEL=me" \
    "Label for this Mac=>othermac\r" "Enter passphrase=>\r" "Enter same passphrase=>\r" \
    "Clone dotfiles=>y" "Run the dotfiles setup (install.sh)=>y"
rc=$?
check "exits cleanly" test "$rc" -eq 0
check "key ~/.ssh/id_ed25519_me with comment me@othermac YYYY-MM" grep -qE 'me@othermac [0-9]{4}-[0-9]{2}$' "$H2/.ssh/id_ed25519_me.pub"
check "no personal key made" test ! -e "$H2/.ssh/id_ed25519_personal"
check "config.local has github.com with that key" grep -q 'IdentityFile ~/.ssh/id_ed25519_me' "$H2/.ssh/config.local"
check "cloned to DOTFILES_DIR" test -f "$H2/code/dotfiles/install.sh"
check "install.sh ran inside the repo" grep -qx "$H2/code/dotfiles" "$H2/install-ran"
check "no Mac label file (not a dots repo)" test ! -e "$H2/.config/contexts/.machine"

echo; echo "### Repo without a setup script: clone only"
H3="$S/home3"; mkdir -p "$H3"
bare=$(new_remote bare README.md "just files")
run_boot "$H3" "$S/stubs-ok" "DOTFILES_REPO_URL=$bare" \
    "Label for this Mac=>m3\r" "Enter passphrase=>\r" "Enter same passphrase=>\r" \
    "Clone dotfiles=>y" "no setup script found=>"
rc=$?
check "exits cleanly, says there's no setup script" test "$rc" -eq 0
check "cloned" test -f "$H3/Developer/dotfiles/README.md"

echo; echo "### Prompts: one look (plain), Enter does nothing, y answers, one answered line, the default"
H4="$S/home4"; mkdir -p "$H4"
run_boot "$H4" "$S/stubs-denied" "" \
    "Label for this Mac (=>\r" "Enter passphrase=>\r" "Enter same passphrase=>\r" \
    "Copy it to the clipboard?   y yes · n no =>\r" "Copy it to the clipboard?   y yes · n no =>y" \
    "Open GitHub=>n" "test the connection again=>n"
rc=$?
check "stops with an error after the last 'no'" test "$rc" -eq 1
check "question: indented, keys after it, no [Y/n] or [y/n]?" grep -q '^  Copy it to the clipboard?   y yes · n no ' "$S/out.log"
check "no [Y/n] / [y/n] suffix anywhere" bash -c "! grep -qE '\[[Yy]/[Nn]\]' '$S/out.log'"
check "Enter alone does nothing: the question is asked again" test "$(grep -c 'Copy it to the clipboard?   y yes' "$S/out.log")" -eq 2
check "y answers in one line: '  <question> › yes'" grep -q '^  Copy it to the clipboard? › yes' "$S/out.log"
check "n answers '› no'" grep -q '^  Open GitHub.s .new SSH key. page? › no' "$S/out.log"
check "ask_for_value: '  <question> (<default>): ' and Enter takes the default" grep -qE '^  Label for this Mac \(shown in the SSH key comment\) \(.+\): ' "$S/out.log"
check "ask_for_value leaves '  <question> › <default>'" grep -qE '^  Label for this Mac \(shown in the SSH key comment\) › .+' "$S/out.log"
check "plain: no emoji, no escape sequences" bash -c "! grep -qP '❓|\x1b' '$S/out.log' 2> /dev/null && ! LC_ALL=C grep -q \$'\033' '$S/out.log'"

echo; echo "### Prompts in a terminal: emoji, cursor moves"
mkdir -p "$S/home5"
run_boot "$S/home5" "$S/stubs-denied" "NO_COLOR= TERM=xterm" \
    "Label for this Mac (=>x\r" "Enter passphrase=>\r" "Enter same passphrase=>\r" \
    "Copy it to the clipboard?=>y" "Open GitHub=>n" "test the connection again=>n"
check "terminal: question with ❓" grep -q '❓' "$S/out.log"
check "terminal: answered line overwrites the prompt" bash -c "LC_ALL=C grep -q \$'\r\033\[2K' '$S/out.log'"

echo; echo "### No terminal: confirm stops, never guesses"
H6="$S/home6"; mkdir -p "$H6"
nottyrun() { python3 -I -c 'import subprocess,sys;sys.exit(subprocess.call(sys.argv[1:],stdin=subprocess.DEVNULL,start_new_session=True))' "$@"; }
out=$(nottyrun env HOME="$H" PATH="$S/stubs-denied:$PATH" SSH_AUTH_SOCK=/nonexistent bash "$BOOT" 2>&1); rc=$?
check "no terminal: exits 1 with an error" test "$rc" -eq 1
check "no terminal: says it can't ask, names the question" grep -q "Can't ask without a terminal: Copy it to the clipboard?" <<< "$out"

echo; echo "### Result: $pass passed, $fail failed"
if ((fail == 0)); then
    [[ -n $S && -d $S ]] && rm -rf -- "$S"
else
    echo "    (test files kept in $S)"
fi
((fail == 0))
