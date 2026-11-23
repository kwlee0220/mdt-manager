#!/bin/bash
# 주어진 mdt-manager 이미지와 MDT 인스턴스(모델) 폴더들로, 그 인스턴스들이 등록된 mdt-manager를
# docker compose로 띄우는 폴더를 만든다.
#
# 만들어지는 폴더:
#   docker-compose.yml   mdt-postgres, mdt-manager, mdt-seed(등록 전용) 세 서비스
#   .env                 MDT_HOST(직접 채운다), POSTGRES_PASSWORD(무작위로 만든다). 권한 600
#   init-db.sql          mdt 사용자·DB 생성 (템플릿에서 복사)
#   mdt-manager-data/    config/(템플릿에서 복사), instances/, logs/
#   seed/                등록 전용 이미지의 빌드 컨텍스트 (모델, instances.txt, 등록 스크립트)
#   secrets/             모델의 env.file 이 있을 때만. seed 컨테이너에 읽기 전용으로 붙인다
#   README.md            실행 방법
#   (--save) <이름>-images-<태그>.tar.gz, load_images.sh   다른 서버로 옮길 때
#
# 사용법:
#   make_mdt_compose.sh -i <mdt-manager 이미지> -o <출력 폴더> [옵션] <인스턴스> [<인스턴스> ...]
#
#   <인스턴스>   [<id>=]<모델 폴더>[:<포트>]
#                id 를 생략하면 폴더 이름, 포트를 생략하면 모델 config.json 의 "port" 를 쓴다.
#                모델 폴더에는 model.json 이 있어야 한다.
#
# 옵션:
#   -i, --image <이미지>      mdt-manager 이미지 (예: mdt-manager:1.7.3). 이 머신에 있어야 한다
#   -o, --output <폴더>       만들 폴더. 없거나 비어 있어야 한다
#   -n, --name <이름>         compose 프로젝트 이름 (기본: 출력 폴더 이름)
#   -t, --template <폴더>     init-db.sql 과 mdt-manager-data/config/ 를 가져올 폴더
#                             (기본: $MDT_HOME/docker-compose, MDT_HOME 기본값 ~/mdt)
#       --host <주소>         .env 의 MDT_HOST 를 채운다 (트윈과 관리자가 외부에 알리는 주소)
#       --save                seed 이미지를 만들고, 두 이미지를 tar.gz 로 저장하고 load_images.sh 를 만든다
#   -h, --help                도움말
#
# 예:
#   make_mdt_compose.sh -i mdt-manager:1.7.3 -o ~/mdt/share/gshinsung-lifter \
#       ~/mdt/models/GShinSung/Lifter:19146 ~/mdt/models/JNEWorks/Workpiece
set -euo pipefail

usage() { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "오류: $*" >&2; exit 1; }

IMAGE=""; OUTPUT=""; NAME=""; HOST=""; SAVE=false
TEMPLATE="${MDT_HOME:-$HOME/mdt}/docker-compose"
SPECS=()
while [ $# -gt 0 ]; do
    case "$1" in
        -i|--image)    [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; IMAGE="$2"; shift 2 ;;
        -o|--output)   [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; OUTPUT="$2"; shift 2 ;;
        -n|--name)     [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; NAME="$2"; shift 2 ;;
        -t|--template) [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; TEMPLATE="$2"; shift 2 ;;
        --host)        [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; HOST="$2"; shift 2 ;;
        --save)        SAVE=true; shift ;;
        -h|--help)     usage; exit 0 ;;
        --)            shift; SPECS+=("$@"); break ;;
        -*)            die "알 수 없는 옵션: $1 ('$0 --help' 참고)" ;;
        *)             SPECS+=("$1"); shift ;;
    esac
done

# ---------------------------------------------------------------------------------
# 입력 검사
# ---------------------------------------------------------------------------------
[ -n "$IMAGE" ]  || die "mdt-manager 이미지를 -i 로 지정하세요 (예: -i mdt-manager:1.7.3)."
[ -n "$OUTPUT" ] || die "출력 폴더를 -o 로 지정하세요."
[ ${#SPECS[@]} -gt 0 ] || die "인스턴스 폴더를 하나 이상 지정하세요."
for cmd in docker python3 rsync; do
    command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' 명령이 없습니다."
done
docker image inspect "$IMAGE" >/dev/null 2>&1 || die "이미지가 없습니다: $IMAGE"

case "$IMAGE" in
    *:*) TAG="${IMAGE##*:}" ;;
    *)   TAG="latest" ;;
