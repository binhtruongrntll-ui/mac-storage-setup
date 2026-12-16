#!/bin/bash
# =====================================================================
#  mac-storage-setup
#  把 Mac 上的大文件夹、AI 模型和开发缓存一键搬到外置 SSD，原路径保持不变。
#  Move big folders, AI models and dev caches on any Mac to an external SSD,
#  keeping every original path working.
#
#  bash mac-storage-setup.sh              扩容 / set up
#  bash mac-storage-setup.sh --dry-run    只看计划，不动手 / preview only
#  bash mac-storage-setup.sh --status     查看状态 / show status
#  bash mac-storage-setup.sh --undo       撤销 / undo
#  bash mac-storage-setup.sh --relink     外置盘改名后修复链接 / fix links after renaming the drive
#  bash mac-storage-setup.sh --cleanup    删除迁移前的原件备份 / delete stashed originals
#
#  https://github.com/binhtruongrntll-ui/mac-storage-setup
#  MIT License · 兼容 macOS 自带的 bash 3.2 / works with the stock bash 3.2
# =====================================================================
if [ -z "${BASH_VERSION:-}" ]; then exec /bin/bash "$0" "$@"; fi

VERSION="1.0.0"
TS="$(date +%Y%m%d-%H%M%S)"
STATE_NAME=".mac-storage-setup"
MARK_BEGIN="# >>> mac-storage-setup >>>"
MARK_END="# <<< mac-storage-setup <<<"
ZSHRC="${ZSHRC:-$HOME/.zshrc}"
BACKUP_PREFIX="mac-storage-setup-originals"
BACKUP_DIR="$HOME/$BACKUP_PREFIX-$TS"
APPS="${MSS_APPS_ROOT:-/Applications}"
VOLUMES_ROOT="${MSS_VOLUMES_ROOT:-/Volumes}"
TTY="${MSS_TTY:-/dev/tty}"
UNITY_JSON="$HOME/Library/Application Support/UnityHub/secondaryInstallPath.json"
MIN_CACHE_KB="${MSS_MIN_CACHE_KB:-102400}"      # 100 MB：更小的缓存不值得搬 / smaller caches are not worth moving
MIN_FOLDER_KB="${MSS_MIN_FOLDER_KB:-1048576}"    # 1 GB：主目录里列出的大文件夹下限 / home folders listed from this size
FAILS=0
DRY_RUN=0
STASHED=""
if stat -f %z / >/dev/null 2>&1; then SIZE_FMT="-f %z"; else SIZE_FMT="-c %s"; fi

