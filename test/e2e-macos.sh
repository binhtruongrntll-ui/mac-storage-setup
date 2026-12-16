#!/bin/bash
# =====================================================================
#  真实 macOS 上的端到端测试（GitHub Actions 里运行）
#  End-to-end test on real macOS (runs in GitHub Actions).
#  用一个 APFS 磁盘镜像假装外置盘，在临时主目录里跑完整流程：
#  扩容 → 状态 → 改名后修复 → 撤销 → 清理 → 中断恢复
#  An APFS disk image stands in for the external drive; everything runs
#  inside a temporary home folder.
# =====================================================================
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/mac-storage-setup.sh"
T="$(mktemp -d)"
H="$T/home"; L="$H/Library"
FAILS=0

check() { if eval "$1"; then echo "ok   - $2"; else echo "FAIL - $2"; FAILS=$((FAILS+1)); fi; }
big() { mkdir -p "$(dirname "$1")"; dd if=/dev/zero of="$1" bs=1048576 count="${2:-2}" 2>/dev/null; }
# 用 macOS 自带的 bash 3.2 运行 / always use the stock bash 3.2
run() { local name="$1" input="$2"; shift 2; printf "$input" | HOME="$H" /bin/bash "$S" "$@" > "$T/out-$name.txt" 2>&1; }
show() { echo "----- $1 -----"; cat "$T/out-$1.txt"; }

/bin/bash --version | head -n 1
sw_vers

# ---------- 假外置盘 / fake external drive ----------
hdiutil create -quiet -size 1g -fs APFS -volname "MSS Test" "$T/disk.dmg"
hdiutil attach -quiet -nobrowse "$T/disk.dmg"
V="/Volumes/MSS Test"
[ -d "$V" ] || { echo "disk image did not mount"; exit 1; }

export MSS_VOLUME="$V" MSS_APPS_ROOT="$T/Apps" MSS_TTY=/dev/stdin MSS_SKIP_APP_CHECK=1 \
       MSS_MIN_FOLDER_KB=1024 MSS_MIN_CACHE_KB=1024 MSS_LANG=zh

# ---------- 测试数据 / fixtures ----------
mkdir -p "$H/Projects/app/src" "$T/Apps/Unity Hub.app" "$L/Developer/Xcode/Archives/a"
echo hi > "$H/Projects/app/src/main.py"; ln -s src/main.py "$H/Projects/app/run.py"
big "$H/Projects/app/model.bin" 3; big "$H/My Art/a.blend"
big "$H/Dropbox/sub/f"; : > "$H/Dropbox/.dropbox"
big "$H/.cache/huggingface/hub/m.bin"; big "$H/.npm/_cacache/x"
big "$L/Developer/Xcode/DerivedData/x/b"
big "$L/Application Support/MobileSync/Backup/dev/b"
big "$T/Apps/Unity/Hub/Editor/2022.3.1f1/Unity.app/Contents/bin"
printf 'export FOO=1\n' > "$H/.zshrc"

# ---------- 1. 扩容 / set up ----------
run setup "'$H/Dropbox/sub'\n'$H/My Art' \n\na\n\ny\n\n"
# shellcheck disable=SC2034  # used inside check strings
O="$T/out-setup.txt"
check 'grep -q "跳过云同步文件夹 ~/Dropbox" "$O"' "cloud-sync folder is skipped"
check 'grep -q "云同步文件夹（或在其中）" "$O"' "dragged-in cloud-sync subfolder is refused"
check '[ -L "$H/Projects" ] && [ "$(cat "$H/Projects/app/run.py")" = hi ]' "project folder linked, relative links inside still work"
check '[ -L "$H/My Art" ] && [ -L "$H/.cache/huggingface" ] && [ -L "$H/.npm" ] && [ -L "$L/Application Support/MobileSync/Backup" ]' "folders, caches and backups linked"
check '[ -L "$L/Developer/Xcode/Archives" ] && [ -z "$(ls -A "$L/Developer/Xcode/DerivedData")" ]' "Xcode archives linked, DerivedData cleared"
check '[ -d "$V/Unity/Hub/Editor/2022.3.1f1/Unity.app" ] && [ ! -e "$T/Apps/Unity/Hub/Editor/2022.3.1f1" ]' "Unity editor moved"
check '! grep -q "✗" "$O"' "no errors during setup"
check 'grep -q "外置盘「MSS Test」没挂载" "$H/.zshrc"' "Chinese text next to variables is intact (bash 3.2)"
check 'zsh -n "$H/.zshrc" && [ "$(HOME="$H" zsh -c "source $H/.zshrc; echo \$HF_HOME")" = "$V/AI/huggingface" ]' ".zshrc block is valid zsh and exports HF_HOME"
check '! pmset -g | grep -q disksleep || [ "$(pmset -g | awk '"'"'$1=="disksleep"{print $2}'"'"')" = 0 ]' "disk sleep turned off"
check '[ "$(defaults read /Library/Preferences/SystemConfiguration/autodiskmount AutomountDisksWithoutUserLogin)" = 1 ]' "mount at boot enabled"