esac

[ -f "$TEMPLATE/init-db.sql" ] || die "템플릿에 init-db.sql 이 없습니다: $TEMPLATE"
[ -d "$TEMPLATE/mdt-manager-data/config" ] || die "템플릿에 mdt-manager-data/config 가 없습니다: $TEMPLATE"
[ -f "$TEMPLATE/mdt-manager-data/config/application.yml" ] \
    || die "템플릿 설정에 application.yml 이 없습니다: $TEMPLATE/mdt-manager-data/config"

if [ -e "$OUTPUT" ] && [ -n "$(ls -A "$OUTPUT" 2>/dev/null)" ]; then
    die "출력 폴더가 비어 있지 않습니다: $OUTPUT (기존 폴더를 덮어쓰지 않습니다)"
fi
NAME="${NAME:-$(basename "$OUTPUT")}"
# compose 프로젝트·이미지 이름에 쓸 수 있는 형태: 소문자, 숫자, '-', '_'
[[ "$NAME" =~ ^[a-z0-9][a-z0-9_-]*$ ]] \
    || die "이름은 소문자·숫자·'-'·'_' 로만 지어야 합니다: '$NAME' (-n 으로 지정)"

# 인스턴스 목록: IDS[i], DIRS[i], PORTS[i]
IDS=(); DIRS=(); PORTS=()
for spec in "${SPECS[@]}"; do
    id=""; rest="$spec"
    if [[ "$rest" == *=* ]]; then id="${rest%%=*}"; rest="${rest#*=}"; fi
    port=""
    if [[ "$rest" =~ ^(.*):([0-9]+)$ ]]; then rest="${BASH_REMATCH[1]}"; port="${BASH_REMATCH[2]}"; fi
    dir="${rest%/}"
    [ -d "$dir" ] || die "인스턴스 폴더가 없습니다: $dir"
    [ -f "$dir/model.json" ] || die "model.json 이 없습니다: $dir"
    id="${id:-$(basename "$dir")}"
    [[ "$id" =~ ^[A-Za-z0-9._-]+$ ]] || die "인스턴스 id 는 영문자·숫자·'.'·'_'·'-' 로만 지어야 합니다: '$id'"
    if [ -z "$port" ] && [ -f "$dir/config.json" ]; then
        port=$(python3 -I -c 'import json,sys
p = json.load(open(sys.argv[1], encoding="utf-8")).get("port")
print(p if isinstance(p, int) else "")' "$dir/config.json")
    fi
    [ -n "$port" ] || die "인스턴스 '$id'의 포트를 알 수 없습니다. '$dir:<포트>' 로 주거나 config.json 에 \"port\" 를 넣으세요."
    { [ "$port" -ge 1024 ] && [ "$port" -le 65535 ]; } || die "인스턴스 '$id'의 포트가 범위를 벗어났습니다: $port"
    [ "$port" -ne 12985 ] || die "인스턴스 '$id'의 포트 12985 는 mdt-manager 가 씁니다."
    for i in "${!IDS[@]}"; do
        [ "${IDS[$i]}" != "$id" ]     || die "인스턴스 id 가 겹칩니다: $id"
        [ "${PORTS[$i]}" != "$port" ] || die "포트가 겹칩니다: $port (${IDS[$i]}, $id)"
    done
    IDS+=("$id"); DIRS+=("$(cd "$dir" && pwd)"); PORTS+=("$port")
done

# 메모리 상한: 관리자 힙 1GB + 트윈마다 (힙 0.5GB + 힙 외 약 0.3GB) + 여유 1GB, GB 단위로 올림
N=${#IDS[@]}
MEM_GB=$(( (2 * 10 + N * 8 + 9) / 10 ))
SEED_IMAGE="mdt-seed-$NAME:$TAG"

# ---------------------------------------------------------------------------------
# 폴더 만들기
# ---------------------------------------------------------------------------------
mkdir -p "$OUTPUT"
OUT="$(cd "$OUTPUT" && pwd)"
echo "==> $OUT 을(를) 만든다 (인스턴스 ${N}개, 이미지 $IMAGE)"

mkdir -p "$OUT/mdt-manager-data/instances" "$OUT/mdt-manager-data/logs" "$OUT/seed/models"
# 설정에는 DB 비밀번호와 인증서가 들어 있다. 다른 사용자는 읽지 못하게 한다.
# 컨테이너 안의 관리자는 UID 1000 으로 읽으므로, 이 폴더의 소유자가 1000 이어야 한다(README 참고).
cp -rp "$TEMPLATE/mdt-manager-data/config" "$OUT/mdt-manager-data/config"
chmod -R go-rwx "$OUT/mdt-manager-data/config"
# init-db.sql 은 postgres 컨테이너가 UID 999 로 읽으므로 다른 사용자도 읽을 수 있어야 한다(644).
# 이 파일에도 mdt DB 사용자의 비밀번호가 들어 있다.
cp "$TEMPLATE/init-db.sql" "$OUT/init-db.sql"
chmod 644 "$OUT/init-db.sql"

# 모델: 링크는 실제 파일로, 가상환경·캐시·백업·env.file 은 빼고 복사한다. env.file 은 secrets/ 로 따로 둔다.
HAS_SECRETS=false
for i in "${!IDS[@]}"; do
    rsync -aL --exclude 'env.file' --exclude '.venv' --exclude '__pycache__' --exclude '*.bak*' \
          --exclude '*.code-workspace' "${DIRS[$i]}/" "$OUT/seed/models/${IDS[$i]}/"
    if [ -f "${DIRS[$i]}/env.file" ]; then
        mkdir -p "$OUT/secrets"; chmod 700 "$OUT/secrets"
        cp "${DIRS[$i]}/env.file" "$OUT/secrets/${IDS[$i]}.env"
        chmod 600 "$OUT/secrets/${IDS[$i]}.env"
        HAS_SECRETS=true
    fi
done

{
    echo "# 등록할 인스턴스. 한 줄에 '<id> <port>'. 모델은 models/<id>/ 에 있다."
    echo "# 포트는 docker-compose.yml 의 mdt-manager 포트 매핑에도 있어야 한다."
    for i in "${!IDS[@]}"; do echo "${IDS[$i]} ${PORTS[$i]}"; done
} > "$OUT/seed/instances.txt"

cat > "$OUT/seed/.dockerignore" <<'EOF'
**/env.file
**/.venv
**/__pycache__
**/*.bak*
**/*.code-workspace
EOF

cat > "$OUT/seed/Dockerfile.seed" <<'EOF'
# python3와 curl이 있는 mdt-manager 이미지를 기반으로 한다. 관리자와 같은 이미지를 쓴다.
ARG MANAGER_IMAGE
FROM ${MANAGER_IMAGE}

COPY --chown=mdt:mdt models/           /seed/models/
COPY --chown=mdt:mdt instances.txt     /seed/instances.txt
COPY --chown=mdt:mdt seed-instances.sh /seed/seed-instances.sh

# 관리자 JVM을 띄우지 않으므로 기반 이미지의 HEALTHCHECK를 끈다.
HEALTHCHECK NONE
ENTRYPOINT ["/usr/bin/tini", "--", "/bin/bash", "/seed/seed-instances.sh"]
CMD []
EOF

cat > "$OUT/seed/seed-instances.sh" <<'EOF'
#!/bin/bash
# instances.txt의 인스턴스를 mdt-manager에 등록한다. 이미 등록된 인스턴스(409)는 건너뛴다.
# /seed/secrets/<id>.env 가 있으면 등록할 모델에 env.file 로 넣는다.
set -euo pipefail

SEED_DIR="${SEED_DIR:-/seed}"
MANAGER_URL="${MANAGER_URL:-http://mdt-manager:12985/instance-manager}"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# add <id> [port]
add() {
    local id="$1" port="${2:-}"
    local src="$WORK/src/$id"

    if [ ! -d "$SEED_DIR/models/$id" ]; then
        echo "오류: 모델 디렉터리가 없습니다: $SEED_DIR/models/$id" >&2
        exit 1
    fi
    # 이미지 안의 모델은 그대로 두고 사본에 env.file을 넣는다.
    mkdir -p "$WORK/src"
    cp -r "$SEED_DIR/models/$id" "$src"
    if [ -f "$SEED_DIR/secrets/$id.env" ]; then
        cp "$SEED_DIR/secrets/$id.env" "$src/env.file"
    fi

    # 디렉터리의 내용을 zip 루트에 담는다(mdt add instance와 같은 형식).
    python3 -c 'import shutil, sys; shutil.make_archive(sys.argv[1], "zip", sys.argv[2])' "$WORK/$id" "$src"

    local args=(--form-string "id=$id" -F "bundle=@$WORK/$id.zip;type=application/zip")
    if [ -n "$port" ]; then
        args+=(--form-string "port=$port")
    fi
    local code
    code=$(curl -sS -o "$WORK/resp" -w '%{http_code}' -X POST "${args[@]}" "$MANAGER_URL/instances")
    case "$code" in
        201) echo "등록: $id" ;;
        409) echo "이미 등록됨, 건너뜀: $id" ;;
        *)   echo "등록 실패: $id (HTTP $code)" >&2
             cat "$WORK/resp" >&2
             exit 1 ;;
    esac
}