case "$0" in
  */*) SCRIPT_PATH="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")" ;;
  *)   SCRIPT_PATH="mac-storage-setup.sh" ;;
esac

detect_lang() {
  local l="${MSS_LANG:-}"
  [ -z "$l" ] && l="$(defaults read -g AppleLanguages 2>/dev/null | sed -n '2p' | tr -d ' ",')"
  [ -z "$l" ] && l="${LANG:-en}"
  case "$l" in zh*|ZH*) UI=zh ;; *) UI=en ;; esac
}
UI=en

if [ -t 1 ]; then
  C_R=$'\033[31m'; C_G=$'\033[32m'; C_Y=$'\033[33m'; C_B=$'\033[1m'; C_0=$'\033[0m'
else
  C_R=""; C_G=""; C_Y=""; C_B=""; C_0=""
fi

# msg "中文" "English"：按系统语言二选一 / pick by system language
msg()  { if [ $# -ge 2 ] && [ "$UI" != zh ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
say()  { printf '%s\n' "$(msg "$@")"; }
step() { printf '\n%s== %s ==%s\n' "$C_B" "$(msg "$@")" "$C_0"; }
ok()   { printf '%s✓ %s%s\n' "$C_G" "$(msg "$@")" "$C_0"; }
warn() { printf '%s! %s%s\n' "$C_Y" "$(msg "$@")" "$C_0"; }
err()  { printf '%s✗ %s%s\n' "$C_R" "$(msg "$@")" "$C_0"; }

pause_exit() {
  printf '\n%s' "$(msg "按回车键结束…" "Press Return to exit…")"
  read -r _ <"$TTY" 2>/dev/null
  exit "${1:-0}"
}
die() { err "$@"; pause_exit 1; }

# ask "中文问题" "English question" [y|n]  —— 回答“是”返回 0 / returns 0 on yes
ask() {
  local q def="${3:-n}" hint a
  q="$(msg "$1" "$2")"
  if [ "$def" = y ]; then hint="[Y/n]"; else hint="[y/N]"; fi
  while :; do
    printf '%s %s ' "$q" "$hint"
    read -r a <"$TTY" || a=""
    [ -z "$a" ] && a="$def"
    case "$a" in
      y|Y|yes|Yes|YES|是) return 0 ;;
      n|N|no|No|NO|否)    return 1 ;;
    esac
  done
}

kb_of()   { du -sk "$1" 2>/dev/null | awk '{s+=$1} END{print s+0}'; }
free_kb() { df -k "$1" 2>/dev/null | awk 'NR==2{print $4+0}'; }
human() {
  awk -v k="${1:-0}" 'BEGIN{
    if (k>=1048576) printf "%.1f GB", k/1048576;
    else if (k>=1024) printf "%.0f MB", k/1024;
    else printf "%d KB", k }'
}
# 只数普通文件、文件夹和链接（socket 之类不算）/ count files, dirs and links only
count_entries() { find "$1" \( -type f -o -type d -o -type l \) ! -name .DS_Store 2>/dev/null | wc -l | tr -d ' '; }
# 普通文件总字节数 / total bytes of regular files
# shellcheck disable=SC2086
bytes_of() { find "$1" -type f ! -name .DS_Store -print0 2>/dev/null | xargs -0 stat $SIZE_FMT 2>/dev/null | awk '{s+=$1} END{printf "%.0f\n", s}'; }
newer_n() { find "$1" -newer "$2" ! -type d ! -name .DS_Store 2>/dev/null | wc -l | tr -d ' '; }
sq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
rev_lines() { if tail -r /dev/null >/dev/null 2>&1; then tail -r "$1"; else tac "$1"; fi; }
short() { case "$1" in "$HOME"/*) printf '%s' "~/${1#"$HOME"/}" ;; *) printf '%s' "$1" ;; esac; }

# ---------------------------------------------------------------------
#  外置盘 / External drive
# ---------------------------------------------------------------------
pick_volume() {
  local v info cands=() n i c
  if [ -n "${MSS_VOLUME:-}" ]; then   # 直接指定外置盘 / pick the drive explicitly
    [ -d "$MSS_VOLUME" ] || die "MSS_VOLUME 指向的位置不存在：$MSS_VOLUME" "MSS_VOLUME does not exist: $MSS_VOLUME"
    EXT="${MSS_VOLUME%/}"; VOL_NAME="$(basename "$EXT")"; return 0
  fi
  for v in "$VOLUMES_ROOT"/*; do
    [ -d "$v" ] && [ ! -L "$v" ] || continue
    info="$(diskutil info "$v" 2>/dev/null)" || continue
    printf '%s\n' "$info" | grep -Eq 'Device Location:[[:space:]]+External|Internal:[[:space:]]+No' || continue
    printf '%s\n' "$info" | grep -Eq 'Protocol:[[:space:]]+Disk Image' && continue
    printf '%s\n' "$info" | grep -Eiq 'Role.*Backup' && continue
    cands+=("$v")
  done
  n=${#cands[@]}
  [ "$n" -gt 0 ] || die "没找到外置盘。请先接好外置 SSD，并用「磁盘工具」抹成 APFS。" \
                        "No external drive found. Connect it and erase it as APFS in Disk Utility first."
  if [ "$n" -eq 1 ]; then
    EXT="${cands[0]}"
    ask "使用外置盘「$(basename "$EXT")」？" "Use external drive \"$(basename "$EXT")\"?" y || pause_exit 0
  else
    say "检测到多个外置盘：" "Several external drives found:"
    i=0; while [ $i -lt "$n" ]; do say "  $((i+1)). $(basename "${cands[$i]}")"; i=$((i+1)); done
    while :; do
      printf '%s' "$(msg "输入编号：" "Enter a number: ")"; read -r c <"$TTY" || c=""
      case "$c" in ''|*[!0-9]*) continue ;; esac
      [ "$c" -ge 1 ] && [ "$c" -le "$n" ] && break
    done
    EXT="${cands[$((c-1))]}"
  fi
  VOL_NAME="$(basename "$EXT")"
}

check_volume() {
  local info fs pers proto
  info="$(diskutil info "$EXT" 2>/dev/null)"
  fs="$(printf '%s\n' "$info" | awk -F': *' '/Type \(Bundle\)/{print $2; exit}')"
  pers="$(printf '%s\n' "$info" | awk -F': *' '/File System Personality/{print $2; exit}')"
  proto="$(printf '%s\n' "$info" | awk -F': *' '/Protocol:/{print $2; exit}')"
  [ "$fs" = apfs ] || die "「${VOL_NAME}」不是 APFS（现在是 ${fs:-未知}）。请先用磁盘工具抹成 APFS。" \
                          "\"$VOL_NAME\" is not APFS (it is ${fs:-unknown}). Erase it as APFS in Disk Utility first."
  ok "格式：APFS" "Format: APFS"
  case "$pers" in *[Cc]ase-sensitive*)
    warn "这是「区分大小写」的 APFS，Adobe、Steam 等软件可能出问题。" \
         "This APFS volume is case-sensitive; apps like Adobe and Steam may misbehave."
    ask "仍然继续？" "Continue anyway?" n || pause_exit 1 ;;
  esac
  case "$proto" in
    PCI*) ok "连接：PCIe（雷雳 / USB4 满速模式）" "Link: PCIe (Thunderbolt / USB4 full speed)" ;;
    USB*) warn "连接：USB。40Gbps 硬盘盒在这个模式下只有约 1GB/s：请插机身背面的雷雳口、用原装线。" \
               "Link: USB. A 40Gbps enclosure only does ~1GB/s in this mode: use a Thunderbolt port and the bundled cable."
          ask "仍然继续？" "Continue anyway?" y || pause_exit 1 ;;
    *)    warn "连接方式：${proto:-未知}" "Link: ${proto:-unknown}" ;;
  esac
  if printf '%s\n' "$info" | grep -Eq 'FileVault:[[:space:]]+Yes'; then
    warn "外置盘已加密：登录后才会解锁，开机到登录之前链接暂时不可用，这是正常的。" \
         "The drive is encrypted: it unlocks after login, so links are unavailable until then. That is expected."
  fi
}

init_state() {
  STATE_DIR="$EXT/$STATE_NAME"
  MANIFEST="$STATE_DIR/manifest.tsv"
  mkdir -p "$STATE_DIR" 2>/dev/null || die \
    "无法写入外置盘。如果系统弹窗问“终端”能否访问可移除宗卷，请点「好」后重试。" \
    "Cannot write to the drive. If macOS asks whether Terminal may access removable volumes, click OK and retry."
  LOG="$STATE_DIR/log-$TS.txt"
  exec > >(tee -a "$LOG") 2>&1
  say "日志：$LOG" "Log: $LOG"
  [ -f "$STATE_DIR/volume" ] || printf '%s\n' "$EXT" > "$STATE_DIR/volume"
  trap 'printf "\n"; warn "已中断。再次运行时会自动收拾。" "Interrupted. Running it again will tidy up."; exit 130' INT TERM
}

# ---------------------------------------------------------------------
#  搬迁核心：复制 → 核对 → 原件挪进备份文件夹 →（link）原位置建链接
#  Core: copy → verify → stash original → (link) symlink at the old path
# ---------------------------------------------------------------------
record() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >> "$MANIFEST"; }
# 进行中标记：阶段 模式 源 目标 原件备份位置 / in-progress marker: stage mode src dst stash
mark()   { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "${5:-}" > "$STATE_DIR/inprogress"; }
unmark() { rm -f "$STATE_DIR/inprogress"; }

stash() {   # 同一块盘内改名，瞬间完成，不删除 / instant rename on the same disk, nothing deleted
  local p="$1" name
  mkdir -p "$BACKUP_DIR" || return 1
  name="$(printf '%s' "${p#"$HOME"/}" | tr '/' '_')"
  STASHED="$BACKUP_DIR/$name"
  mv "$p" "$STASHED" 2>/dev/null || sudo mv "$p" "$STASHED"
}

discard_copy() {   # 只删外置盘上这次复制出来的副本 / only ever removes our own copy on the drive
  case "$1" in "$EXT"/?*) rm -rf "$1" 2>/dev/null || sudo rm -rf "$1" ;; esac
}

relocate() {   # relocate SRC DST [link|move]
  local src="$1" dst="$2" mode="${3:-link}" n1 n2 b1 b2 pre post stamp
  if [ -L "$src" ]; then ok "已经是链接，跳过：$(short "$src")" "Already a link, skipped: $(short "$src")"; return 0; fi
  if [ ! -e "$src" ]; then
    if mkdir -p "$dst" "$(dirname "$src")" && ln -s "$dst" "$src"; then
      record "$mode" "$src" "$dst" new
      ok "已建好链接：$(short "$src") → $dst" "Linked: $(short "$src") → $dst"; return 0
    fi
    err "创建失败：$(short "$src")" "Could not create: $(short "$src")"; return 1
  fi
  if [ -e "$dst" ] && [ -n "$(ls -A "$dst" 2>/dev/null)" ]; then
    err "外置盘上已有同名且非空的文件夹，为安全跳过：$dst" "A non-empty folder already exists on the drive, skipped for safety: $dst"
    return 1
  fi
  say "复制中（$(human "$(kb_of "$src")")），请稍候：$(short "$src")" "Copying ($(human "$(kb_of "$src")")), please wait: $(short "$src")"
  mkdir -p "$(dirname "$dst")" || return 1
  mark copying "$mode" "$src" "$dst"
  stamp="$STATE_DIR/copy-started"; : > "$stamp"
  pre="$(newer_n "$src" "$stamp")"
  ditto "$src" "$dst" || warn "复制时有个别报错，继续核对…" "Some copy errors were reported, verifying…"
  say "核对中…" "Verifying…"
  post="$(newer_n "$src" "$stamp")"; rm -f "$stamp"
  n1="$(count_entries "$src")"; n2="$(count_entries "$dst")"
  b1="$(bytes_of "$src")"; b2="$(bytes_of "$dst")"
  if [ "$pre" != "$post" ] || [ "$n1" != "$n2" ] || [ "$b1" != "$b2" ]; then
    if [ "$pre" != "$post" ]; then
      err "复制期间有文件被改动，可能有程序正在使用这个文件夹：$(short "$src")" \
          "Files changed during the copy; something may be using this folder: $(short "$src")"
    else
      err "核对不一致（$n1 / $n2 项，$b1 / $b2 字节）：$(short "$src")" \
          "Verification failed ($n1 / $n2 items, $b1 / $b2 bytes): $(short "$src")"
    fi
    discard_copy "$dst"; unmark
    say "原件没动，外置盘上的不完整副本已删除。关掉相关程序后可以重跑。" \
        "The original is untouched and the incomplete copy was removed. Close related apps and run again."
    return 1
  fi
  ok "核对一致（$n1 项，$(human $((b1 / 1024)))）" "Verified ($n1 items, $(human $((b1 / 1024))))"
  if ! stash "$src"; then
    err "原件挪不走，已删除外置盘上的副本：$(short "$src")" "Could not stash the original; removed the copy: $(short "$src")"
    discard_copy "$dst"; unmark; return 1
  fi
  mark stashed "$mode" "$src" "$dst" "$STASHED"
  if [ "$mode" = link ] && ! ln -s "$dst" "$src"; then
    mv "$STASHED" "$src" 2>/dev/null || sudo mv "$STASHED" "$src"
    discard_copy "$dst"; unmark
    err "建立链接失败，已把原件放回原处：$(short "$src")" "Could not create the link; the original was put back: $(short "$src")"
    return 1
  fi
  record "$mode" "$src" "$dst" moved
  unmark
  ok "完成：$(short "$src") → $dst" "Done: $(short "$src") → $dst"
}

recover() {   # 收拾上次被中断的那一步 / finish or roll back an interrupted step
  local f="$STATE_DIR/inprogress" stage mode src dst stashed
  [ -f "$f" ] || return 0
  IFS=$'\t' read -r stage mode src dst stashed < "$f"
  step "上次运行被中断，先收拾一下" "The last run was interrupted; tidying up first"
  if [ "$stage" = copying ]; then
    if [ -e "$src" ] && [ ! -L "$src" ] && [ -e "$dst" ]; then
      discard_copy "$dst"
      ok "原件还在原处，已删除没复制完的副本：$dst" "The original is still in place; removed the unfinished copy: $dst"
    fi
  elif [ -L "$src" ]; then
    record "$mode" "$src" "$dst" moved; ok "已补上记录：$(short "$src")" "Record restored: $(short "$src")"
  elif [ ! -e "$src" ] && [ -d "$dst" ]; then
    [ "$mode" = link ] && ln -s "$dst" "$src"
    record "$mode" "$src" "$dst" moved; ok "已补完：$(short "$src") → $dst" "Completed: $(short "$src") → $dst"
  elif [ ! -e "$src" ] && [ -n "$stashed" ] && [ -e "$stashed" ]; then
    mv "$stashed" "$src" 2>/dev/null || sudo mv "$stashed" "$src"
    ok "已把原件放回原处：$(short "$src")" "Put the original back: $(short "$src")"
  fi
  unmark
}

# ---------------------------------------------------------------------
#  ~/.zshrc 环境变量：外置盘挂载时才生效 / exported only while the drive is mounted
# ---------------------------------------------------------------------
ENV_LINES=()
env_add() {
  local kv
  for kv in "${ENV_LINES[@]}"; do [ "${kv%%=*}" = "$1" ] && return 0; done
  ENV_LINES+=("$1=$2")
}

strip_block() {
  [ -f "$1" ] || return 0
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" '$0==b{skip=1;next} $0==e{skip=0;next} !skip' "$1"
}

write_zshrc_block() {
  [ ${#ENV_LINES[@]} -gt 0 ] || return 0
  local tmp kv
  tmp="$(mktemp)" || return 1
  [ -f "$ZSHRC" ] && cp "$ZSHRC" "$ZSHRC.bak-$TS"
  strip_block "$ZSHRC" > "$tmp"
  {
    printf '%s\n' "$MARK_BEGIN"
    printf '# mac-storage-setup: cache paths on the external drive (removed by --undo)\n'
    printf 'if [ -d %s ]; then\n' "$(sq "$STATE_DIR")"
    for kv in "${ENV_LINES[@]}"; do printf '  export %s=%s\n' "${kv%%=*}" "$(sq "${kv#*=}")"; done
    printf 'else\n  echo %s >&2\nfi\n' \
      "$(sq "$(msg "⚠️ 外置盘「${VOL_NAME}」没挂载，模型和缓存暂时不可用" "⚠️ Drive \"$VOL_NAME\" is not mounted; models and caches are unavailable")")"
    printf '%s\n' "$MARK_END"
  } >> "$tmp"
  cat "$tmp" > "$ZSHRC" && rm -f "$tmp"
  ok "环境变量已写入 $(short "$ZSHRC")（备份 $(short "$ZSHRC").bak-${TS}）" \
     "Environment variables added to $(short "$ZSHRC") (backup: $(short "$ZSHRC").bak-$TS)"
}

# ---------------------------------------------------------------------
#  候选项 / Candidates
# ---------------------------------------------------------------------
C_KIND=(); C_SRC=(); C_DST=(); C_ENV=(); C_KB=(); C_ON=(); C_DESC=()
add_cand() {   # add_cand KIND SRC DST ENV KB ON DESC
  C_KIND+=("$1"); C_SRC+=("$2"); C_DST+=("$3"); C_ENV+=("$4"); C_KB+=("${5:-0}"); C_ON+=("$6"); C_DESC+=("$7")
}
known() { local x; for x in "${C_SRC[@]}" "${C_DST[@]}"; do [ "$x" = "$1" ] && return 0; done; return 1; }
unique_dst() { local d="$1" n=2; while [ -e "$d" ] || known "$d"; do d="$1-$n"; n=$((n+1)); done; printf '%s' "$d"; }

is_cloud() {   # 云同步文件夹或其中的子文件夹 / a cloud-synced folder or a folder inside one
  local p="$1" lc
  while [ -n "$p" ] && [ "$p" != "$HOME" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
    lc="$(basename "$p" | tr '[:upper:]' '[:lower:]')"
    case "$lc" in
      dropbox*|onedrive*|"google drive"*|"my drive"|box|"box sync"|"creative cloud files"*|"pcloud drive"|nextcloud*|owncloud*|\
      seafile*|"nutstore files"|坚果云*|"icloud drive"*|mega|megasync*|yandex.disk*|"synology drive"*|resilio*|sync) return 0 ;;
    esac
    if [ -e "$p/.dropbox" ] || [ -e "$p/.dropbox.cache" ] || [ -d "$p/.sync" ] || [ -e "$p/.stfolder" ] \
       || [ -e "$p/.SynologyWorkingDirectory" ]; then return 0; fi
    if ls "$p"/.sync_*.db "$p"/._sync_*.db >/dev/null 2>&1; then return 0; fi
    p="$(dirname "$p")"
  done
  return 1
}

folder_ok() {   # 主目录下的普通文件夹才能搬 / only plain folders inside the home folder
  local p="$1" b
  case "$p" in "$HOME"/*) ;; *) warn "只支持主目录（${HOME}）下的文件夹：$p" "Only folders inside $HOME are supported: $p"; return 1 ;; esac
  [ -d "$p" ] && [ ! -L "$p" ] || { warn "不是文件夹，或已经搬过：$p" "Not a folder or already moved: $p"; return 1; }
  case "$p" in "$HOME/Library"|"$HOME/Library/"*|"$HOME/Applications"*|"$HOME/$BACKUP_PREFIX"*|"$EXT"*)
    warn "这个位置不能搬：$(short "$p")" "This location cannot be moved: $(short "$p")"; return 1 ;;
  esac
  if is_cloud "$p"; then
    warn "这是云同步文件夹（或在其中），换成链接会破坏同步，不能搬：$(short "$p")" \
         "This is a cloud-sync folder (or inside one); a link would break syncing, so it can't be moved: $(short "$p")"
    return 1
  fi
  b="$(basename "$p")"
  case "$p" in
    "$HOME/Pictures"|*.photoslibrary|*.photoslibrary/*)
      warn "照片图库请用“照片”App 自己的方法搬（见结尾说明），不要用链接。" \
           "Move the Photos library with the Photos app itself (see the end), not with a link."; return 1 ;;
    "$HOME/Documents"|"$HOME/Desktop"|"$HOME/Documents/"*|"$HOME/Desktop/"*)
      warn "「${b}」在“文稿/桌面”里：如果开了 iCloud 同步，搬走后 iCloud 里那份会被删除。" \
           "\"$b\" is inside Documents/Desktop: with iCloud sync on, moving it deletes the iCloud copy."
      ask "  确定要搬？" "  Move it anyway?" n || return 1 ;;
  esac
  return 0
}

scan_home() {
  step "扫描主目录里的大文件夹" "Scanning big folders in your home folder"
  say "系统可能弹窗询问“终端”能否访问「下载」「影片」等文件夹，点「好」即可。" \
      "macOS may ask whether Terminal can access Downloads, Movies, etc. Click OK."
  local p b kb on
  for p in "$HOME"/*; do
    [ -d "$p" ] && [ ! -L "$p" ] || continue
    b="$(basename "$p")"
    case "$b" in Library|Applications|Public|Desktop|Documents|Pictures|"$BACKUP_PREFIX"*) continue ;; esac
    if is_cloud "$p"; then
      say "  跳过云同步文件夹 ~/${b}（换成链接会破坏同步）" "  Skipping cloud-sync folder ~/$b (a link would break syncing)"; continue
    fi
    kb="$(kb_of "$p")"
    [ "$kb" -ge "$MIN_FOLDER_KB" ] || continue
    case "$b" in Downloads|Movies|Music) on=0 ;; *) on=1 ;; esac
    add_cand link "$p" "$(unique_dst "$EXT/Home/$b")" "" "$kb" "$on" "$(msg "文件夹" "Folder") ~/$b"
  done
}

add_custom() {
  local p kb
  while :; do
    printf '%s' "$(msg "还有别的文件夹要搬吗？把它拖进这个窗口再按回车（直接回车跳过）：" \
                       "Any other folder to move? Drag it into this window and press Return (Return to skip): ")"
    read -r p <"$TTY" || p=""
    p="$(printf '%s' "$p" | sed -e 's/[[:space:]]*$//' -e "s/^['\"]//" -e "s/['\"]\$//" -e 's/\\\(.\)/\1/g')"
    [ -z "$p" ] && break
    case "$p" in "~/"*) p="$HOME/${p#\~/}" ;; esac
    p="${p%/}"
    known "$p" && continue
    folder_ok "$p" || continue
    kb="$(kb_of "$p")"
    add_cand link "$p" "$(unique_dst "$EXT/Home/$(basename "$p")")" "" "$kb" 1 "$(msg "文件夹" "Folder") $(short "$p")"
  done
}

cache() {   # cache SRC 外置子目录 ENV 预建(y/n) 中文 English
  local src="$1" dst="$EXT/$2" envv="$3" pre="$4" kb=0
  if [ -L "$src" ]; then [ -n "$envv" ] && env_add "$envv" "$(readlink "$src")"; return 0; fi
  if [ -d "$src" ]; then
    kb="$(kb_of "$src")"
    [ "$pre" = y ] || [ "$kb" -ge "$MIN_CACHE_KB" ] || return 0
  elif [ "$pre" != y ]; then
    return 0
  fi
  add_cand link "$src" "$dst" "$envv" "$kb" 1 "$(msg "$5" "$6")"
}

has() { command -v "$1" >/dev/null 2>&1; }
yn() { if "$@"; then printf y; else printf n; fi; }

scan_caches() {
  step "扫描 AI 模型和开发缓存" "Scanning AI models and developer caches"
  local L="$HOME/Library"
  cache "$HOME/.cache/huggingface" AI/huggingface HF_HOME "$(yn has hf)" "Hugging Face 模型和数据集" "Hugging Face models & datasets"
  cache "$HOME/.ollama/models" AI/ollama-models OLLAMA_MODELS "$(yn [ -d "$APPS/Ollama.app" ])" "Ollama 模型" "Ollama models"
  cache "$HOME/.lmstudio/models" AI/lmstudio-models "" "$(yn [ -d "$APPS/LM Studio.app" ])" "LM Studio 模型" "LM Studio models"
  cache "$HOME/.cache/lm-studio/models" AI/lmstudio-models-legacy "" n "LM Studio 模型（旧版）" "LM Studio models (legacy)"
  cache "$HOME/.cache/torch" AI/torch TORCH_HOME n "PyTorch 缓存" "PyTorch cache"
  cache "$HOME/.cache/whisper" AI/whisper "" n "Whisper 模型" "Whisper models"
  cache "$HOME/.cache/uv" Caches/uv UV_CACHE_DIR "$(yn has uv)" "uv 缓存（和项目同盘装包更快）" "uv cache (faster installs on the same drive)"
  cache "$L/Caches/pip" Caches/pip PIP_CACHE_DIR n "pip 缓存" "pip cache"
  cache "$HOME/.npm" Caches/npm npm_config_cache n "npm 缓存" "npm cache"
  cache "$L/Caches/Yarn" Caches/yarn YARN_CACHE_FOLDER n "Yarn 缓存" "Yarn cache"
  cache "$HOME/.bun/install/cache" Caches/bun BUN_INSTALL_CACHE_DIR n "Bun 缓存" "Bun cache"
  cache "$L/Caches/ms-playwright" Caches/ms-playwright PLAYWRIGHT_BROWSERS_PATH n "Playwright 浏览器" "Playwright browsers"
  cache "$HOME/.gradle/caches" Caches/gradle "" n "Gradle 缓存" "Gradle cache"
  cache "$HOME/.m2/repository" Caches/maven "" n "Maven 仓库" "Maven repository"
  cache "$HOME/.cargo/registry" Caches/cargo-registry "" n "Cargo 依赖缓存" "Cargo registry"
  cache "$HOME/go/pkg/mod" Caches/go-mod "" n "Go 模块缓存" "Go module cache"
  cache "$L/Android/sdk" Android/sdk "" n "Android SDK" "Android SDK"
  local mb="$L/Application Support/MobileSync/Backup"
  if [ -d "$mb" ]; then
    if ls "$mb" >/dev/null 2>&1; then
      cache "$mb" Backups/iPhone "" n "iPhone / iPad 备份" "iPhone / iPad backups"
    else
      warn "看不到 iPhone 备份：给“终端”打开完全磁盘访问权限后重跑，才能搬它。" \
           "Cannot read iPhone backups: give Terminal Full Disk Access and run again to move them."
    fi
  fi
}

scan_xcode() {
  local x="$HOME/Library/Developer/Xcode" kb
  [ -d "$x" ] || return 0
  if [ ! -L "$x/Archives" ]; then
    kb=0; [ -d "$x/Archives" ] && kb="$(kb_of "$x/Archives")"
    add_cand link "$x/Archives" "$EXT/Xcode/Archives" "" "$kb" 1 "$(msg "Xcode 归档 Archives" "Xcode Archives")"
  fi
  if [ -d "$x/DerivedData" ]; then
    kb="$(kb_of "$x/DerivedData")"
    [ "$kb" -ge "$MIN_CACHE_KB" ] && add_cand clean "$x/DerivedData" "" "" "$kb" 1 \
      "$(msg "清空 Xcode 编译缓存 DerivedData（会自动重建）" "Clear Xcode DerivedData (rebuilt automatically)")"
  fi
  if [ -d "$x/iOS DeviceSupport" ]; then
    kb="$(kb_of "$x/iOS DeviceSupport")"
    [ "$kb" -ge "$MIN_CACHE_KB" ] && add_cand clean "$x/iOS DeviceSupport" "" "" "$kb" 0 \
      "$(msg "清空 iOS DeviceSupport（连 iPhone 调试时会重新生成）" "Clear iOS DeviceSupport (regenerated on next device debug)")"
  fi
  [ -d "$APPS/Xcode.app" ] && has xcrun && add_cand xcode-sims "" "" "" 0 1 \
    "$(msg "删除已失效的模拟器设备" "Delete unavailable simulator devices")"
}

scan_unity() {
  [ -d "$APPS/Unity Hub.app" ] || return 0
  local def="$APPS/Unity/Hub/Editor" cur newp="$EXT/Unity/Hub/Editor" js base d
  cur="$def"
  if [ -f "$UNITY_JSON" ]; then js="$(tr -d '"\r\n' < "$UNITY_JSON")"; [ -n "$js" ] && cur="$js"; fi
  [ "$cur" = "$newp" ] && return 0
  add_cand unity-path "$cur" "$newp" "" 0 1 "$(msg "Unity Hub 以后新装的编辑器放外置盘" "Unity Hub: install new editors on the drive")"
  for base in "$def" "$cur"; do
    for d in "$base"/*; do
      [ -d "$d/Unity.app" ] && [ ! -L "$d" ] || continue
      known "$d" && continue
      add_cand move "$d" "$newp/$(basename "$d")" "" "$(kb_of "$d")" 1 "$(msg "Unity 编辑器" "Unity Editor") $(basename "$d")"
    done
  done
}

set_unity_path() {
  local old="$1" newp="$2" bak="$STATE_DIR/unityhub-secondaryInstallPath.json.bak"
  mkdir -p "$newp" "$(dirname "$UNITY_JSON")" || return 1
  if [ ! -e "$bak" ] && [ ! -e "$bak.none" ]; then
    if [ -f "$UNITY_JSON" ]; then cp "$UNITY_JSON" "$bak"; else : > "$bak.none"; fi
  fi
  printf '"%s"' "$newp" > "$UNITY_JSON" && ok "Unity Hub 安装位置：${newp}（原来：${old}）" "Unity Hub install location: $newp (was: $old)"
}

scan_system() {
  local ds am
  ds="$(pmset -g 2>/dev/null | awk '$1=="disksleep"{print $2; exit}')"
  [ "$ds" = 0 ] || add_cand sys-disksleep "" "" "" 0 1 \
    "$(msg "关闭硬盘睡眠，防止外置盘睡眠后掉线（要开机密码）" "Turn off disk sleep so the drive doesn't drop after sleep (admin password)")"
  am="$(defaults read /Library/Preferences/SystemConfiguration/autodiskmount AutomountDisksWithoutUserLogin 2>/dev/null)"
  [ "$am" = 1 ] || add_cand sys-automount "" "" "" 0 1 \
    "$(msg "开机就挂载外置盘，不等登录（要开机密码）" "Mount the drive at boot, before login (admin password)")"
}

# ---------------------------------------------------------------------
#  勾选清单 / Checklist
# ---------------------------------------------------------------------
print_list() {
  local i=0 n=${#C_KIND[@]} box sz
  while [ $i -lt "$n" ]; do
    if [ "${C_ON[$i]}" = 1 ]; then box="[x]"; else box="[ ]"; fi
    sz=""; [ "${C_KB[$i]}" -gt 0 ] && sz="  $(human "${C_KB[$i]}")"
    printf '  %s %2d. %s%s\n' "$box" "$((i+1))" "${C_DESC[$i]}" "$sz"
    i=$((i+1))
  done
}

choose() {
  local n=${#C_KIND[@]} a x i
  [ "$n" -gt 0 ] || { ok "没有需要处理的内容，都已经设置好了。" "Nothing to do; everything is already set up."; pause_exit 0; }
  while :; do
    step "可以处理的内容（[x] = 推荐）" "What can be done ([x] = recommended)"
    print_list
    printf '%s' "$(msg "输入编号切换勾选（如 2 5），a 全选，n 全不选，直接回车继续：" \
                       "Type numbers to toggle (e.g. 2 5), a = all, n = none, Return to continue: ")"
    read -r a <"$TTY" || a=""
    [ -z "$a" ] && break
    for x in $a; do
      case "$x" in
        a|A) i=0; while [ $i -lt "$n" ]; do C_ON[i]=1; i=$((i+1)); done ;;
        n|N) i=0; while [ $i -lt "$n" ]; do C_ON[i]=0; i=$((i+1)); done ;;
        *[!0-9]*|'') ;;
        *) if [ "$x" -ge 1 ] && [ "$x" -le "$n" ]; then i=$((x-1)); C_ON[i]=$((1 - C_ON[i])); fi ;;
      esac
    done
  done
}

summarize() {
  local i=0 n=${#C_KIND[@]} total=0 cnt=0 free
  while [ $i -lt "$n" ]; do
    if [ "${C_ON[$i]}" = 1 ]; then
      cnt=$((cnt+1))
      case "${C_KIND[$i]}" in link|move) total=$((total + ${C_KB[$i]})) ;; esac
    fi
    i=$((i+1))
  done
  [ "$cnt" -gt 0 ] || { say "什么都没选，退出。" "Nothing selected, exiting."; pause_exit 0; }
  free="$(free_kb "$EXT")"
  say ""
  say "已选 $cnt 项；要复制到外置盘约 $(human "$total")，外置盘剩余 $(human "$free")。" \
      "$cnt item(s) selected; about $(human "$total") will be copied; $(human "$free") free on the drive."
  say "原件会先挪进 ~/$BACKUP_PREFIX-${TS}，不会删除。" "Originals are moved to ~/$BACKUP_PREFIX-$TS, not deleted."
  [ "$total" -lt $((free * 95 / 100)) ] || die "外置盘空间不够，请少选几项。" "Not enough space on the drive; select fewer items."
}

# ---------------------------------------------------------------------
#  执行 / Run
# ---------------------------------------------------------------------
preflight() {
  [ "${MSS_SKIP_APP_CHECK:-0}" = 1 ] && return 0
  local pat='/(Xcode|Unity|Unity Hub|Ollama|LM Studio|Visual Studio Code|Cursor|Docker|Blender|Steam|PyCharm[^/]*|IntelliJ IDEA[^/]*|Android Studio)\.app/|/ollama$'
  local running a
  while :; do
    running="$(ps -axo comm= 2>/dev/null | grep -E "$pat" | sed -E 's#.*/([^/]+)\.app/.*#\1#; s#.*/ollama$#ollama#' | sort -u | tr '\n' ' ')"
    [ -z "$running" ] && break
    warn "这些 App 还开着，搬它们的文件会出问题：$running" "These apps are still running and may break the move: $running"
    printf '%s' "$(msg "请保存工作并退出它们，然后按回车（输入 s 跳过检查）：" "Save your work, quit them, then press Return (s to skip): ")"
    read -r a <"$TTY" || a=""; [ "$a" = s ] && break
  done
  say "也请关掉在这些文件夹里运行的终端程序（开发服务器、AI 编程助手等）。" \
      "Also stop terminal programs running inside these folders (dev servers, coding agents, etc.)."
}

