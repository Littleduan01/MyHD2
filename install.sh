#!/usr/bin/env bash
# MyHD2 Linux / macOS Server Installer（交互式路径与代理询问）
# 用法:
#   ./install.sh server [目标目录]
#   ./install.sh verify   [目标目录]   校验已安装文件
#   ./install.sh rollback [目标目录]   回退到最近一次备份
set -euo pipefail

MODE="${1:-server}"
TARGET_DIR="${2:-}"
RELEASE_VER="${MYHD2_VERSION:-v0.1.0-rc1}"
GIT_OWNER="${MYHD2_OWNER:-Littleduan01}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PROTO="https:"
HOST_GITHUB="github.com"
HOST_GH_RAW="raw.githubusercontent.com"
HOST_MODRINTH="api.modrinth.com"
HOST_PAPER="fill.papermc.io"
HOST_GEYSER="download.geysermc.org"
HOST_CURSEFORGE="www.curseforge.com"
LOCAL_HTTP="http:"

# 可通过环境变量覆盖的安装参数
PROXY_PORT="${MYHD2_PROXY_PORT:-25565}"
DESTROYER_PORT="${MYHD2_DESTROYER_PORT:-25566}"
WORKER_PORT="${MYHD2_WORKER_PORT:-25567}"
CONTROL_PROXY_PORT="${MYHD2_CONTROL_PROXY_PORT:-25600}"
CONTROL_GAME_PORT="${MYHD2_CONTROL_GAME_PORT:-25601}"
DB_HOST="${MYHD2_DB_HOST:-127.0.0.1}"
DB_PORT="${MYHD2_DB_PORT:-33307}"
DB_NAME="${MYHD2_DB_NAME:-myhd2}"
DB_USER="${MYHD2_DB_USER:-myhd2}"
DB_MODE="${MYHD2_DB_MODE:-}"
DB_PASSWORD="${MYHD2_DB_PASSWORD:-}"
JAVA_HOME_ARG="${MYHD2_JAVA_HOME:-}"
GUNPACK_PATH="${MYHD2_GUNPACK_PATH:-}"
ENABLE_BEDROCK="${MYHD2_ENABLE_BEDROCK:-0}"
ACCEPT_EULA="${MYHD2_ACCEPT_EULA:-0}"
NO_PROMPT="${MYHD2_NO_PROMPT:-0}"

WORK_DIR=""
STAGING_DEPS=""
BUILT_DIR=""
BACKUP_DIR=""
MANIFEST_FILE=""
STATE_FILE=""
DB_ENABLED=0
DB_MANAGED=0
ONLINE_MODE=0
NODES=(proxy destroyer worker-01)
if [[ "$ENABLE_BEDROCK" == "1" ]]; then NODES+=(bedrock-gateway); fi

# ============================================================
# 日志与提示
# ============================================================
info()  { echo "[MyHD2] $*"; }
ok()    { echo "[MyHD2][OK] $*"; }
warn()  { echo "[MyHD2][WARN] $*" >&2; }
err()   { echo "[MyHD2][ERROR] $*" >&2; }
die()   { err "$*"; exit 1; }

show_credits() {
  echo ""
  echo "=== 创作者与许可 (MyHD2 Credits) ==="
  echo "  星图辉光: create-xiaoyu (MIT)"
  echo "  粒子效果: Superkat32 / ENC_Euphony (MIT)"
  echo "  GeckoMesh 网格渲染: Bay4lly (MIT)"
  echo "  增援图标: Dogo314"
  echo "  绝地潜兵枪包: zeta2002 / Alumite / Rhodes_koei / RABasya (CC BY-NC-ND 4.0，CurseForge 自行下载)"
  echo "  战备球与原创配乐音效: MyHD2 项目自制"
  echo "===================================="
  echo ""
}

# ============================================================
# 基础工具
# ============================================================
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

file_size() {
  if stat -c%s "$1" >/dev/null 2>&1; then stat -c%s "$1"; else stat -f%z "$1"; fi
}

is_valid_zip() {
  local f="$1"
  if [[ ! -f "$f" ]]; then return 1; fi
  if [[ "$(file_size "$f")" -lt 22 ]]; then return 1; fi
  if [[ "$(head -c 2 "$f")" != "PK" ]]; then return 1; fi
  return 0
}

# 对 manifest 做一次查询（表达式为 Python 语句，可直接使用派生字典
# d['components_by_id'] / d['externalDependencies_by_id']）
mquery() {
  python3 -c "
import json
d = json.load(open(r'''$MANIFEST_FILE''', encoding='utf-8'))
d['components_by_id'] = {c['id']: c for c in d.get('components', [])}
d['externalDependencies_by_id'] = {e['id']: e for e in d.get('externalDependencies', [])}
$1
"
}

download_file() {
  local url="$1" dest="$2" expected_sha="${3:-}" expect_zip="${4:-0}"
  local part="${dest}.part"
  mkdir -p "$(dirname "$dest")"
  local attempt actual
  for attempt in 1 2 3; do
    if [[ -f "$part" ]]; then rm -f "$part"; fi
    if [[ $attempt -eq 1 ]]; then
      info "下载: $(basename "$dest")"
    else
      info "重新下载 ($attempt/3): $(basename "$dest")"
    fi
    if curl -fsSL --connect-timeout 30 --max-time 900 "$url" -o "$part"; then
      if [[ ! -s "$part" ]]; then
        warn "下载结果为空文件: $(basename "$dest")"
      elif [[ "$expect_zip" == "1" ]] && ! is_valid_zip "$part"; then
        warn "下载文件不是有效的 ZIP/JAR 归档（可能被拦截或未下完）: $(basename "$dest")"
      elif [[ -n "$expected_sha" ]]; then
        actual="$(sha256_of "$part")"
        if [[ "$actual" != "$(echo "$expected_sha" | tr 'A-Z' 'a-z')" ]]; then
          warn "SHA-256 校验失败: $(basename "$dest") (期望 $expected_sha, 实际 $actual)"
        else
          mv -f "$part" "$dest"
          ok "已就绪: $(basename "$dest") ($(( $(file_size "$dest") / 1048576 )) MB)"
          return 0
        fi
      else
        mv -f "$part" "$dest"
        ok "已就绪: $(basename "$dest") ($(( $(file_size "$dest") / 1048576 )) MB)"
        return 0
      fi
    else
      warn "下载失败 ($(basename "$dest")): 网络/代理异常"
    fi
    rm -f "$part"
    if [[ $attempt -lt 3 ]]; then sleep $((attempt * 3)); fi
  done
  die "下载失败（已重试 3 次）: $(basename "$dest") <- $url"
}

resolve_java() {
  local cands=()
  if [[ -n "$JAVA_HOME_ARG" && -x "$JAVA_HOME_ARG/bin/java" ]]; then
    echo "$JAVA_HOME_ARG/bin/java"; return 0
  fi
  if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/java" ]]; then cands+=("$JAVA_HOME/bin/java"); fi
  while IFS= read -r j; do cands+=("$j"); done < <(find /usr/lib/jvm /opt/java /opt/jdk -maxdepth 2 -name java -path "*/bin/java" 2>/dev/null || true)
  if command -v java >/dev/null 2>&1; then cands+=("$(command -v java)"); fi
  local j
  for j in "${cands[@]}"; do
    if "$j" -version 2>&1 | grep -q 'version "21\.'; then echo "$j"; return 0; fi
  done
  return 1
}