while read -r id port _ || [ -n "${id:-}" ]; do
    if [ -z "${id:-}" ] || [[ "$id" == \#* ]]; then
        continue
    fi
    add "$id" "${port:-}"
done < "$SEED_DIR/instances.txt"
EOF
chmod +x "$OUT/seed/seed-instances.sh"

# .env: compose 가 자동으로 읽는다. postgres 관리자 비밀번호는 이 폴더마다 새로 만든다
# (mdt-manager 는 init-db.sql 이 만드는 mdt 사용자로 접속하므로 이 비밀번호를 쓰지 않는다).
POSTGRES_PASSWORD=$(python3 -I -c 'import secrets; print(secrets.token_urlsafe(24))')
{
    echo "# 트윈과 관리자가 외부에 알리는 주소(이 서버의 IP). localhost 를 쓰면 다른 컴퓨터에서 트윈에 접속할 수 없다."
    echo "MDT_HOST=$HOST"
    echo "# postgres 관리자 비밀번호. 첫 기동 때 DB 볼륨에 기록되므로, 바꾸려면 'docker compose down -v' 후 다시 올린다."
    echo "POSTGRES_PASSWORD=$POSTGRES_PASSWORD"
} > "$OUT/.env"
chmod 600 "$OUT/.env"

# docker-compose.yml
{
    cat <<EOF
# mdt-manager 와 인스턴스 ${N}개(${IDS[*]})로 이루어진 MDT 체계. make_mdt_compose.sh 로 만들었다.
#
#   mdt-postgres   mdt-manager 의 DB (mdt 사용자·DB 는 init-db.sql 이 만든다)
#   mdt-manager    관리자. 인스턴스(트윈)는 이 컨테이너 안에서 별도 JVM 으로 실행된다.
#   mdt-seed       모델을 담은 등록 전용 이미지. mdt-manager 가 healthy 가 되면 한 번 실행되어 인스턴스를
#                  등록하고 끝난다. 이미 등록된 인스턴스는 건너뛴다. 이미지가 없으면 up 할 때 만든다.
#
# 실행: .env 의 MDT_HOST 를 채운 뒤  docker compose up -d

name: $NAME

services:
  mdt-manager:
    image: $IMAGE
    restart: unless-stopped
    # 관리자 힙 1GB + 트윈 ${N}개 × (힙 0.5GB [application.yml 의 executor.heapSize] + 힙 외 약 0.3GB) + 여유 1GB
    mem_limit: ${MEM_GB}g
    environment:
      - MDT_HOME=/mdt
      - JAVA_OPTS=-Xmx1g
      - MDT_HOST=\${MDT_HOST:?MDT_HOST must be set}
      - MDT_URL=http://\${MDT_HOST:?MDT_HOST must be set}:12985
      - POSTGRES_URL=jdbc:postgresql://mdt-postgres:5432
      - MQTT_BROKER_URL=tcp://\${MDT_HOST:?MDT_HOST must be set}:1883
    ports:
      # 관리자와 트윈은 MDT_HOST 와 이 포트로 자신의 주소를 알리므로 호스트 포트를 바꾸지 않는다.
      - "12985:12985"
      # 인스턴스 포트 (seed/instances.txt 와 같아야 한다)
EOF
    for i in "${!IDS[@]}"; do
        echo "      - \"${PORTS[$i]}:${PORTS[$i]}\"   # ${IDS[$i]}"
    done
    cat <<EOF
    volumes:
      - ./mdt-manager-data/config:/mdt/mdt-manager/config
      - ./mdt-manager-data/instances:/mdt/mdt-manager/instances
      - ./mdt-manager-data/logs:/mdt/mdt-manager/logs
    networks:
      - mdt-network
    depends_on:
      mdt-postgres:
        condition: service_healthy

  mdt-seed:
    image: $SEED_IMAGE
    build:
      context: ./seed
      dockerfile: Dockerfile.seed
      args:
        # seed 이미지는 관리자와 같은 mdt-manager 이미지를 기반으로 한다.
        MANAGER_IMAGE: $IMAGE
    environment:
      - MANAGER_URL=http://mdt-manager:12985/instance-manager
EOF
    if $HAS_SECRETS; then
        cat <<EOF
    # 모델의 env.file(인증 토큰 등). 이미지에는 넣지 않고 실행할 때 붙인다.
    volumes:
      - ./secrets:/seed/secrets:ro
EOF
    fi
    cat <<EOF
    networks:
      - mdt-network
    depends_on:
      mdt-manager:
        # mdt-manager 이미지의 HEALTHCHECK(GET /health)가 통과한 뒤 실행한다.
        condition: service_healthy
    restart: "no"

  mdt-postgres:
    image: postgres:16
    restart: always
    environment:
      POSTGRES_USER: postgres
      POSTGRES_PASSWORD: \${POSTGRES_PASSWORD:?POSTGRES_PASSWORD must be set}
      POSTGRES_DB: mdt_db
      PGDATA: /var/lib/postgresql/data/pgdata
    # 호스트에는 공개하지 않는다. 직접 접속하려면: docker compose exec mdt-postgres psql -U mdt -d mdt
    volumes:
      - postgres_data:/var/lib/postgresql/data
      - ./init-db.sql:/docker-entrypoint-initdb.d/init-db.sql:ro
    networks:
      - mdt-network
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U postgres"]
      interval: 10s
      timeout: 5s
      retries: 5

networks:
  mdt-network:
    driver: bridge

volumes:
  postgres_data:
    driver: local
EOF
} > "$OUT/docker-compose.yml"

# README.md
PORT_LIST=$(for i in "${!IDS[@]}"; do printf '%s(%s) ' "${PORTS[$i]}" "${IDS[$i]}"; done)
{
    cat <<EOF
# $NAME

mdt-manager(\`$IMAGE\`)와 인스턴스 ${N}개로 이루어진 MDT 체계를 Docker로 띄운다.

| 인스턴스 | 포트 |
| --- | --- |
EOF
    for i in "${!IDS[@]}"; do echo "| \`${IDS[$i]}\` | ${PORTS[$i]} |"; done
    cat <<EOF

\`docker compose up -d\` 한 번으로 DB 생성 → 관리자 기동 → 인스턴스 등록(\`mdt-seed\`) → 트윈 시작이 진행된다.
이미 등록된 인스턴스는 건너뛰므로 다시 \`up\` 해도 안전하다.

## 구성

| 파일·폴더 | 내용 |
| --- | --- |
| \`docker-compose.yml\` | \`mdt-postgres\`, \`mdt-manager\`, \`mdt-seed\` |
| \`.env\` | \`MDT_HOST\`, \`POSTGRES_PASSWORD\` (권한 600) |
| \`init-db.sql\` | DB 사용자·데이터베이스 생성 (postgres 첫 기동 때 실행). mdt DB 사용자의 비밀번호가 들어 있으며, postgres 컨테이너가 읽을 수 있게 권한 644로 둔다 |
| \`mdt-manager-data/config/\` | 관리자 설정. **DB 비밀번호와 인증서가 들어 있다** |
| \`mdt-manager-data/instances/\`, \`logs/\` | 트윈 파일과 관리자 로그 (실행 중 생성) |
| \`seed/\` | 등록 전용 이미지(\`$SEED_IMAGE\`)의 빌드 컨텍스트: 모델, \`instances.txt\`, 등록 스크립트 |
EOF
    if $HAS_SECRETS; then
        echo "| \`secrets/\` | 모델의 \`env.file\`(인증 토큰 등). 등록할 때만 쓰며 이미지에는 넣지 않는다 |"
    fi
    if $SAVE; then
        echo "| \`$NAME-images-$TAG.tar.gz\`, \`load_images.sh\` | 다른 서버로 옮길 때 쓰는 이미지 묶음과 불러오기 스크립트 |"
    fi
    cat <<EOF

## 실행

1. 포트 12985와 인스턴스 포트(${PORT_LIST% })가 비어 있어야 한다.
2. 컨테이너 안의 관리자와 seed는 UID/GID 1000으로 실행된다. 관리자는 \`mdt-manager-data/config\`(권한 700)를
   읽고 \`instances\`, \`logs\`에 쓴다. 이 폴더의 소유자가 1000이 아니면 \`sudo chown -R 1000:1000 mdt-manager-data\`.
EOF
    if $HAS_SECRETS; then
        echo "   \`secrets/\`(권한 700/600)도 seed가 읽으므로 같은 경우 \`sudo chown -R 1000:1000 secrets\`."
    fi
    cat <<EOF
    if $SAVE; then
        echo "3. 다른 서버라면 이미지를 불러온다: \`./load_images.sh\` (\`postgres:16\`은 Docker Hub에서 받는다)."
    else
        echo "3. \`$IMAGE\` 이미지가 있어야 한다. \`$SEED_IMAGE\`는 없으면 \`up\` 할 때 만든다."
    fi
    cat <<EOF
4. \`.env\`의 \`MDT_HOST\`를 이 서버의 IP 주소로 채운다.
5. \`docker compose up -d\`

## 확인

\`\`\`bash
docker compose ps -a --format '{{.Service}} {{.Status}}'   # mdt-seed 는 Exited (0) 이 정상
docker compose logs mdt-seed                               # 등록: <id> / 이미 등록됨, 건너뜀: <id>
curl -s http://localhost:12985/instance-manager/instances | python3 -m json.tool
\`\`\`

## 운영

| 작업 | 명령 |
| --- | --- |
| 중지 (등록 정보 유지) | \`docker compose down\` |
| 다시 시작 | \`docker compose up -d\` |
| 관리자 로그 | \`docker compose logs -f mdt-manager\` 또는 \`mdt-manager-data/logs/\` |
| 트윈 로그 | \`mdt-manager-data/instances/<id>/logs/\` |
| 처음 상태로 | \`docker compose down -v\` 후 \`rm -rf mdt-manager-data/instances/*\`, 그리고 \`docker compose up -d\` |
| 모델을 바꾼 뒤 | \`seed/models/<id>/\`를 바꾸고 \`docker compose build mdt-seed\`. 이미 등록된 인스턴스는 건너뛰므로, 다시 등록하려면 관리자에서 먼저 지운다 |
EOF
} > "$OUT/README.md"

# --save: seed 이미지를 만들고 두 이미지를 저장한다.
if $SAVE; then
    echo "==> seed 이미지를 만든다: $SEED_IMAGE"
    (cd "$OUT" && MDT_HOST="${HOST:-unused}" docker compose build mdt-seed)
    ARCHIVE="$NAME-images-$TAG.tar.gz"
    echo "==> 이미지를 저장한다: $ARCHIVE"
    docker save "$IMAGE" "$SEED_IMAGE" | gzip > "$OUT/$ARCHIVE"
    cat > "$OUT/load_images.sh" <<EOF
#!/bin/bash
# 이 폴더의 이미지 묶음($ARCHIVE)을 docker 에 불러온다. postgres:16 은 들어 있지 않으며
# docker compose up 때 Docker Hub 에서 받는다. 인터넷이 없는 서버라면 postgres:16 도 따로 옮겨 불러와야 한다.
set -euo pipefail
cd "\$(dirname "\$0")"
docker load -i "$ARCHIVE"
for img in "$IMAGE" "$SEED_IMAGE"; do
    if docker image inspect "\$img" >/dev/null 2>&1; then echo "    확인: \$img"
    else echo "경고: \$img 이미지가 없습니다." >&2; fi
done
EOF
    chmod +x "$OUT/load_images.sh"
fi

echo "==> 완료: $OUT"
echo "    인스턴스: $(for i in "${!IDS[@]}"; do printf '%s:%s ' "${IDS[$i]}" "${PORTS[$i]}"; done)"
if [ -z "$HOST" ]; then
    echo "    다음: $OUT/.env 의 MDT_HOST 를 채운 뒤  cd $OUT && docker compose up -d"
else
    echo "    다음: cd $OUT && docker compose up -d"
fi
if $HAS_SECRETS; then
    echo "    참고: 모델의 env.file 을 secrets/ 에 옮겼다(권한 600). 이 폴더를 다룰 때 주의한다."
fi