need_sudo() {
  local i=0 n=${#C_KIND[@]}
  while [ $i -lt "$n" ]; do
    if [ "${C_ON[$i]}" = 1 ]; then
      case "${C_KIND[$i]}" in sys-*|move)
        say "需要输入一次开机密码（输入时不显示，输完按回车）：" "Enter your Mac password once (it won't be shown):"
        if sudo -v; then
          ( while kill -0 "$$" 2>/dev/null; do sudo -n true; sleep 50; done ) >/dev/null 2>&1 &
        else
          warn "没拿到管理员权限，需要它的几项会失败。" "No admin rights; items that need them will fail."
        fi
        return 0 ;;
      esac
    fi
    i=$((i+1))
  done
}

run_all() {
  local i=0 n=${#C_KIND[@]} k s d e cnt=0 done_n=0
  while [ $i -lt "$n" ]; do [ "${C_ON[$i]}" = 1 ] && cnt=$((cnt+1)); i=$((i+1)); done
  i=0
  while [ $i -lt "$n" ]; do
    if [ "${C_ON[$i]}" = 1 ]; then
      k="${C_KIND[$i]}"; s="${C_SRC[$i]}"; d="${C_DST[$i]}"; e="${C_ENV[$i]}"; done_n=$((done_n+1))
      step "($done_n/$cnt) ${C_DESC[$i]}"
      case "$k" in
        link)  if relocate "$s" "$d" link; then [ -z "$e" ] || env_add "$e" "$d"; else FAILS=$((FAILS+1)); fi ;;
        move)  relocate "$s" "$d" move || FAILS=$((FAILS+1)) ;;
        clean) if rm -rf "$s" && mkdir -p "$s"; then ok "已清空" "Cleared"; else FAILS=$((FAILS+1)); fi ;;
        unity-path) set_unity_path "$s" "$d" || FAILS=$((FAILS+1)) ;;
        xcode-sims) if xcrun simctl delete unavailable; then ok "已清理" "Done"; else warn "跳过" "Skipped"; fi ;;
        sys-disksleep) if sudo pmset -a disksleep 0; then ok "已关闭硬盘睡眠" "Disk sleep off"; else FAILS=$((FAILS+1)); fi ;;
        sys-automount)
          if sudo defaults write /Library/Preferences/SystemConfiguration/autodiskmount AutomountDisksWithoutUserLogin -bool true
          then ok "已开启开机挂载" "Mount at boot enabled"; else FAILS=$((FAILS+1)); fi ;;
      esac
    fi
    i=$((i+1))
  done
  write_zshrc_block
}