port_open() {
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null || return 1
  exec 3>&- 3<&- 2>/dev/null || true
  return 0
}

wait_port() {
  local port="$1" max="${2:-60}" i
  for ((i = 0; i < max; i++)); do
    if port_open "$port"; then return 0; fi
    sleep 1
  done
  return 1
}

# 兼容 GNU/BSD 的 sed 原地替换
sed_inplace() {
  local tmp
  tmp="$(mktemp)"
  sed "$@" > "$tmp" || { rm -f "$tmp"; return 1; }
  # sed "$@" 的最后一个参数是输入文件
  local src="${@: -1}"
  mv -f "$tmp" "$src"
}

# ============================================================
# 受管文件写入（自动备份 + 状态登记）
# ============================================================
record_managed() {
  local dst="$1"
  local rel="${dst#"$TARGET_DIR"/}"
  if [[ "$dst" == "$rel" ]]; then die "拒绝越界路径写入: $dst 不在 $TARGET_DIR 内"; fi
  printf '    "%s": "%s"\n' "$rel" "$(sha256_of "$dst")" >> "$STATE_FILE.body"
}

copy_managed() {
  local src="$1" dst="$2"
  local rel="${dst#"$TARGET_DIR"/}"
  if [[ "$dst" == "$rel" ]]; then die "拒绝越界路径写入: $dst 不在 $TARGET_DIR 内"; fi
  mkdir -p "$(dirname "$dst")"
  if [[ -f "$dst" ]]; then
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    cp -f "$dst" "$BACKUP_DIR/$rel"
  fi
  cp -f "$src" "$dst"
  record_managed "$dst"
}

write_managed_text() {
  local dst="$1" content="$2"
  local rel="${dst#"$TARGET_DIR"/}"
  if [[ "$dst" == "$rel" ]]; then die "拒绝越界路径写入: $dst 不在 $TARGET_DIR 内"; fi
  mkdir -p "$(dirname "$dst")"
  if [[ -f "$dst" ]]; then
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    cp -f "$dst" "$BACKUP_DIR/$rel"
  fi
  printf '%s\n' "$content" > "$dst"
  record_managed "$dst"
}

# ============================================================
# 外部依赖解析（modrinth / papermc / geysermc / github-release / mohistmc）
# ============================================================
dep_field() {
  mquery "print(d['externalDependencies_by_id']['$1'].get('$2', ''))"
}

dep_source_type() {
  mquery "print(d['externalDependencies_by_id']['$1']['sourceType'])"
}

resolve_external_dep() {
  local dep_id="$1" staging="$2"
  local fname sha staged is_zip=0 source_type good url
  fname="$(dep_field "$dep_id" artifact)"
  sha="$(dep_field "$dep_id" sha256)"
  staged="$staging/$fname"
  if [[ "$fname" =~ \.(jar|zip)$ ]]; then is_zip=1; fi
  source_type="$(dep_source_type "$dep_id")"

  # 浮动 latest 源（papermc / geysermc / mohistmc）不做 sha 预校验
  if [[ "$source_type" == "papermc" || "$source_type" == "geysermc" || "$source_type" == "mohistmc" ]]; then
    sha=""
  fi

  if [[ -f "$staged" ]]; then
    good=1
    if ! is_valid_zip "$staged"; then good=0; fi
    if [[ $good -eq 1 && -n "$sha" ]]; then
      if [[ "$(sha256_of "$staged")" != "$(echo "$sha" | tr 'A-Z' 'a-z')" ]]; then good=0; fi
    fi
    if [[ $good -eq 1 ]]; then echo "$staged"; return 0; fi
    warn "检测到损坏或不完整的缓存文件，已清理并重新获取: $fname"
    rm -f "$staged"
  fi

  if [[ "$source_type" == "manual-only" || "$source_type" == "manual-or-local" ]]; then
    local note page
    note="$(dep_field "$dep_id" note)"
    page="$(dep_field "$dep_id" officialPage)"
    warn "需手动获取 [$dep_id] ($fname)"
    if [[ -n "$note" ]]; then warn "  说明: $note"; fi
    if [[ -n "$page" ]]; then warn "  官方页面: $page"; fi
    echo ""
    return 0
  fi

  url=""
  case "$source_type" in
    modrinth)
      local slug match
      slug="$(dep_field "$dep_id" modrinthSlug)"
      match="$(dep_field "$dep_id" filenameMatch)"
      url="$(curl -fsSL "${PROTO}//${HOST_MODRINTH}/v2/project/$slug/version" \
        | python3 -c "
import json, sys
match = sys.argv[1]
for v in json.load(sys.stdin):
    for f in v.get('files', []):
        if match in f.get('filename', ''):
            print(f['url'])
            sys.exit(0)
sys.exit(1)
" "$match" 2>/dev/null || true)"
      ;;
    papermc)
      local proj ver build
      proj="$(dep_field "$dep_id" project)"
      ver="$(curl -fsSL "${PROTO}//${HOST_PAPER}/v3/projects/$proj" \
        | python3 -c "
import json, sys
p = json.load(sys.stdin)
vers = []
for v in p.get('versions', {}).values():
    if isinstance(v, list):
        vers.extend(v)
m = [x for x in vers if str(x).startswith('3.5')]
print(m[0] if m else (vers[0] if vers else ''))
" 2>/dev/null || true)"
      if [[ -z "$ver" ]]; then die "解析 PaperMC 版本失败 [$dep_id]"; fi
      build="$(curl -fsSL "${PROTO}//${HOST_PAPER}/v3/projects/$proj/versions/$ver/builds/latest" \
        | python3 -c "import json, sys; print(json.load(sys.stdin)['downloads']['server:default']['url'])" 2>/dev/null || true)"
      url="$build"
      ;;
    geysermc)
      local proj platform fg ver build
      proj="$(dep_field "$dep_id" project)"
      platform="$(dep_field "$dep_id" platform)"
      fg="$(curl -fsSL "${PROTO}//${HOST_GEYSER}/v2/projects/$proj/versions/latest/builds/latest" \
        | python3 -c "import json, sys; d = json.load(sys.stdin); print(d['version'], d['build'])" 2>/dev/null || true)"
      if [[ -z "$fg" ]]; then die "解析 GeyserMC 构建失败 [$dep_id]"; fi
      ver="${fg%% *}"
      build="${fg##* }"
      url="${PROTO}//${HOST_GEYSER}/v2/projects/$proj/versions/$ver/builds/$build/downloads/$platform"
      ;;
    github-release)
      local repo tag
      repo="$(dep_field "$dep_id" repo)"
      tag="$(dep_field "$dep_id" tag)"
      # 直接走 release 下载地址，避免匿名 api.github.com 60 次/小时的限流
      url="${PROTO}//${HOST_GITHUB}/$repo/releases/download/$tag/$fname"
      ;;
    mohistmc)
      url="$(dep_field "$dep_id" downloadUrl)"
      ;;
  esac

  if [[ -z "$url" ]]; then die "未找到官方下载地址 [$dep_id] ($fname)"; fi
  download_file "$url" "$staged" "$sha" "$is_zip"
  echo "$staged"
}