# ---------- 2. 状态 / status ----------
MSS_LANG=en run status '\n' --status
check 'grep -q "item(s) OK" "$T/out-status.txt" && ! grep -q "with problems" "$T/out-status.txt"' "--status reports everything OK (English UI)"

# ---------- 3. 外置盘改名 → 修复 / rename the drive → relink ----------
diskutil rename "$V" "MSS Test 2" >/dev/null
V2="/Volumes/MSS Test 2"; export MSS_VOLUME="$V2"
check '[ -d "$V2" ] && [ ! -e "$H/Projects/app/run.py" ]' "after renaming, the old links are broken"
run status2 '\n' --status
check 'grep -q "链接失效" "$T/out-status2.txt"' "--status spots the broken links"
run relink '\n' --relink
check '[ "$(cat "$H/Projects/app/run.py")" = hi ] && [ "$(readlink "$H/Projects")" = "$V2/Home/Projects" ]' "--relink fixes the links"
check 'zsh -n "$H/.zshrc" && grep -q "MSS Test 2/AI/huggingface" "$H/.zshrc"' "--relink updates .zshrc"
check 'grep -q "MSS Test 2/Unity" "$L/Application Support/UnityHub/secondaryInstallPath.json"' "--relink updates Unity Hub"

# ---------- 4. 撤销 / undo ----------
run undo 'y\n\n' --undo
check '[ -d "$H/Projects" ] && [ ! -L "$H/Projects" ] && [ "$(cat "$H/Projects/app/run.py")" = hi ]' "--undo copies projects back"
check '[ ! -L "$H/.cache/huggingface" ] && [ -d "$T/Apps/Unity/Hub/Editor/2022.3.1f1/Unity.app" ]' "--undo restores caches and the Unity editor"
check '! grep -q "mac-storage-setup" "$H/.zshrc" && grep -q FOO "$H/.zshrc"' "--undo removes only its own .zshrc block"

# ---------- 5. 清理 / cleanup（按真实的 /Volumes 查找外置盘） ----------
printf 'y\n\n' | HOME="$H" MSS_VOLUME="" /bin/bash "$S" --cleanup > "$T/out-cleanup.txt" 2>&1
check '! ls -d "$H"/mac-storage-setup-originals-* >/dev/null 2>&1' "--cleanup deletes the stashed originals"

# ---------- 6. 中断恢复 / recovery after an interruption ----------
SD="$V2/.mac-storage-setup"
mkdir -p "$V2/Home/Projects"; echo partial > "$V2/Home/Projects/x"
printf 'copying\tlink\t%s\t%s\t\n' "$H/Projects" "$V2/Home/Projects" > "$SD/inprogress"
run recover '\n' --relink
check '[ ! -e "$V2/Home/Projects" ] && [ ! -e "$SD/inprogress" ] && [ -d "$H/Projects" ]' "an interrupted copy is cleaned up"

hdiutil detach -quiet "$V2" || hdiutil detach -force -quiet "$V2"
echo
if [ "$FAILS" -gt 0 ]; then
  for f in setup status relink undo cleanup recover; do show "$f"; done
  echo "$FAILS check(s) failed"; exit 1
fi
echo "all checks passed"