finish() {
  local n=1 v
  step "完成" "Finished"
  if [ "$FAILS" -gt 0 ]; then
    warn "有 $FAILS 项没成功（原件没动），详情见日志：$LOG" "$FAILS item(s) failed (originals untouched). See the log: $LOG"
  else
    ok "全部完成" "All done"
  fi
  if [ -d "$BACKUP_DIR" ]; then
    say ""
    say "${C_B}原件暂存在 $(short "$BACKUP_DIR")。${C_0}" "${C_B}Originals are stashed in $(short "$BACKUP_DIR").${C_0}"
    say "正常用几天、确认都没问题后，运行这条命令删除它们，内置盘空间才会真正腾出来：" \
        "After a few days, once everything works, run this to delete them and actually free the space:"
    say "  bash $(sq "$SCRIPT_PATH") --cleanup"
  fi
  say ""
  say "${C_B}下面几项只能在 App 里手动设置：${C_0}" "${C_B}A few settings can only be changed by hand:${C_0}"
  say "  $n. 照片：退出“照片”→ 把「图片」里的图库拖到「${VOL_NAME}」→ 按住 Option 打开“照片”选它 → 设置 → 通用 →「用作系统照片图库」" \
      "  $n. Photos: quit Photos → drag the library from Pictures to \"$VOL_NAME\" → hold Option while opening Photos and pick it → Settings → General → Use as System Photo Library"; n=$((n+1))
  v="$(sw_vers -productVersion 2>/dev/null)"
  case "$v" in 15.0|15.0.*) ;; 1[5-9].*|2[0-9]*)
    say "  $n. App Store → 设置：打开「将大型 App 下载并安装到单独的磁盘」，选「${VOL_NAME}」" \
        "  $n. App Store → Settings: turn on installing large apps to a separate disk and pick \"$VOL_NAME\""; n=$((n+1)) ;;
  esac
  if ls -d "$APPS"/Adobe\ Photoshop* >/dev/null 2>&1; then
    say "  $n. Photoshop → 设置 → 暂存盘：勾选「${VOL_NAME}」，取消启动盘" \
        "  $n. Photoshop → Settings → Scratch Disks: tick \"$VOL_NAME\", untick the startup disk"; n=$((n+1))
  fi
  if [ -d "$APPS/Docker.app" ]; then
    say "  $n. Docker Desktop → Settings → Resources → Advanced → Disk image location 改到「${VOL_NAME}」" \
        "  $n. Docker Desktop → Settings → Resources → Advanced → Disk image location → \"$VOL_NAME\""; n=$((n+1))
  fi
  if [ -d "$APPS/Xcode.app" ]; then
    say "  $n. Xcode → 设置 → Components：删掉用不到的模拟器版本（最占空间）" \
        "  $n. Xcode → Settings → Components: delete simulator runtimes you don't use (the biggest part)"; n=$((n+1))
  fi
  if [ -d "$APPS/WeChat.app" ]; then
    say "  $n. 微信聊天记录：用开源工具 AppPorts 迁移（微信在沙盒里，链接对它无效）" \
        "  $n. WeChat data: move it with the open-source AppPorts (WeChat is sandboxed, links don't work)"; n=$((n+1))
  fi
  say "  $n. 系统设置 → 通用 → 时间机器 → 选项：把「${VOL_NAME}」从排除列表删掉，外置盘才会被备份" \
      "  $n. System Settings → General → Time Machine → Options: remove \"$VOL_NAME\" from the exclusions so it gets backed up"
  say ""
  say "重新打开终端让环境变量生效。外置盘别改名，也别在使用中拔掉。" \
      "Open a new Terminal window to load the new variables. Don't rename the drive or unplug it while in use."
  say "查看状态：bash $(sq "$SCRIPT_PATH") --status" "Check status: bash $(sq "$SCRIPT_PATH") --status"
  say "全部撤销：bash $(sq "$SCRIPT_PATH") --undo" "Undo everything: bash $(sq "$SCRIPT_PATH") --undo"
}