# ============================================================
# MySQL（Linux / macOS 专用逻辑）
# ============================================================
find_mysqld() {
  local c
  for c in "$(command -v mysqld 2>/dev/null || true)" /usr/sbin/mysqld /usr/local/mysql/bin/mysqld "$(command -v mariadbd 2>/dev/null || true)" /usr/sbin/mariadbd; do
    if [[ -n "$c" && -x "$c" ]]; then echo "$c"; return 0; fi
  done
  return 1
}

install_dedicated_mysql() {
  local mysqld db_root db_data is_mariadb=0 extra my_cnf
  if ! mysqld="$(find_mysqld)"; then
    warn "本机未检测到 MySQL/MariaDB 服务端（mysqld）。"
    warn "可先安装（如 apt install mysql-server 或 yum install mysql-server）后重新运行本脚本，"
    warn "或选择 [2] 复用已有数据库 / [3] 暂不配置（Proxy 将以 database disabled 降级模式运行）。"
    return 1
  fi
  db_root="$TARGET_DIR/mysql"
  db_data="$db_root/data"
  mkdir -p "$db_root"
  if [[ "$mysqld" == *mariadbd* ]]; then is_mariadb=1; fi

  my_cnf="$db_root/my.cnf"
  extra=""
  if [[ $is_mariadb -eq 0 ]]; then extra="mysqlx=0"; fi
  cat > "$my_cnf" <<MYSQLEOF
[mysqld]
port=$DB_PORT
bind-address=127.0.0.1
character-set-server=utf8mb4
collation-server=utf8mb4_unicode_ci
$extra

[client-server]
socket=$db_root/mysql.sock
MYSQLEOF

  if [[ -d "$db_data/mysql" || -f "$db_data/auto.cnf" ]]; then
    info "检测到已有 MySQL 数据目录 ($db_data)，保留现有数据并跳过初始化。"
  else
    DB_PASSWORD="$(python3 -c "
import secrets, string
alphabet = ''.join(c for c in string.ascii_letters + string.digits if c not in 'IlO0o1')
print(''.join(secrets.choice(alphabet) for _ in range(24)))
")"
    local safe_db safe_user safe_pass init_sql init_log
    safe_db="$(echo "$DB_NAME" | tr -cd 'A-Za-z0-9_')"
    if [[ -z "$safe_db" ]]; then safe_db="myhd2"; fi
    safe_user="$(echo "$DB_USER" | tr -cd 'A-Za-z0-9_')"
    if [[ -z "$safe_user" ]]; then safe_user="myhd2"; fi
    safe_pass="${DB_PASSWORD//\'/\'\'}"
    init_sql="$db_root/init-myhd2.sql"
    cat > "$init_sql" <<SQLEOF
CREATE DATABASE IF NOT EXISTS \`$safe_db\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$safe_user'@'127.0.0.1' IDENTIFIED BY '$safe_pass';
ALTER USER '$safe_user'@'127.0.0.1' IDENTIFIED BY '$safe_pass';
GRANT ALL PRIVILEGES ON \`$safe_db\`.* TO '$safe_user'@'127.0.0.1';
CREATE USER IF NOT EXISTS '$safe_user'@'localhost' IDENTIFIED BY '$safe_pass';
ALTER USER '$safe_user'@'localhost' IDENTIFIED BY '$safe_pass';
GRANT ALL PRIVILEGES ON \`$safe_db\`.* TO '$safe_user'@'localhost';
FLUSH PRIVILEGES;
SQLEOF
    rm -rf "$db_data"
    init_log="$db_root/init-mysql.log"
    info "正在初始化 MySQL 专用数据目录与 $safe_db 库（端口 $DB_PORT，约需 10-60 秒）..."
    if ! "$mysqld" --defaults-file="$my_cnf" --initialize-insecure --init-file="$init_sql" --console >"$init_log" 2>&1; then
      tail -20 "$init_log" || true
      rm -rf "$db_data"
      die "MySQL 初始化失败，请检查上方日志，或改用 [2] 复用已有数据库 / [3] 暂不配置。"
    fi
    rm -f "$init_sql"
    ok "专用 MySQL 数据目录初始化成功（库=$safe_db, 用户=$safe_user, 端口=$DB_PORT）"
  fi

  cat > "$db_root/start-mysql.sh" <<MYSQLSTARTEOF
#!/usr/bin/env bash
cd "\$(dirname "\$0")"
echo "[MyHD2] 启动专用 MySQL 数据库 (127.0.0.1:$DB_PORT)..."
exec "$mysqld" --defaults-file="$my_cnf" --console
MYSQLSTARTEOF
  chmod +x "$db_root/start-mysql.sh"

  cat > "$db_root/stop-mysql.sh" <<MYSQLSTOPEOF
#!/usr/bin/env bash
cd "\$(dirname "\$0")"
echo "[MyHD2] 正在优雅关闭专用 MySQL 数据库 (127.0.0.1:$DB_PORT)..."
MYSQLADMIN="$(dirname "$mysqld")/mysqladmin"
"\$MYSQLADMIN" -h 127.0.0.1 -P $DB_PORT -u root shutdown
MYSQLSTOPEOF
  chmod +x "$db_root/stop-mysql.sh"

  DB_ENABLED=1
  DB_MANAGED=1
  return 0
}

# ============================================================
# verify / rollback
# ============================================================
do_verify() {
  if [[ ! -f "$STATE_FILE" ]]; then die "未找到安装记录: $STATE_FILE"; fi
  python3 - "$TARGET_DIR" "$STATE_FILE" <<'PYEOF'
import hashlib, json, os, sys
target, state_path = sys.argv[1], sys.argv[2]
state = json.load(open(state_path, encoding='utf-8'))
okn = bad = 0
for rel, want in state.get('managedFiles', {}).items():
    fp = os.path.join(target, rel)
    if not os.path.isfile(fp):
        print('[MyHD2][WARN] 缺失: ' + rel)
        bad += 1
        continue
    h = hashlib.sha256(open(fp, 'rb').read()).hexdigest()
    if h != want.lower():
        print('[MyHD2][WARN] 校验不匹配: ' + rel)
        bad += 1
    else:
        okn += 1
print('[MyHD2] 校验完成: 通过=' + str(okn) + ', 异常=' + str(bad))
sys.exit(1 if bad else 0)
PYEOF
}

do_rollback() {
  if [[ ! -f "$STATE_FILE" ]]; then die "未找到安装记录: $STATE_FILE"; fi
  python3 - "$TARGET_DIR" "$STATE_FILE" <<'PYEOF'
import json, os, shutil, sys
target, state_path = sys.argv[1], sys.argv[2]
state = json.load(open(state_path, encoding='utf-8'))
bak = state.get('lastBackupDir', '')
if not bak or not os.path.isdir(bak):
    print('[MyHD2][ERROR] 未找到可回退的备份目录。')
    sys.exit(1)
count = 0
for root, _dirs, files in os.walk(bak):
    for f in files:
        src = os.path.join(root, f)
        rel = os.path.relpath(src, bak)
        dst = os.path.join(target, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(src, dst)
        count += 1
print('[MyHD2][OK] 已从 ' + bak + ' 恢复 ' + str(count) + ' 个受管文件（未改动数据库、存档与用户配置）。')
PYEOF
}

# ============================================================
# 主入口
# ============================================================
case "$MODE" in
  server) ;;
  verify)
    TARGET_DIR="${TARGET_DIR:-$HOME/myhd2-server}"
    TARGET_DIR="${TARGET_DIR%/}"
    STATE_FILE="$TARGET_DIR/myhd2-install-state.json"
    show_credits
    do_verify || exit 1
    exit 0
    ;;
  rollback)
    TARGET_DIR="${TARGET_DIR:-$HOME/myhd2-server}"
    TARGET_DIR="${TARGET_DIR%/}"
    STATE_FILE="$TARGET_DIR/myhd2-install-state.json"
    show_credits
    do_rollback || exit 1
    exit 0
    ;;
  *)
    echo "用法: ./install.sh server [目标目录]"
    echo "      ./install.sh verify [目标目录]"
    echo "      ./install.sh rollback [目标目录]"
    exit 1
    ;;
esac

echo "=== MyHD2 Installer ($RELEASE_VER) ==="
echo "Credits: create-xiaoyu (MIT) | Superkat32 & ENC_Euphony (MIT) | Dogo314 | zeta2002, Alumite, Rhodes_koei, RABasya | MyHD2"

if ! command -v curl >/dev/null 2>&1; then die "缺少 curl，请先安装（如 apt install curl）。"; fi
if ! command -v python3 >/dev/null 2>&1; then die "缺少 python3，请先安装（如 apt install python3）。"; fi

if ! JAVA_EXE="$(resolve_java)"; then
  die "未找到 Java 21。请安装 JDK 21，或通过 MYHD2_JAVA_HOME 指定。"
fi
info "使用 Java: $JAVA_EXE"

# --- 安装路径 ---
if [[ -z "$TARGET_DIR" ]]; then
  DEFAULT_DIR="$HOME/myhd2-server"
  if [[ $NO_PROMPT -eq 1 ]]; then
    TARGET_DIR="$DEFAULT_DIR"
  else
    read -r -p "请输入安装路径 (默认: $DEFAULT_DIR): " IN_DIR
    TARGET_DIR="${IN_DIR:-$DEFAULT_DIR}"
  fi
fi
TARGET_DIR="${TARGET_DIR%/}"

# --- 代理 ---
if [[ -z "${HTTPS_PROXY:-}" && -z "${HTTP_PROXY:-}" && $NO_PROMPT -eq 0 ]]; then
  read -r -p "是否启用代理? [y/N]: " USE_PROXY
  if [[ "$USE_PROXY" =~ ^([Yy]|[Yy][Ee][Ss]|是)$ ]]; then
    read -r -p "请输入代理端口号 (默认: 7897): " PROXY_PORT_IN
    PROXY_PORT_IN="${PROXY_PORT_IN:-7897}"
    export HTTP_PROXY="${LOCAL_HTTP}//127.0.0.1:${PROXY_PORT_IN}"
    export HTTPS_PROXY="${LOCAL_HTTP}//127.0.0.1:${PROXY_PORT_IN}"
    info "已启用本地代理: $HTTPS_PROXY"
  fi
fi

# --- Manifest 与工作目录 ---
mkdir -p "$TARGET_DIR"
WORK_DIR="$TARGET_DIR/.myhd2-staging"
STAGING_DEPS="$WORK_DIR/deps"
BUILT_DIR="$WORK_DIR/built"
BACKUP_DIR="$TARGET_DIR/.myhd2-backups/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$STAGING_DEPS" "$BUILT_DIR"

MANIFEST_FILE="$SCRIPT_DIR/releases/$RELEASE_VER/manifest.json"
if [[ -f "$MANIFEST_FILE" ]]; then
  info "清单来源: $MANIFEST_FILE"
else
  MANIFEST_FILE="/tmp/myhd2-manifest-$RELEASE_VER.json"
  RAW_URL="${PROTO}//${HOST_GH_RAW}/${GIT_OWNER}/MyHD2/${RELEASE_VER}/releases/${RELEASE_VER}/manifest.json"
  info "下载清单: $RAW_URL"
  curl -fsSL "$RAW_URL" -o "$MANIFEST_FILE"
fi

# --- 数据库模式 ---
if [[ -z "$DB_MODE" && $NO_PROMPT -eq 1 ]]; then
  DB_MODE="auto"
fi
if [[ -z "$DB_MODE" ]]; then
  echo ""
  echo "请选择 MyHD2 数据库配置方式（用于任务结算、钱包、军械库与好友数据持久化）:"
  echo "  [1] 自动初始化专用 MySQL 8（推荐：仅监听 127.0.0.1:$DB_PORT，不影响系统 3306；需要本机已安装 MySQL/MariaDB）"
  echo "  [2] 复用已有 MySQL 数据库（手动输入地址、端口、库名与账号密码）"
  echo "  [3] 暂不配置数据库（Proxy 将以 database disabled 降级模式运行）"
  read -r -p "输入选项 (1/2/3，默认 1): " DB_PICK
  case "${DB_PICK:-1}" in
    2)
      DB_MODE="existing"
      read -r -p "MySQL 主机地址 (默认: $DB_HOST): " IN_HOST
      if [[ -n "$IN_HOST" ]]; then DB_HOST="$IN_HOST"; fi
      read -r -p "MySQL 端口 (默认: $DB_PORT): " IN_DBPORT
      if [[ -n "$IN_DBPORT" ]]; then DB_PORT="$IN_DBPORT"; fi
      read -r -p "数据库名 (默认: $DB_NAME): " IN_DBNAME
      if [[ -n "$IN_DBNAME" ]]; then DB_NAME="$IN_DBNAME"; fi
      read -r -p "数据库用户名 (默认: $DB_USER): " IN_DBUSER
      if [[ -n "$IN_DBUSER" ]]; then DB_USER="$IN_DBUSER"; fi
      read -r -p "数据库密码: " DB_PASSWORD
      ;;
    3) DB_MODE="none" ;;
    *) DB_MODE="auto" ;;
  esac
fi

# --- EULA ---
if [[ "$ACCEPT_EULA" != "1" && $NO_PROMPT -eq 0 ]]; then
  read -r -p "是否同意 Minecraft EULA (${PROTO}aka.ms/MinecraftEULA) 并自动写入 eula.txt? [Y/n]: " EULA_PICK
  if [[ ! "$EULA_PICK" =~ ^([Nn]|[Nn][Oo]|否)$ ]]; then ACCEPT_EULA=1; fi
fi

# --- 枪包 ---
if [[ -z "$GUNPACK_PATH" && $NO_PROMPT -eq 0 ]]; then
  read -r -p "是否自动安装 TaCZ 枪包？（可输入已解压的枪包文件夹或 .zip 文件路径；直接回车跳过）: " GUN_IN
  GUN_IN="${GUN_IN%\"}"
  GUN_IN="${GUN_IN#\"}"
  GUN_IN="${GUN_IN%\'}"
  GUN_IN="${GUN_IN#\'}"
  GUN_IN="$(echo "$GUN_IN" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  GUNPACK_PATH="$GUN_IN"
fi

# ============================================================
# 第一步：下载外部依赖与组件
# ============================================================
info "解析外部依赖..."
STAGED_GECKOMESH=""
while IFS= read -r dep_id; do
  if [[ -z "$dep_id" ]]; then continue; fi
  bedrock_only="$(mquery "print(d['externalDependencies_by_id']['$dep_id'].get('bedrockOnly', False))")"
  if [[ "$bedrock_only" == "True" && "$ENABLE_BEDROCK" != "1" ]]; then continue; fi
  targets="$(mquery "print(','.join(d['externalDependencies_by_id']['$dep_id']['targets']))")"
  needed=0
  for n in "${NODES[@]}"; do
    if [[ ",$targets," == *",$n,"* ]]; then needed=1; break; fi
  done
  if [[ $needed -eq 0 ]]; then continue; fi
  staged="$(resolve_external_dep "$dep_id" "$STAGING_DEPS")" || die "外部依赖获取失败: $dep_id"
  if [[ -z "$staged" ]]; then continue; fi
  if [[ "$dep_id" == "geckomesh" ]]; then STAGED_GECKOMESH="$staged"; fi
done < <(mquery "
for e in d.get('externalDependencies', []):
    print(e['id'])
")

info "下载 MyHD2 组件..."
while IFS= read -r comp_id; do
  if [[ -z "$comp_id" ]]; then continue; fi
  targets="$(mquery "print(','.join(d['components_by_id']['$comp_id']['targets']))")"
  needed=0
  for n in "${NODES[@]}"; do
    if [[ ",$targets," == *",$n,"* ]]; then needed=1; break; fi
  done
  if [[ $needed -eq 0 ]]; then continue; fi
  artifact="$(mquery "print(d['components_by_id']['$comp_id']['artifact'])")"
  sha="$(mquery "print(d['components_by_id']['$comp_id'].get('sha256', ''))")"
  dst="$BUILT_DIR/$artifact"
  good=1
  if [[ -f "$dst" ]]; then
    if ! is_valid_zip "$dst"; then good=0; fi
    if [[ $good -eq 1 && -n "$sha" ]]; then
      if [[ "$(sha256_of "$dst")" != "$(echo "$sha" | tr 'A-Z' 'a-z')" ]]; then good=0; fi
    fi
    if [[ $good -eq 1 ]]; then
      info "复用已下载组件: $artifact"
    else
      warn "检测到损坏或不完整的组件缓存，将重新下载: $artifact"
      rm -f "$dst"
    fi
  fi
  if [[ ! -f "$dst" ]]; then
    url="${PROTO}//${HOST_GITHUB}/${GIT_OWNER}/MyHD2/releases/download/${RELEASE_VER}/${artifact}"
    download_file "$url" "$dst" "$sha" 1
  fi
done < <(mquery "
for c in d.get('components', []):
    print(c['id'])
")

# ============================================================
# 第二步：部署节点文件
# ============================================================
mkdir -p "$TARGET_DIR/proxy/plugins" "$TARGET_DIR/destroyer/mods" "$TARGET_DIR/destroyer/plugins" \
         "$TARGET_DIR/worker-01/mods" "$TARGET_DIR/worker-01/plugins"

STATE_FILE="$TARGET_DIR/myhd2-install-state.json"
STATE_FILE_BODY="$STATE_FILE.body"
: > "$STATE_FILE.body"

# --- 节点 jar 部署 ---
for n in "${NODES[@]}"; do
  mkdir -p "$TARGET_DIR/$n"
  while IFS=$'\t' read -r artifact relpath; do
    if [[ -n "${artifact:-}" && -f "$BUILT_DIR/$artifact" ]]; then
      copy_managed "$BUILT_DIR/$artifact" "$TARGET_DIR/$n/$relpath"
    fi
  done < <(mquery "
for c in d.get('components', []):
    if '$n' in c['targets']:
        print(c['artifact'] + '\t' + c['relativePath'])
")
  while IFS=$'\t' read -r dep_id relpath; do
    if [[ -n "${dep_id:-}" ]]; then
      dep_artifact="$(mquery "print(d['externalDependencies_by_id']['$dep_id']['artifact'])")"
      if [[ -f "$STAGING_DEPS/$dep_artifact" ]]; then
        copy_managed "$STAGING_DEPS/$dep_artifact" "$TARGET_DIR/$n/$relpath"
      fi
    fi
  done < <(mquery "
for e in d.get('externalDependencies', []):
    if '$n' in e['targets']:
        print(e['id'] + '\t' + e['relativePath'])
")
done

# --- forwarding secret ---
FWD_SECRET="$(python3 -c "import uuid; print(uuid.uuid4().hex)")"
CTL_SECRET="$(python3 -c "import uuid; print(uuid.uuid4().hex)")"
if [[ -f "$TARGET_DIR/proxy/forwarding.secret" ]]; then
  FWD_SECRET="$(tr -d '[:space:]' < "$TARGET_DIR/proxy/forwarding.secret")"
else
  printf '%s\n' "$FWD_SECRET" > "$TARGET_DIR/proxy/forwarding.secret"
fi

# --- 数据库 ---
HAS_PROXY=0
for n in "${NODES[@]}"; do
  if [[ "$n" == "proxy" ]]; then HAS_PROXY=1; fi
done
if [[ $HAS_PROXY -eq 1 && "$DB_MODE" == "auto" ]]; then
  if ! install_dedicated_mysql; then
    DB_MODE="none"
    DB_ENABLED=0
    DB_MANAGED=0
  fi
elif [[ $HAS_PROXY -eq 1 && "$DB_MODE" == "existing" ]]; then
  DB_ENABLED=1
fi

# --- velocity.toml 与 hd2proxy 配置（仅 proxy 节点） ---
if [[ $HAS_PROXY -eq 1 ]]; then
  V_TOML="$TARGET_DIR/proxy/velocity.toml"
  if [[ ! -f "$V_TOML" ]]; then
    write_managed_text "$V_TOML" "# Config version. Do not change this
config-version = \"2.8\"

bind = \"0.0.0.0:$PROXY_PORT\"
motd = \"<#ff8c00>MyHD2 Network\"
show-max-players = 20
online-mode = false
force-key-authentication = false
prevent-client-proxy-connections = false
player-info-forwarding-mode = \"modern\"
forwarding-secret-file = \"forwarding.secret\"
announce-forge = true
kick-existing-players = false
ping-passthrough = \"DISABLED\"
sample-players-in-ping = false
enable-player-address-logging = true

[packet-limiter]
interval = 7
packets-per-second = -1
bytes-per-second = -1
decompressed-bytes-per-second = 5242880

[servers]
destroyer = \"127.0.0.1:$DESTROYER_PORT\"
worker-01 = \"127.0.0.1:$WORKER_PORT\"
try = [
    \"destroyer\"
]

[forced-hosts]

[advanced]
compression-threshold = 256
compression-level = -1
login-ratelimit = 3000
connection-timeout = 5000
read-timeout = 30000
haproxy-protocol = false
tcp-fast-open = false
bungee-plugin-message-channel = true
show-ping-requests = false
failover-on-unexpected-server-disconnect = true
announce-proxy-commands = true
log-command-executions = false
log-player-connections = true
accepts-transfers = false
enable-reuse-port = false
command-rate-limit = 50
forward-commands-if-rate-limited = true
kick-after-rate-limited-commands = 0
tab-complete-rate-limit = 10
kick-after-rate-limited-tab-completes = 0

[query]
enabled = false
port = $PROXY_PORT
map = \"Velocity\"
show-plugins = false"
  else
    info "复用已有 velocity.toml（不覆盖）"
  fi

  PROXY_CFG="$TARGET_DIR/proxy/plugins/hd2proxy/config.yml"
  if [[ -f "$PROXY_CFG" ]] && grep -q 'secret:' "$PROXY_CFG"; then
    CTL_SECRET="$(sed -n 's/.*secret:[[:space:]]*"\([^"]*\)".*/\1/p' "$PROXY_CFG" | head -1)"
    info "复用已有 hd2proxy/config.yml（保留原 secret）"
  else
    if [[ $DB_ENABLED -eq 1 ]]; then
      DB_YAML="database:
  enabled: true
  jdbcUrl: \"jdbc:mysql://$DB_HOST:$DB_PORT/$DB_NAME?useSSL=false&allowPublicKeyRetrieval=true&serverTimezone=UTC&characterEncoding=utf8\"
  username: \"$DB_USER\"
  password: \"$DB_PASSWORD\"
  minimumIdle: 1
  maximumPoolSize: 4
  connectionTimeoutMs: 5000"
    else
      DB_YAML="database:
  enabled: false"
    fi
    write_managed_text "$PROXY_CFG" "# HD2Proxy configuration (MyHD2)
control:
  proxyPort: $CONTROL_PROXY_PORT
  workerPort: $CONTROL_GAME_PORT
  secret: \"$CTL_SECRET\"
workerIds: \"worker-01\"
workerCapacity: 5
destroyerName: \"destroyer\"
operations:
  batch: \"full\"
$DB_YAML"
  fi

  cat > "$TARGET_DIR/proxy/start-proxy.sh" <<PROXYSTARTEOF
#!/usr/bin/env bash
cd "\$(dirname "\$0")"
JAVA_BIN="\${JAVA_HOME:+\$JAVA_HOME/bin/java}"
if [ ! -x "\$JAVA_BIN" ]; then JAVA_BIN="$JAVA_EXE"; fi
exec "\$JAVA_BIN" -Xms512M -Xmx1G -Dfile.encoding=UTF-8 -Dvelocity.max-known-packs=512 -Dmyhd2.bedrock.production=true -Dmyhd2.bedrock.allowOfflineJava=true -jar velocity.jar
PROXYSTARTEOF
  chmod +x "$TARGET_DIR/proxy/start-proxy.sh"
fi

# --- destroyer / worker-01 节点配置 ---
for n in destroyer worker-01; do
  HAS_NODE=0
  for m in "${NODES[@]}"; do
    if [[ "$m" == "$n" ]]; then HAS_NODE=1; fi
  done
  if [[ $HAS_NODE -eq 0 ]]; then continue; fi
  b_dir="$TARGET_DIR/$n"
  mkdir -p "$b_dir/tacz"

  if [[ "$ACCEPT_EULA" == "1" && ! -f "$b_dir/eula.txt" ]]; then
    printf 'eula=true\n' > "$b_dir/eula.txt"
  fi

  if [[ "$n" == "destroyer" ]]; then
    NODE_PORT="$DESTROYER_PORT"; NODE_ROLE="DESTROYER"; NODE_LEVEL_TYPE="minecraft\:normal"; NODE_VIEW="10"; NODE_GEN="{}"
  else
    NODE_PORT="$WORKER_PORT"; NODE_ROLE="MISSION_WORKER"; NODE_LEVEL_TYPE="minecraft\:flat"; NODE_VIEW="10"
    NODE_GEN='{"layers"\:[{"block"\:"minecraft\:bedrock","height"\:1},{"block"\:"minecraft\:dirt","height"\:2},{"block"\:"minecraft\:grass_block","height"\:1}],"biome"\:"minecraft\:plains","features"\:false,"lakes"\:false}'
  fi

  if [[ ! -f "$b_dir/server.properties" ]]; then
    write_managed_text "$b_dir/server.properties" "accepts-transfers=false
allow-flight=false
allow-nether=true
broadcast-console-to-ops=true
broadcast-rcon-to-ops=false
difficulty=easy
enable-command-block=false
enable-jmx-monitoring=false
enable-query=false
enable-rcon=false
enable-status=true
enforce-secure-profile=false
enforce-whitelist=false
entity-broadcast-range-percentage=100
force-gamemode=false
function-permission-level=2
gamemode=survival
generate-structures=true
generator-settings=$NODE_GEN
hardcore=false
hide-online-players=false
level-name=world
level-type=$NODE_LEVEL_TYPE
log-ips=true
max-chained-neighbor-updates=1000000
max-players=20
max-tick-time=60000
motd=MyHD2 $NODE_ROLE
network-compression-threshold=256
online-mode=false
op-permission-level=4
player-idle-timeout=0
prevent-proxy-connections=false
pvp=true
rate-limit=0
region-file-compression=deflate
require-resource-pack=false
server-ip=127.0.0.1
server-port=$NODE_PORT
simulation-distance=10
spawn-animals=true
spawn-monsters=true
spawn-npcs=true
spawn-protection=16
sync-chunk-writes=true
use-native-transport=true
view-distance=$NODE_VIEW
white-list=false"
  else
    info "复用已有 $n/server.properties"
  fi

  GAME_CFG="$b_dir/plugins/HD2Game/config.yml"
  if [[ ! -f "$GAME_CFG" ]]; then
    write_managed_text "$GAME_CFG" "# HD2Game configuration (MyHD2)
server:
  id: $n
  role: $NODE_ROLE

control:
  secret: \"$CTL_SECRET\"
  proxyPort: $CONTROL_PROXY_PORT
  workerPort: $CONTROL_GAME_PORT

mission:
  platformY: 100"
  fi

  NV_CFG="$b_dir/config/neovelocity-common.toml"
  if [[ ! -f "$NV_CFG" ]]; then
    write_managed_text "$NV_CFG" "[forwarding]
    forwarding-secret = \"$FWD_SECRET\"
    forwarding-secret-type = \"IN_LINE\"

[compatibility]
    login-custom-packet-catchall = true"
  fi

  PAPER_GLOBAL="$b_dir/paper-config/paper-global.yml"
  if [[ ! -f "$PAPER_GLOBAL" ]]; then
    write_managed_text "$PAPER_GLOBAL" "_version: 29
chunk-loading-advanced:
  auto-config-send-distance: true
  player-max-concurrent-chunk-generates: 0
  player-max-concurrent-chunk-loads: 0
chunk-loading-basic:
  player-max-chunk-generate-rate: -1.0
  player-max-chunk-load-rate: 100.0
  player-max-chunk-send-rate: 75.0
collisions:
  enable-player-collisions: true
  send-full-pos-for-hard-colliding-entities: true
misc:
  fix-entity-position-desync: true
  load-permissions-yml-before-plugins: true
  max-joins-per-tick: 5
packet-limiter:
  all-packets:
    action: KICK
    interval: 7.0
    max-packet-rate: 8192.0
  kick-message: <red><lang:disconnect.exceeded_packet_rate>
  overrides:
    ServerboundPlaceRecipePacket:
      action: DROP
      interval: 4.0
      max-packet-rate: 5.0
proxies:
  bungee-cord:
    online-mode: true
  proxy-protocol: false
  velocity:
    enabled: true
    online-mode: true
    secret: $FWD_SECRET"
  fi

  CORE_TOML="$b_dir/config/hd2core-common.toml"
  if [[ ! -f "$CORE_TOML" ]]; then
    write_managed_text "$CORE_TOML" "[protocol]
    disconnectOnMismatch = true
    logSuccessfulHandshake = true"
  fi

  PHYS_TOML="$b_dir/config/hd2enemies-physics.toml"
  if [[ ! -f "$PHYS_TOML" ]]; then
    write_managed_text "$PHYS_TOML" "backend = \"articulated\"
meshHitEnabled = true
ordinaryMeshEnabled = true
autoTakeover = true"
  fi

  MISSION_TOML="$b_dir/config/hd2mission-common.toml"
  if [[ ! -f "$MISSION_TOML" ]]; then
    write_managed_text "$MISSION_TOML" "enableDive = true

[life]
    enabled = true
    baseReinforcements = 5
    reinforcementsPerPlayer = 1
    emergencyAutoReinforce = true
    autoReinforceDelayTicks = 60
    maxPendingReinforces = 4
    spawnProtectionTicks = 60
    wipeConfirmDelayTicks = 40
    podTimeoutTicks = 600
    podSpawnAltitude = 60.0
    safeLandingAttempts = 24
    supplyReplenishDelayTicks = 1800

[fieldMedic]
    enabled = true
    capacity = 4
    windupTicks = 8
    effectTicks = 70
    recoveryTicks = 6
    cooldownTicks = 60
    reinforceCount = 4
    diveCancelsWindup = true

[orbit]
    nearbyThresholdKm = 50.0
    samePlanetMinMs = 4500
    samePlanetMaxMs = 11500
    warpDurationMs = 9000
    cameraShakeScale = 1.0
    useLegacyBoardingCopy = false"
  fi

  SUPPLY_TOML="$b_dir/config/hd2mission-supply.toml"
  if [[ ! -f "$SUPPLY_TOML" ]]; then
    write_managed_text "$SUPPLY_TOML" "[supply]
    enabled = true
    refundFailedDelivery = true
    teamCooldownTicks = 1600
    stimChargesPerBox = 2
    podHealth = 300
    podArmor = 0.5"
  fi

  SABLE_TOML="$b_dir/config/sable-common.toml"
  if [[ ! -f "$SABLE_TOML" ]]; then
    write_managed_text "$SABLE_TOML" "disable_udp_pipeline = true
attempt_udp_networking = false"
  else
    sed -i -E 's/^disable_udp_pipeline[[:space:]]*=.*/disable_udp_pipeline = true/; s/^attempt_udp_networking[[:space:]]*=.*/attempt_udp_networking = false/' "$SABLE_TOML"
    grep -qE '^disable_udp_pipeline[[:space:]]*=' "$SABLE_TOML" || printf 'disable_udp_pipeline = true\n' >> "$SABLE_TOML"
    grep -qE '^attempt_udp_networking[[:space:]]*=' "$SABLE_TOML" || printf 'attempt_udp_networking = false\n' >> "$SABLE_TOML"
  fi

  cat > "$b_dir/start-$n.sh" <<NODESTARTEOF
#!/usr/bin/env bash
cd "\$(dirname "\$0")"
JAVA_BIN="\${JAVA_HOME:+\$JAVA_HOME/bin/java}"
if [ ! -x "\$JAVA_BIN" ]; then JAVA_BIN="$JAVA_EXE"; fi
exec "\$JAVA_BIN" -Xms2G -Xmx4G -Dfile.encoding=UTF-8 -Dhd2enemies.combat=true -Dmyhd2.bedrock.production=true -Dmyhd2.bedrock.combat=true -Dmyhd2.bedrock.low=true -Dmyhd2.bedrock.node=$n -jar youer-1.21.1-9fc7b42a-server.jar nogui
NODESTARTEOF
  chmod +x "$b_dir/start-$n.sh"
done

# --- bedrock-gateway ---
HAS_BEDROCK=0
for n in "${NODES[@]}"; do
  if [[ "$n" == "bedrock-gateway" ]]; then HAS_BEDROCK=1; fi
done
if [[ $HAS_BEDROCK -eq 1 ]]; then
  mkdir -p "$TARGET_DIR/bedrock-gateway"
  cat > "$TARGET_DIR/bedrock-gateway/start-bedrock-gateway.sh" <<BGEOF
#!/usr/bin/env bash
cd "\$(dirname "\$0")"
JAVA_BIN="\${JAVA_HOME:+\$JAVA_HOME/bin/java}"
if [ ! -x "\$JAVA_BIN" ]; then JAVA_BIN="$JAVA_EXE"; fi
exec "\$JAVA_BIN" -Xms256M -Xmx512M -Dfile.encoding=UTF-8 -jar ViaProxy-3.5.1.jar cli
BGEOF
  chmod +x "$TARGET_DIR/bedrock-gateway/start-bedrock-gateway.sh"
fi

# --- 一键启动脚本 start-all.sh ---
cat > "$TARGET_DIR/start-all.sh" <<ALLEOF
#!/usr/bin/env bash
# MyHD2 服务端一键启动器
cd "\$(dirname "\$0")" || exit 1
mkdir -p logs

port_open() {
  (exec 3<>"/dev/tcp/127.0.0.1/\$1") 2>/dev/null || return 1
  exec 3>&- 3<&- 2>/dev/null || true
  return 0
}

wait_port() {
  local port="\$1" max="\$2" i
  for ((i = 0; i < max; i++)); do
    if port_open "\$port"; then return 0; fi
    sleep 1
  done
  return 1
}

echo "========================================"
echo "  MyHD2 服务端一键启动器"
echo "========================================"

MYSQL_DIR="$TARGET_DIR/mysql"
EFFECTIVE_DB_PORT="$DB_PORT"

$( if [[ $HAS_PROXY -eq 1 ]]; then cat <<'N0'
# 1. 专用 MySQL
if [ -x "\$MYSQL_DIR/start-mysql.sh" ]; then
  if port_open "\$EFFECTIVE_DB_PORT"; then
    echo "[跳过] 专用 MySQL 数据库 \$EFFECTIVE_DB_PORT 已在运行。"
  else
    echo "[启动] 专用 MySQL 数据库 127.0.0.1:\$EFFECTIVE_DB_PORT ..."
    nohup bash "\$MYSQL_DIR/start-mysql.sh" > logs/mysql.log 2>&1 &
    echo "[等待] 等待 MySQL 端口 \$EFFECTIVE_DB_PORT 就绪，最多 60 秒..."
    if wait_port "\$EFFECTIVE_DB_PORT" 60; then
      echo "[就绪] MySQL \$EFFECTIVE_DB_PORT 已就绪。"
    else
      echo "[警告] 等待 MySQL \$EFFECTIVE_DB_PORT 超时，请检查 logs/mysql.log！"
    fi
  fi
fi
N0
fi )

$( if [[ "${NODES[*]}" == *"destroyer"* ]]; then cat <<'N1'
# 2. Destroyer
if port_open DESTROYER_PORT_VALUE; then
  echo "[跳过] Destroyer DESTROYER_PORT_VALUE 已在运行。"
else
  echo "[启动] Destroyer 舰桥节点..."
  (cd destroyer && nohup bash start-destroyer.sh > ../logs/destroyer.log 2>&1 &)
fi
N1
fi )

$( if [[ "${NODES[*]}" == *"worker-01"* ]]; then cat <<'N2'
# 3. Worker-01
if port_open WORKER_PORT_VALUE; then
  echo "[跳过] Worker-01 WORKER_PORT_VALUE 已在运行。"
else
  echo "[启动] Worker-01 任务节点..."
  (cd worker-01 && nohup bash start-worker-01.sh > ../logs/worker-01.log 2>&1 &)
fi
N2
fi )

sleep 3

$( if [[ $HAS_PROXY -eq 1 ]]; then cat <<'N3'
# 4. Velocity Proxy
if port_open PROXY_PORT_VALUE; then
  echo "[跳过] Velocity PROXY_PORT_VALUE 已在运行。"
else
  echo "[启动] Velocity 代理节点..."
  (cd proxy && nohup bash start-proxy.sh > ../logs/proxy.log 2>&1 &)
fi
N3
fi )

$( if [[ $HAS_BEDROCK -eq 1 ]]; then cat <<'N4'
# 5. Bedrock Gateway
echo "[启动] Bedrock Gateway 基岩网关..."
(cd bedrock-gateway && nohup bash start-bedrock-gateway.sh > ../logs/bedrock-gateway.log 2>&1 &)
N4
fi )

echo ""
echo "[就绪] Java 客户端连接地址: 127.0.0.1:PROXY_PORT_VALUE"
echo "[日志] 各节点日志位于 logs/ 目录，可用 tail -f logs/proxy.log 查看"
echo "[提示] 首次启动前请确认各节点目录下 eula.txt 中已设置 eula=true，且 Velocity 日志输出 database enabled=true。"
ALLEOF

# 端口常量替换（内部 heredoc 不展开变量，由 sed 统一注入实际端口）
sed_inplace \
  -e "s/DESTROYER_PORT_VALUE/$DESTROYER_PORT/g" \
  -e "s/WORKER_PORT_VALUE/$WORKER_PORT/g" \
  -e "s/PROXY_PORT_VALUE/$PROXY_PORT/g" \
  "$TARGET_DIR/start-all.sh"
chmod +x "$TARGET_DIR/start-all.sh"

# --- 枪包安装 ---
GUN_COUNT=0
if [[ -n "$GUNPACK_PATH" && -e "$GUNPACK_PATH" ]]; then
  for n in destroyer worker-01; do
    HAS_NODE=0
    for m in "${NODES[@]}"; do
      if [[ "$m" == "$n" ]]; then HAS_NODE=1; fi
    done
    if [[ $HAS_NODE -eq 0 ]]; then continue; fi
    t_dir="$TARGET_DIR/$n/tacz"
    mkdir -p "$t_dir"
    if [[ -d "$GUNPACK_PATH" ]]; then
      name="$(basename "$GUNPACK_PATH")"
      rm -rf "$t_dir/$name"
      cp -r "$GUNPACK_PATH" "$t_dir/$name"
      ok "已安装枪包 [$name] -> $t_dir"
      GUN_COUNT=$((GUN_COUNT + 1))
    elif [[ -f "$GUNPACK_PATH" && "$GUNPACK_PATH" == *.zip ]]; then
      cp -f "$GUNPACK_PATH" "$t_dir/"
      ok "已安装枪包 [$(basename "$GUNPACK_PATH")] -> $t_dir"
      GUN_COUNT=$((GUN_COUNT + 1))
    fi
  done
elif [[ -n "$GUNPACK_PATH" ]]; then
  warn "未找到指定的枪包路径: $GUNPACK_PATH"
fi

# --- online-mode 交互 ---
if [[ $NO_PROMPT -eq 0 && $HAS_PROXY -eq 1 ]]; then
  read -r -p "是否开启正版验证 (online-mode)？开启后仅允许 Mojang 正版账号登录 [y/N]: " ASK_ONLINE
  if [[ "$ASK_ONLINE" =~ ^([Yy]|[Yy][Ee][Ss]|是)$ ]]; then
    ONLINE_MODE=1
    if [[ -f "$TARGET_DIR/proxy/velocity.toml" ]]; then
      sed_inplace 's/^online-mode = .*/online-mode = true/' "$TARGET_DIR/proxy/velocity.toml"
    fi
    sed_inplace 's/-Dmyhd2\.bedrock\.allowOfflineJava=true/-Dmyhd2.bedrock.allowOfflineJava=false/' "$TARGET_DIR/proxy/start-proxy.sh"
    ok "已开启正版验证 (proxy/velocity.toml: online-mode = true；后端节点保持 modern 转发)。"
  else
    info "正版验证已关闭 (online-mode = false)，如需开启可随时修改 proxy/velocity.toml。"
  fi
fi

# ============================================================
# 第三步：写安装状态文件
# ============================================================
INSTALLED_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
{
  echo "{"
  echo "    \"product\":  \"MyHD2\","
  echo "    \"releaseVersion\":  \"$RELEASE_VER\","
  echo "    \"mode\":  \"server\","
  echo "    \"installedUtc\":  \"$INSTALLED_UTC\","
  echo "    \"lastBackupDir\":  \"$BACKUP_DIR\","
  echo "    \"managedFiles\":  {"
  cat "$STATE_FILE.body"
  echo "    }"
  echo "}"
} > "$STATE_FILE"
rm -f "$STATE_FILE.body"

# ============================================================
# 完成摘要
# ============================================================
show_credits
echo "===================================="
ok "服务端安装完成: $TARGET_DIR"
ok "一键启动: bash $TARGET_DIR/start-all.sh"
if [[ $ONLINE_MODE -eq 1 ]]; then
  echo "  正版验证: 已开启 (online-mode = true)"
else
  echo "  正版验证: 未开启 (online-mode = false)"
fi
if [[ $DB_ENABLED -eq 1 && $DB_MANAGED -eq 1 ]]; then
  echo "  数据库已配置: 专用 MySQL 127.0.0.1:$DB_PORT (库: $DB_NAME)"
elif [[ $DB_ENABLED -eq 1 ]]; then
  echo "  数据库已配置: 外部 MySQL $DB_HOST:$DB_PORT (库: $DB_NAME)"
else
  warn "数据库状态: 未启用（降级模式，可在 proxy/plugins/hd2proxy/config.yml 中开启）"
fi

# --- 手动获取项提示 ---
if [[ $GUN_COUNT -le 0 || -z "$STAGED_GECKOMESH" ]]; then
  echo "------------------------------------"
  warn "以下第三方组件未自动安装，请前往官方页面手动下载："
  if [[ $GUN_COUNT -le 0 ]]; then
    echo "  1. 绝地潜兵枪包 ([TaCZ] Helldivers: Escalation of Freedom，作者: zeta2002 / Alumite / Rhodes_koei / RABasya) —— 尚未安装"
    echo "     官方下载: ${PROTO}//${HOST_CURSEFORGE}/minecraft/customization/tacz-helldivers-escalation-of-freedom"
    echo "     安装方式: 放入各节点 tacz/ 目录，或重新运行脚本并输入枪包文件夹 / .zip 路径"
  fi
  if [[ -z "$STAGED_GECKOMESH" ]]; then
    echo "  2. 壁虎网 (GeckoMesh) —— 尚未安装"
    echo "     官方下载: ${PROTO}//${HOST_CURSEFORGE}/minecraft/mc-mods/geckomesh"
    echo "     安装方式: 将 JAR 放入 mods/ 目录，或通过 MYHD2_GUNPACK_PATH 之外的本地依赖目录导入"
  fi
  echo "------------------------------------"
fi

echo ""
echo "===================================="
echo "  服务端已安装完毕！"
echo "  安装目录: $TARGET_DIR"
echo "  一键启动: bash $TARGET_DIR/start-all.sh"
echo "  增量校验: ./install.sh verify $TARGET_DIR"
echo "  版本回退: ./install.sh rollback $TARGET_DIR"
echo "===================================="