# ---------------------------------------------------------------------
#  --undo：把数据复制回原位置（外置盘上的副本保留）
#  copy everything back to its original place (the copies on the drive stay)
# ---------------------------------------------------------------------
do_undo() {
  [ -s "$MANIFEST" ] || die "外置盘上没有迁移记录，不需要撤销。" "No migration record on this drive; nothing to undo."
  step "撤销：把数据复制回内置盘" "Undo: copy data back to the internal disk"
  local tmp t2 mode src dst _how kb bad=0
  tmp="$(mktemp)"; rev_lines "$MANIFEST" > "$tmp"
  while IFS=$'\t' read -r mode src dst _how; do [ -n "$src" ] && say "  $(short "$src") ← $dst"; done < "$tmp"
  say "外置盘上的副本会保留，确认没问题后再自己删。" "The copies on the drive are kept; delete them yourself once all is well."
  ask "开始撤销？" "Start undo?" n || pause_exit 0
  preflight
  while IFS=$'\t' read -r mode src dst _how; do
    [ -n "$src" ] || continue
    step "$(short "$src")"
    if [ -e "$src" ] && [ ! -L "$src" ]; then ok "原位置已有内容，跳过" "Something is already there, skipped"; continue; fi
    [ -d "$dst" ] || { warn "外置盘上找不到 ${dst}，跳过" "$dst not found on the drive, skipped"; bad=1; continue; }
    kb="$(kb_of "$dst")"
    if [ "$kb" -ge $(( $(free_kb "$HOME") * 95 / 100 )) ]; then
      err "内置盘空间不够（需要 $(human "$kb")），跳过" "Not enough internal space (needs $(human "$kb")), skipped"; bad=1; continue
    fi
    [ -L "$src" ] && rm -f "$src"
    mkdir -p "$(dirname "$src")" 2>/dev/null || sudo mkdir -p "$(dirname "$src")"
    ditto "$dst" "$src" 2>/dev/null || sudo ditto "$dst" "$src"
    if [ "$(count_entries "$dst")" = "$(count_entries "$src")" ]; then
      ok "已复制回去" "Copied back"
    else
      err "核对不一致，恢复成链接，数据仍在外置盘" "Verification failed; restored the link, data stays on the drive"; bad=1
      rm -rf "$src" 2>/dev/null || sudo rm -rf "$src"
      [ "$mode" = link ] && ln -s "$dst" "$src"
    fi
  done < "$tmp"
  rm -f "$tmp"
  if [ -f "$ZSHRC" ]; then
    cp "$ZSHRC" "$ZSHRC.bak-$TS"; t2="$(mktemp)"
    strip_block "$ZSHRC" > "$t2" && cat "$t2" > "$ZSHRC"; rm -f "$t2"
    ok "已从 $(short "$ZSHRC") 删除相关环境变量" "Removed the variables from $(short "$ZSHRC")"
  fi
  if [ -f "$STATE_DIR/unityhub-secondaryInstallPath.json.bak" ]; then
    cp "$STATE_DIR/unityhub-secondaryInstallPath.json.bak" "$UNITY_JSON" && ok "已恢复 Unity Hub 安装位置" "Unity Hub location restored"
  elif [ -f "$STATE_DIR/unityhub-secondaryInstallPath.json.bak.none" ]; then
    rm -f "$UNITY_JSON" && ok "已恢复 Unity Hub 默认安装位置" "Unity Hub default location restored"
  fi
  if [ "$bad" = 0 ]; then
    mv "$MANIFEST" "$MANIFEST.undone-$TS"
    ok "撤销完成。" "Undo complete."
  else
    warn "有几项没撤销成功，解决后可以再运行一次 --undo。" "Some items were not undone; fix them and run --undo again."
  fi
  say "硬盘睡眠和开机挂载设置保持不变，对内置盘没有影响。" "Disk sleep and mount-at-boot settings were left as they are; they don't affect the internal disk."
}

# ---------------------------------------------------------------------
#  --cleanup：删除原件备份，真正腾出空间 / delete stashed originals to free space
# ---------------------------------------------------------------------
do_cleanup() {
  local b found=0 drive=0
  step "删除迁移前的原件备份" "Delete stashed originals"
  if [ -n "${MSS_VOLUME:-}" ]; then [ -d "$MSS_VOLUME/$STATE_NAME" ] && drive=1
  elif ls -d "$VOLUMES_ROOT"/*/"$STATE_NAME" >/dev/null 2>&1; then drive=1; fi
  [ "$drive" = 1 ] || die \
    "外置盘没接上。先接好外置盘、确认文件都正常，再删备份。" "The external drive is not connected. Connect it and check your files before deleting the backups."
  for b in "$HOME/$BACKUP_PREFIX"-*; do
    [ -d "$b" ] || continue
    found=1; say "  $(short "$b")  $(human "$(kb_of "$b")")"
  done
  [ "$found" = 1 ] || { ok "没有需要删除的备份。" "No backups to delete."; return 0; }
  warn "删除后无法恢复。请先确认外置盘上的文件都能正常使用。" "This cannot be undone. Make sure everything on the drive works first."
  ask "确认永久删除以上备份？" "Permanently delete these backups?" n || return 0
  for b in "$HOME/$BACKUP_PREFIX"-*; do
    [ -d "$b" ] || continue
    rm -rf "$b" 2>/dev/null || sudo rm -rf "$b"
    if [ -e "$b" ]; then err "没删干净：$b" "Not fully deleted: $b"; else ok "已删除：$(short "$b")" "Deleted: $(short "$b")"; fi
  done
}

# ---------------------------------------------------------------------
#  --status / --relink
# ---------------------------------------------------------------------
moved_drive() { [ -f "$STATE_DIR/volume" ] && [ "$(cat "$STATE_DIR/volume")" != "$EXT" ]; }

replace_in_block() {   # replace_in_block FILE OLD1 NEW1 [OLD2 NEW2 [OLD3 NEW3]]：只改标记块里的文字
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" -v o1="$2" -v n1="$3" -v o2="${4:-}" -v n2="${5:-}" -v o3="${6:-}" -v n3="${7:-}" '
    function rep(s, o, n,   i, r) { if (o == "") return s; r = ""
      while ((i = index(s, o)) > 0) { r = r substr(s, 1, i - 1) n; s = substr(s, i + length(o)) }
      return r s }
    $0 == b { inb = 1 }
    inb { print rep(rep(rep($0, o1, n1), o2, n2), o3, n3); if ($0 == e) inb = 0; next }
    { print }' "$1"
}

do_status() {
  local mode src dst _h okn=0 badn=0 seen="|" old b
  step "迁移状态：$VOL_NAME" "Status: $VOL_NAME"
  [ -s "$MANIFEST" ] || { say "这块外置盘上没有迁移记录。" "No migrations are recorded on this drive."; return 0; }
  old="$(cat "$STATE_DIR/volume" 2>/dev/null)"
  if [ -n "$old" ] && [ "$old" != "$EXT" ]; then
    warn "外置盘的位置变了（原来是 ${old}），运行 --relink 可以修复。" "The drive's path changed (it was $old); run --relink to fix it."
  fi
  while IFS=$'\t' read -r mode src dst _h; do
    [ -n "$src" ] || continue
    case "$seen" in *"|$src|"*) continue ;; esac
    seen="$seen$src|"
    if [ "$mode" = link ]; then
      if [ -L "$src" ] && [ -e "$src" ]; then ok "$(short "$src") → $(readlink "$src")"; okn=$((okn+1))
      elif [ -L "$src" ]; then err "链接失效：$(short "$src") → $(readlink "$src")" "Broken link: $(short "$src") → $(readlink "$src")"; badn=$((badn+1))
      elif [ -e "$src" ]; then say "  已在内置盘上：$(short "$src")" "  Back on the internal disk: $(short "$src")"
      else err "不见了：$(short "$src")" "Missing: $(short "$src")"; badn=$((badn+1)); fi
    elif [ -d "$dst" ]; then ok "$(short "$src") → $dst"; okn=$((okn+1))
    else err "外置盘上找不到：$dst" "Not found on the drive: $dst"; badn=$((badn+1)); fi
  done < "$MANIFEST"
  if grep -qF "$MARK_BEGIN" "$ZSHRC" 2>/dev/null; then ok "环境变量已写入 $(short "$ZSHRC")" "Environment variables are set in $(short "$ZSHRC")"; fi
  for b in "$HOME/$BACKUP_PREFIX"-*; do
    [ -d "$b" ] || continue
    warn "原件备份 $(short "$b")（$(human "$(kb_of "$b")")）还在，确认没问题后运行 --cleanup" \
         "Stashed originals $(short "$b") ($(human "$(kb_of "$b")")) are still there; run --cleanup once all is well"
  done
  say ""
  if [ "$badn" -eq 0 ]; then ok "$okn 项正常" "$okn item(s) OK"; else err "$okn 项正常，$badn 项有问题" "$okn OK, $badn with problems"; fi
}

do_relink() {
  local old new="$EXT" on tmp mode src dst h nd n=0 js
  old="$(cat "$STATE_DIR/volume" 2>/dev/null)"
  [ -n "$old" ] || die "没有外置盘原来位置的记录。" "There is no record of the drive's previous path."
  if [ "$old" = "$new" ]; then ok "外置盘位置没变，不需要修复。" "The drive's path hasn't changed; nothing to fix."; return 0; fi
  on="$(basename "$old")"
  step "外置盘改过名，修复链接：$old → $new" "The drive was renamed; relinking: $old → $new"
  tmp="$(mktemp)" || return 1
  while IFS=$'\t' read -r mode src dst h; do
    [ -n "$src" ] || continue
    case "$dst" in "$old"/*) nd="$new/${dst#"$old"/}" ;; *) nd="$dst" ;; esac
    if [ "$mode" = link ] && [ -L "$src" ] && [ "$(readlink "$src")" != "$nd" ]; then
      if rm -f "$src" && ln -s "$nd" "$src"; then ok "$(short "$src") → $nd"; n=$((n+1))
      else err "修复失败：$(short "$src")" "Could not fix: $(short "$src")"; fi
    fi
    printf '%s\t%s\t%s\t%s\n' "$mode" "$src" "$nd" "$h" >> "$tmp"
  done < "$MANIFEST"
  cat "$tmp" > "$MANIFEST"; rm -f "$tmp"
  if grep -qF "$MARK_BEGIN" "$ZSHRC" 2>/dev/null; then
    cp "$ZSHRC" "$ZSHRC.bak-$TS"; tmp="$(mktemp)"
    replace_in_block "$ZSHRC" "$old/" "$new/" "「${on}」" "「${VOL_NAME}」" "\"$on\"" "\"$VOL_NAME\"" > "$tmp" && cat "$tmp" > "$ZSHRC"
    rm -f "$tmp"; ok "已更新 $(short "$ZSHRC") 里的路径" "Updated the paths in $(short "$ZSHRC")"
  fi
  if [ -f "$UNITY_JSON" ]; then
    js="$(tr -d '"\r\n' < "$UNITY_JSON")"
    case "$js" in "$old"/*)
      printf '"%s"' "$new/${js#"$old"/}" > "$UNITY_JSON" && ok "已更新 Unity Hub 安装位置" "Updated the Unity Hub install location" ;;
    esac
  fi
  printf '%s\n' "$new" > "$STATE_DIR/volume"
  ok "修复了 $n 个链接" "Fixed $n link(s)"
}

usage() {
  say "用法：bash mac-storage-setup.sh [--dry-run | --status | --undo | --relink | --cleanup]" \
      "Usage: bash mac-storage-setup.sh [--dry-run | --status | --undo | --relink | --cleanup]"
  exit 0
}

main() {
  local mode=setup
  detect_lang
  case "${1:-}" in
    "") ;;
    --dry-run) DRY_RUN=1 ;;
    --status|--undo|--relink|--cleanup) mode="${1#--}" ;;
    *) usage ;;
  esac
  [ "$(uname -s)" = Darwin ] || die "只能在 macOS 上运行。" "This script only runs on macOS."
  [ "$(id -u)" != 0 ] || die "不要用 sudo 运行，需要时脚本会单独要密码。" "Don't run it with sudo; it asks for your password when needed."
  if [ "$mode" = cleanup ]; then do_cleanup; pause_exit 0; fi
  say "${C_B}mac-storage-setup $VERSION${C_0}"
  say "把大文件夹、AI 模型和开发缓存搬到外置 SSD，原位置留下链接，路径都不用改。先列计划，你确认后才动手。" \
      "Moves big folders, AI models and dev caches to an external SSD and leaves links behind, so paths keep working. Nothing changes until you confirm."
  pick_volume
  STATE_DIR="$EXT/$STATE_NAME"; MANIFEST="$STATE_DIR/manifest.tsv"; LOG="-"
  if [ "$mode" = status ]; then do_status; pause_exit 0; fi
  [ "$mode" = setup ] && check_volume
  if [ "$DRY_RUN" = 1 ]; then
    moved_drive && warn "外置盘改过名，正式运行时会先自动修复链接。" "The drive was renamed; a real run fixes the links first."
  else
    init_state; recover
    if [ "$mode" = relink ]; then do_relink; pause_exit 0; fi
    moved_drive && do_relink
  fi
  if [ "$mode" = undo ]; then do_undo; pause_exit 0; fi
  scan_home; add_custom; scan_caches; scan_xcode; scan_unity; scan_system
  choose; summarize
  if [ "$DRY_RUN" = 1 ]; then say "这是预览，没有改动任何东西。" "Preview only; nothing was changed."; pause_exit 0; fi
  ask "确认开始？" "Start now?" n || pause_exit 0
  preflight; need_sudo; run_all; finish; pause_exit 0
}

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ] || [ -z "${BASH_SOURCE[0]:-}" ]; then main "$@"; fi
