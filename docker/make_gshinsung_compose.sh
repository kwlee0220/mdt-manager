#!/bin/bash
# GShinSung 사출 공정 MDT 체계(mdt-manager + mdt-workflow)를 docker compose로 띄우는 폴더를 만든다.
# 아래 INSTANCES 의 트윈을 mdt-manager 에, WORKFLOWS 의 워크플로우 모델을 mdt-workflow 에 자동 등록한다.
#
# 만들어지는 폴더:
#   docker-compose.yml   mdt-postgres, mdt-manager, mdt-workflow, mdt-seed(등록 전용) 네 서비스
#   .env                 MDT_HOST, MDT_AIRFLOW_URL, AIRFLOW_DAGS_DIR(직접 채운다), POSTGRES_PASSWORD(무작위). 권한 600
#   init-db.sql          mdt 사용자·DB 생성 (템플릿에서 복사)
#   mdt-manager-data/    config/(템플릿에서 복사), instances/, logs/
#   mdt-workflow-data/   config/(템플릿에서 복사, env.file 은 주소를 환경 변수에서 읽게 고친다), logs/
#   seed/                등록 전용 이미지의 빌드 컨텍스트 (모델, 워크플로우, instances.txt, 등록 스크립트)
#   secrets/             모델의 env.file 이 있을 때만. seed 컨테이너에 읽기 전용으로 붙인다
#   README.md            실행 방법
#   (--save) <이름>-images-<태그>.tar.gz, load_images.sh   다른 서버로 옮길 때
#
# Airflow 는 이 체계에 들어 있지 않다. 따로 띄운 Airflow 의 주소(MDT_AIRFLOW_URL)와, Airflow 가 DAG 폴더로 쓰는
# 호스트 폴더(AIRFLOW_DAGS_DIR)를 .env 에 넣는다. mdt-workflow 는 그 폴더에 DAG 파일을 쓴다.
#
# 사용법:
#   make_gshinsung_compose.sh -o <출력 폴더> [옵션]
#
# 옵션:
#   -i, --image <이미지>          mdt-manager 이미지 (기본: mdt-manager:$MDT_BUILD_VERSION). 이 머신에 있어야 한다
#   -w, --workflow-image <이미지> mdt-workflow 이미지 (기본: mdt-workflow:$MDT_BUILD_VERSION). 이 머신에 있어야 한다
#                                 MDT_BUILD_VERSION 이 없으면 둘 다 지정해야 한다
#   -o, --output <폴더>           만들 폴더. 없거나 비어 있어야 한다
#   -n, --name <이름>             compose 프로젝트 이름 (기본: 출력 폴더 이름)
#   -m, --models <폴더>           GShinSung 모델 폴더 (기본: $MDT_HOME/models/GShinSung, MDT_HOME 기본값 ~/mdt)
#   -t, --template <폴더>         init-db.sql, mdt-manager-data/config/, mdt-workflow-data/config/ 를 가져올 폴더
#                                 (기본: $MDT_HOME/docker-compose)
#       --host <주소>             .env 의 MDT_HOST 를 채운다 (트윈과 관리자가 외부에 알리는 주소)
#       --airflow-url <URL>       .env 의 MDT_AIRFLOW_URL (기본: --host 가 있으면 http://<주소>:8080)
#       --dags-dir <폴더>         .env 의 AIRFLOW_DAGS_DIR (Airflow 의 DAG 호스트 폴더, 기본: 비워 둠)
#       --save                    seed 이미지를 만들고, 세 이미지를 tar.gz 로 저장하고 load_images.sh 를 만든다
#   -h, --help                    도움말
#
# 예:
#   make_gshinsung_compose.sh -o ~/mdt/share/gshinsung \
#       --host 10.254.91.134 --dags-dir ~/mdt/airflow/dags
set -euo pipefail

usage() { sed -n '2,39p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "오류: $*" >&2; exit 1; }

# 등록할 트윈: '<id> <포트>'. 모델은 <모델 폴더>/<id>/ 에 있다.
INSTANCES=(
    "No1_LGH850M 19131"
    "No2_JSE_850ELIII 19132"
    "No3_IDE850EN 19133"
    "No4_WIZ_350E 19134"
    "No5_WIZ900PlusDC 19135"
    "No6_LGH_1800SE 19136"
    "No7_WIZ_1800X 19137"
    "No8_ID_1300HM 19138"
    "No9_LGH_1300HM 19139"
    "No10_tub 19140"
    "InjectionProcess 19130"
)
# 등록할 워크플로우 모델: <모델 폴더> 기준 상대 경로
WORKFLOWS=(
    "InjectionProcess/wf_injection_process_simulation.json"
)

MANAGER_PORT=12985
WORKFLOW_PORT=12989

IMAGE=""; WF_IMAGE=""; OUTPUT=""; NAME=""; HOST=""; AIRFLOW_URL=""; DAGS_DIR=""; SAVE=false
MODELS="${MDT_HOME:-$HOME/mdt}/models/GShinSung"
TEMPLATE="${MDT_HOME:-$HOME/mdt}/docker-compose"
while [ $# -gt 0 ]; do
    case "$1" in
        -i|--image)          [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; IMAGE="$2"; shift 2 ;;
        -w|--workflow-image) [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; WF_IMAGE="$2"; shift 2 ;;
        -o|--output)         [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; OUTPUT="$2"; shift 2 ;;
        -n|--name)           [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; NAME="$2"; shift 2 ;;
        -m|--models)         [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; MODELS="$2"; shift 2 ;;
        -t|--template)       [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; TEMPLATE="$2"; shift 2 ;;
        --host)              [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; HOST="$2"; shift 2 ;;
        --airflow-url)       [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; AIRFLOW_URL="$2"; shift 2 ;;
        --dags-dir)          [ $# -ge 2 ] || die "$1 에는 값이 필요합니다."; DAGS_DIR="$2"; shift 2 ;;
        --save)              SAVE=true; shift ;;
        -h|--help)           usage; exit 0 ;;
        *)                   die "알 수 없는 인자: $1 ('$0 --help' 참고)" ;;
    esac
done

# ---------------------------------------------------------------------------------
# 입력 검사
# ---------------------------------------------------------------------------------
# 이미지를 생략하면 MDT_BUILD_VERSION 태그를 쓴다.
if [ -n "${MDT_BUILD_VERSION:-}" ]; then
    IMAGE="${IMAGE:-mdt-manager:$MDT_BUILD_VERSION}"
    WF_IMAGE="${WF_IMAGE:-mdt-workflow:$MDT_BUILD_VERSION}"
fi
[ -n "$IMAGE" ]    || die "mdt-manager 이미지를 -i 로 지정하거나 MDT_BUILD_VERSION 을 설정하세요 (예: -i mdt-manager:1.7.3)."
[ -n "$WF_IMAGE" ] || die "mdt-workflow 이미지를 -w 로 지정하거나 MDT_BUILD_VERSION 을 설정하세요 (예: -w mdt-workflow:1.7.3)."
[ -n "$OUTPUT" ]   || die "출력 폴더를 -o 로 지정하세요."
for cmd in docker python3 rsync; do
    command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' 명령이 없습니다."
done
docker image inspect "$IMAGE" >/dev/null 2>&1    || die "이미지가 없습니다: $IMAGE"
docker image inspect "$WF_IMAGE" >/dev/null 2>&1 || die "이미지가 없습니다: $WF_IMAGE"

case "$IMAGE" in
    *:*) TAG="${IMAGE##*:}" ;;
    *)   TAG="latest" ;;
esac

[ -d "$MODELS" ] || die "모델 폴더가 없습니다: $MODELS (-m 으로 지정)"
MODELS="$(cd "$MODELS" && pwd)"
[ -f "$TEMPLATE/init-db.sql" ] || die "템플릿에 init-db.sql 이 없습니다: $TEMPLATE"
[ -f "$TEMPLATE/mdt-manager-data/config/application.yml" ] \
    || die "템플릿 설정에 application.yml 이 없습니다: $TEMPLATE/mdt-manager-data/config"
for f in application.properties env.file logback.xml; do
    [ -f "$TEMPLATE/mdt-workflow-data/config/$f" ] \
        || die "템플릿 설정에 $f 이 없습니다: $TEMPLATE/mdt-workflow-data/config"
done
if [ -n "$DAGS_DIR" ]; then
    [ -d "$DAGS_DIR" ] || die "DAG 폴더가 없습니다: $DAGS_DIR"
    DAGS_DIR="$(cd "$DAGS_DIR" && pwd)"
fi
if [ -z "$AIRFLOW_URL" ] && [ -n "$HOST" ]; then
    AIRFLOW_URL="http://$HOST:8080"
fi

if [ -e "$OUTPUT" ] && [ -n "$(ls -A "$OUTPUT" 2>/dev/null)" ]; then
    die "출력 폴더가 비어 있지 않습니다: $OUTPUT (기존 폴더를 덮어쓰지 않습니다)"
fi
NAME="${NAME:-$(basename "$OUTPUT")}"
# compose 프로젝트·이미지 이름에 쓸 수 있는 형태: 소문자, 숫자, '-', '_'
[[ "$NAME" =~ ^[a-z0-9][a-z0-9_-]*$ ]] \
    || die "이름은 소문자·숫자·'-'·'_' 로만 지어야 합니다: '$NAME' (-n 으로 지정)"

# 인스턴스 목록: IDS[i], DIRS[i], PORTS[i]
IDS=(); DIRS=(); PORTS=()
for spec in "${INSTANCES[@]}"; do
    read -r id port <<< "$spec"
    dir="$MODELS/$id"
    [ -f "$dir/model.json" ] || die "model.json 이 없습니다: $dir"
    { [ "$port" -ge 1024 ] && [ "$port" -le 65535 ]; } || die "인스턴스 '$id'의 포트가 범위를 벗어났습니다: $port"
    { [ "$port" -ne $MANAGER_PORT ] && [ "$port" -ne $WORKFLOW_PORT ]; } \
        || die "인스턴스 '$id'의 포트 $port 는 mdt-manager 나 mdt-workflow 가 씁니다."
    for i in "${!IDS[@]}"; do
        [ "${IDS[$i]}" != "$id" ]     || die "인스턴스 id 가 겹칩니다: $id"
        [ "${PORTS[$i]}" != "$port" ] || die "포트가 겹칩니다: $port (${IDS[$i]}, $id)"
    done
    IDS+=("$id"); DIRS+=("$dir"); PORTS+=("$port")
done

# 워크플로우 목록: WF_FILES[i](원본 경로), WF_IDS[i](모델 id), WF_NAMES[i](seed 안의 파일 이름)
WF_FILES=(); WF_IDS=(); WF_NAMES=()
for rel in "${WORKFLOWS[@]}"; do
    f="$MODELS/$rel"
    [ -f "$f" ] || die "워크플로우 모델 파일이 없습니다: $f"
    wf_id=$(python3 -I -c 'import json, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
print(m.get("id", "") if isinstance(m, dict) else "")' "$f") || die "워크플로우 모델이 JSON 이 아닙니다: $f"
    [ -n "$wf_id" ] || die "워크플로우 모델에 id 가 없습니다: $f"
    [[ "$wf_id" =~ ^[A-Za-z0-9._-]+$ ]] || die "워크플로우 id 는 영문자·숫자·'.'·'_'·'-' 로만 지어야 합니다: '$wf_id'"
    for i in "${!WF_IDS[@]}"; do
        [ "${WF_IDS[$i]}" != "$wf_id" ] || die "워크플로우 id 가 겹칩니다: $wf_id"
    done
    WF_FILES+=("$f"); WF_IDS+=("$wf_id"); WF_NAMES+=("$wf_id.json")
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
echo "==> $OUT 을(를) 만든다 (인스턴스 ${N}개, 워크플로우 ${#WF_IDS[@]}개)"

mkdir -p "$OUT/mdt-manager-data/instances" "$OUT/mdt-manager-data/logs" \
         "$OUT/mdt-workflow-data/logs" "$OUT/seed/models" "$OUT/seed/workflows"
# 설정에는 DB 비밀번호와 인증서, Airflow 계정이 들어 있다. 다른 사용자는 읽지 못하게 한다.
# 컨테이너 안의 관리자·워크플로우 관리자는 UID 1000 으로 읽으므로, 이 폴더의 소유자가 1000 이어야 한다(README 참고).
cp -rp "$TEMPLATE/mdt-manager-data/config" "$OUT/mdt-manager-data/config"
chmod -R go-rwx "$OUT/mdt-manager-data/config"
cp -rp "$TEMPLATE/mdt-workflow-data/config" "$OUT/mdt-workflow-data/config"
# env.file 은 컨테이너 환경 변수보다 앞서 적용되므로, 주소들은 compose 가 넘기는 환경 변수에서 읽게 한다.
# 나머지 줄(Airflow 계정 등)은 템플릿 그대로 둔다.
python3 -I - "$OUT/mdt-workflow-data/config/env.file" <<'PYEOF'
import re, sys
path = sys.argv[1]
fixed = {
    "MDT_HOST": "${env:MDT_HOST}",
    "MDT_URL": "${env:MDT_URL}",
    "POSTGRES_URL": "${env:POSTGRES_URL}",
    "AIRFLOW_URL": "${env:AIRFLOW_URL}",
}
lines, seen = [], set()
with open(path, encoding="utf-8") as src:
    for line in src.read().splitlines():
        m = re.match(r"\s*([A-Za-z_][A-Za-z0-9_]*)\s*=", line)
        if m and m.group(1) in fixed:
            key = m.group(1)
            seen.add(key)
            line = f"{key}={fixed[key]}"
        lines.append(line)
lines += [f"{k}={v}" for k, v in fixed.items() if k not in seen]
with open(path, "w", encoding="utf-8") as dst:
    dst.write("\n".join(lines) + "\n")
PYEOF
chmod -R go-rwx "$OUT/mdt-workflow-data/config"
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
for i in "${!WF_IDS[@]}"; do
    cp "${WF_FILES[$i]}" "$OUT/seed/workflows/${WF_NAMES[$i]}"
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

COPY --chown=mdt:mdt models/        /seed/models/
COPY --chown=mdt:mdt workflows/     /seed/workflows/
COPY --chown=mdt:mdt instances.txt  /seed/instances.txt
COPY --chown=mdt:mdt seed.sh        /seed/seed.sh

# 관리자 JVM을 띄우지 않으므로 기반 이미지의 HEALTHCHECK를 끈다.
HEALTHCHECK NONE
ENTRYPOINT ["/usr/bin/tini", "--", "/bin/bash", "/seed/seed.sh"]
CMD []
EOF

cat > "$OUT/seed/seed.sh" <<'EOF'
#!/bin/bash
# instances.txt 의 인스턴스를 mdt-manager 에, workflows/*.json 의 워크플로우 모델을 mdt-workflow 에 등록한다.
# 이미 등록된 것(409)은 건너뛴다. /seed/secrets/<id>.env 가 있으면 등록할 모델에 env.file 로 넣는다.
set -euo pipefail

SEED_DIR="${SEED_DIR:-/seed}"
MANAGER_URL="${MANAGER_URL:-http://mdt-manager:12985/instance-manager}"
WORKFLOW_URL="${WORKFLOW_URL:-http://mdt-workflow:12989/workflow-manager}"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# add_instance <id> [port]
add_instance() {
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
        201) echo "인스턴스 등록: $id" ;;
        409) echo "인스턴스 이미 등록됨, 건너뜀: $id" ;;
        *)   echo "인스턴스 등록 실패: $id (HTTP $code)" >&2
             cat "$WORK/resp" >&2
             exit 1 ;;
    esac
}

# add_workflow <워크플로우 모델 파일>
add_workflow() {
    local file="$1" code
    code=$(curl -sS -o "$WORK/resp" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
                --data-binary "@$file" "$WORKFLOW_URL/models")
    case "$code" in
        201) echo "워크플로우 등록: $(basename "$file" .json)" ;;
        409) echo "워크플로우 이미 등록됨, 건너뜀: $(basename "$file" .json)" ;;
        *)   echo "워크플로우 등록 실패: $file (HTTP $code)" >&2
             cat "$WORK/resp" >&2
             exit 1 ;;
    esac
}

while read -r id port _ || [ -n "${id:-}" ]; do
    if [ -z "${id:-}" ] || [[ "$id" == \#* ]]; then
        continue
    fi
    add_instance "$id" "${port:-}"
done < "$SEED_DIR/instances.txt"

shopt -s nullglob
for f in "$SEED_DIR"/workflows/*.json; do
    add_workflow "$f"
done
EOF
chmod +x "$OUT/seed/seed.sh"

# .env: compose 가 자동으로 읽는다. postgres 관리자 비밀번호는 이 폴더마다 새로 만든다
# (mdt-manager·mdt-workflow 는 init-db.sql 이 만드는 mdt 사용자로 접속하므로 이 비밀번호를 쓰지 않는다).
POSTGRES_PASSWORD=$(python3 -I -c 'import secrets; print(secrets.token_urlsafe(24))')
{
    echo "# 트윈과 관리자가 외부에 알리는 주소(이 서버의 IP). localhost 를 쓰면 다른 컴퓨터나 Airflow 에서 접속할 수 없다."
    echo "MDT_HOST=$HOST"
    echo "# 따로 띄운 Airflow 의 주소 (예: http://<MDT_HOST>:8080). 컨테이너 안에서 닿아야 하므로 localhost 는 안 된다."
    echo "# (~/mdt/.mdtrc 가 셸에 내보내는 AIRFLOW_URL 과 섞이지 않도록 이름을 따로 둔다)"
    echo "MDT_AIRFLOW_URL=$AIRFLOW_URL"
    echo "# Airflow 가 DAG 폴더(/opt/airflow/dags)로 마운트한 호스트 폴더. mdt-workflow 가 여기에 DAG 파일을 쓴다."
    echo "AIRFLOW_DAGS_DIR=$DAGS_DIR"
    echo "# postgres 관리자 비밀번호. 첫 기동 때 DB 볼륨에 기록되므로, 바꾸려면 'docker compose down -v' 후 다시 올린다."
    echo "POSTGRES_PASSWORD=$POSTGRES_PASSWORD"
} > "$OUT/.env"
chmod 600 "$OUT/.env"

# docker-compose.yml
{
    cat <<EOF
# GShinSung 사출 공정 MDT 체계: mdt-manager(인스턴스 ${N}개), mdt-workflow(워크플로우 ${#WF_IDS[@]}개).
# make_gshinsung_compose.sh 로 만들었다.
#
#   mdt-postgres   mdt-manager·mdt-workflow 의 DB (mdt 사용자·DB 는 init-db.sql 이 만든다)
#   mdt-manager    관리자. 인스턴스(트윈)는 이 컨테이너 안에서 별도 JVM 으로 실행된다.
#   mdt-workflow   워크플로우 관리자. 워크플로우 모델을 Airflow DAG 로 만들어 AIRFLOW_DAGS_DIR 에 쓰고,
#                  MDT_AIRFLOW_URL 의 Airflow 로 실행한다. Airflow 는 이 체계에 들어 있지 않다.
#   mdt-seed       모델과 워크플로우를 담은 등록 전용 이미지. mdt-manager 와 mdt-workflow 가 healthy 가 되면
#                  한 번 실행되어 인스턴스와 워크플로우 모델을 등록하고 끝난다. 이미 등록된 것은 건너뛴다.
#                  이미지가 없으면 up 할 때 만든다.
#
# 실행: .env 의 MDT_HOST, MDT_AIRFLOW_URL, AIRFLOW_DAGS_DIR 를 채운 뒤  docker compose up -d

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
      - MDT_URL=http://\${MDT_HOST:?MDT_HOST must be set}:$MANAGER_PORT
      - POSTGRES_URL=jdbc:postgresql://mdt-postgres:5432
      - MQTT_BROKER_URL=tcp://\${MDT_HOST:?MDT_HOST must be set}:1883
    ports:
      # 관리자와 트윈은 MDT_HOST 와 이 포트로 자신의 주소를 알리므로 호스트 포트를 바꾸지 않는다.
      - "$MANAGER_PORT:$MANAGER_PORT"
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

  mdt-workflow:
    image: $WF_IMAGE
    restart: unless-stopped
    mem_limit: 1g
    environment:
      - MDT_HOME=/mdt
      - JAVA_OPTS=-Xmx512m
      - MDT_HOST=\${MDT_HOST:?MDT_HOST must be set}
      # Airflow 의 태스크가 이 주소로 mdt-manager 에 접속하므로 외부에서 닿는 주소여야 한다.
      - MDT_URL=http://\${MDT_HOST:?MDT_HOST must be set}:$MANAGER_PORT
      - POSTGRES_URL=jdbc:postgresql://mdt-postgres:5432
      - AIRFLOW_URL=\${MDT_AIRFLOW_URL:?MDT_AIRFLOW_URL must be set}
    ports:
      - "$WORKFLOW_PORT:$WORKFLOW_PORT"
    volumes:
      - ./mdt-workflow-data/config:/mdt/mdt-workflow/config
      - ./mdt-workflow-data/logs:/mdt/mdt-workflow/logs
      # Airflow 가 읽는 DAG 폴더와 같은 호스트 폴더여야 한다.
      - \${AIRFLOW_DAGS_DIR:?AIRFLOW_DAGS_DIR must be set}:/mdt/airflow/dags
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
      - MANAGER_URL=http://mdt-manager:$MANAGER_PORT/instance-manager
      - WORKFLOW_URL=http://mdt-workflow:$WORKFLOW_PORT/workflow-manager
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
      # 두 이미지의 HEALTHCHECK(GET /health)가 통과한 뒤 실행한다.
      mdt-manager:
        condition: service_healthy
      mdt-workflow:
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

GShinSung 사출 공정 MDT 체계를 Docker로 띄운다. mdt-manager(\`$IMAGE\`)에 인스턴스 ${N}개를,
mdt-workflow(\`$WF_IMAGE\`)에 워크플로우 모델 ${#WF_IDS[@]}개를 등록한다. Airflow는 따로 띄운 것을 쓴다.

| 인스턴스 | 포트 |
| --- | --- |
EOF
    for i in "${!IDS[@]}"; do echo "| \`${IDS[$i]}\` | ${PORTS[$i]} |"; done
    cat <<EOF

| 워크플로우 모델 | 파일 |
| --- | --- |
EOF
    for i in "${!WF_IDS[@]}"; do echo "| \`${WF_IDS[$i]}\` | \`seed/workflows/${WF_NAMES[$i]}\` |"; done
    cat <<EOF

\`docker compose up -d\` 한 번으로 DB 생성 → 관리자·워크플로우 관리자 기동 → 인스턴스·워크플로우 등록(\`mdt-seed\`)
→ 트윈 시작이 진행된다. 이미 등록된 것은 건너뛰므로 다시 \`up\` 해도 안전하다.

## 구성

| 파일·폴더 | 내용 |
| --- | --- |
| \`docker-compose.yml\` | \`mdt-postgres\`, \`mdt-manager\`, \`mdt-workflow\`, \`mdt-seed\` |
| \`.env\` | \`MDT_HOST\`, \`MDT_AIRFLOW_URL\`, \`AIRFLOW_DAGS_DIR\`, \`POSTGRES_PASSWORD\` (권한 600) |
| \`init-db.sql\` | DB 사용자·데이터베이스 생성 (postgres 첫 기동 때 실행). mdt DB 사용자의 비밀번호가 들어 있으며, postgres 컨테이너가 읽을 수 있게 권한 644로 둔다 |
| \`mdt-manager-data/config/\` | 관리자 설정. **DB 비밀번호와 인증서가 들어 있다** |
| \`mdt-manager-data/instances/\`, \`logs/\` | 트윈 파일과 관리자 로그 (실행 중 생성) |
| \`mdt-workflow-data/config/\` | 워크플로우 관리자 설정. **DB 비밀번호와 Airflow 계정(\`env.file\`)이 들어 있다**. \`env.file\`의 주소들은 compose가 넘기는 환경 변수를 따른다 |
| \`mdt-workflow-data/logs/\` | 워크플로우 관리자 로그 |
| \`seed/\` | 등록 전용 이미지(\`$SEED_IMAGE\`)의 빌드 컨텍스트: 모델, 워크플로우 모델, \`instances.txt\`, 등록 스크립트 |
EOF
    if $HAS_SECRETS; then
        echo "| \`secrets/\` | 모델의 \`env.file\`(인증 토큰 등). 등록할 때만 쓰며 이미지에는 넣지 않는다 |"
    fi
    if $SAVE; then
        echo "| \`$NAME-images-$TAG.tar.gz\`, \`load_images.sh\` | 다른 서버로 옮길 때 쓰는 이미지 묶음과 불러오기 스크립트 |"
    fi
    cat <<EOF

## 실행

1. 포트 $MANAGER_PORT, $WORKFLOW_PORT와 인스턴스 포트(${PORT_LIST% })가 비어 있어야 한다.
2. 컨테이너 안의 관리자, 워크플로우 관리자, seed는 UID/GID 1000으로 실행된다. 이들은 \`mdt-manager-data\`,
   \`mdt-workflow-data\`의 \`config\`(권한 700)를 읽고 \`instances\`, \`logs\`에 쓴다. 이 폴더들의 소유자가 1000이
   아니면 \`sudo chown -R 1000:1000 mdt-manager-data mdt-workflow-data\`.
EOF
    if $HAS_SECRETS; then
        echo "   \`secrets/\`(권한 700/600)도 seed가 읽으므로 같은 경우 \`sudo chown -R 1000:1000 secrets\`."
    fi
    if $SAVE; then
        echo "3. 다른 서버라면 이미지를 불러온다: \`./load_images.sh\` (\`postgres:16\`은 Docker Hub에서 받는다)."
    else
        echo "3. \`$IMAGE\`, \`$WF_IMAGE\` 이미지가 있어야 한다. \`$SEED_IMAGE\`는 없으면 \`up\` 할 때 만든다."
    fi
    cat <<EOF
4. Airflow를 띄운다. Airflow의 DAG 폴더(\`/opt/airflow/dags\`)로 마운트한 호스트 폴더를 mdt-workflow도 써야 하며,
   Airflow 컨테이너가 UID 1000으로 실행되므로 그 폴더도 UID 1000이 쓸 수 있어야 한다.
5. \`.env\`를 채운다.
   - \`MDT_HOST\`: 이 서버의 IP 주소. Airflow 태스크도 이 주소로 mdt-manager에 접속한다.
   - \`MDT_AIRFLOW_URL\`: Airflow 주소 (예: \`http://<MDT_HOST>:8080\`). 컨테이너 안에서 닿아야 하므로 \`localhost\`는 안 된다.
   - compose는 셸 환경 변수를 \`.env\`보다 앞세운다. 셸에 \`MDT_HOST\`가 있으면 그 값이 쓰인다.
   - \`AIRFLOW_DAGS_DIR\`: 4의 DAG 호스트 폴더.
6. \`docker compose up -d\`

## 확인

\`\`\`bash
docker compose ps -a --format '{{.Service}} {{.Status}}'   # mdt-seed 는 Exited (0) 이 정상
docker compose logs mdt-seed                               # 인스턴스·워크플로우 등록 / 이미 등록됨, 건너뜀
curl -s http://localhost:$MANAGER_PORT/instance-manager/instances | python3 -m json.tool
curl -s http://localhost:$WORKFLOW_PORT/workflow-manager/models | python3 -m json.tool
\`\`\`

## 운영

| 작업 | 명령 |
| --- | --- |
| 중지 (등록 정보 유지) | \`docker compose down\` |
| 다시 시작 | \`docker compose up -d\` |
| 관리자 로그 | \`docker compose logs -f mdt-manager\` 또는 \`mdt-manager-data/logs/\` |
| 워크플로우 관리자 로그 | \`docker compose logs -f mdt-workflow\` 또는 \`mdt-workflow-data/logs/\` |
| 트윈 로그 | \`mdt-manager-data/instances/<id>/logs/\` |
| 처음 상태로 | \`docker compose down -v\` 후 \`rm -rf mdt-manager-data/instances/*\`, 그리고 \`docker compose up -d\` |
| 모델·워크플로우를 바꾼 뒤 | \`seed/models/<id>/\`나 \`seed/workflows/\`를 바꾸고 \`docker compose build mdt-seed\`. 이미 등록된 것은 건너뛰므로, 다시 등록하려면 관리자에서 먼저 지운다 |
EOF
} > "$OUT/README.md"

# --save: seed 이미지를 만들고 세 이미지를 저장한다.
if $SAVE; then
    echo "==> seed 이미지를 만든다: $SEED_IMAGE"
    (cd "$OUT" && MDT_HOST="${HOST:-unused}" MDT_AIRFLOW_URL="${AIRFLOW_URL:-unused}" \
        AIRFLOW_DAGS_DIR="${DAGS_DIR:-/unused}" docker compose build mdt-seed)
    ARCHIVE="$NAME-images-$TAG.tar.gz"
    echo "==> 이미지를 저장한다: $ARCHIVE"
    docker save "$IMAGE" "$WF_IMAGE" "$SEED_IMAGE" | gzip > "$OUT/$ARCHIVE"
    cat > "$OUT/load_images.sh" <<EOF
#!/bin/bash
# 이 폴더의 이미지 묶음($ARCHIVE)을 docker 에 불러온다. postgres:16 은 들어 있지 않으며
# docker compose up 때 Docker Hub 에서 받는다. 인터넷이 없는 서버라면 postgres:16 도 따로 옮겨 불러와야 한다.
set -euo pipefail
cd "\$(dirname "\$0")"
docker load -i "$ARCHIVE"
for img in "$IMAGE" "$WF_IMAGE" "$SEED_IMAGE"; do
    if docker image inspect "\$img" >/dev/null 2>&1; then echo "    확인: \$img"
    else echo "경고: \$img 이미지가 없습니다." >&2; fi
done
EOF
    chmod +x "$OUT/load_images.sh"
fi

echo "==> 완료: $OUT"
echo "    인스턴스: $(for i in "${!IDS[@]}"; do printf '%s:%s ' "${IDS[$i]}" "${PORTS[$i]}"; done)"
echo "    워크플로우: ${WF_IDS[*]}"
MISSING=()
[ -n "$HOST" ]        || MISSING+=(MDT_HOST)
[ -n "$AIRFLOW_URL" ] || MISSING+=(MDT_AIRFLOW_URL)
[ -n "$DAGS_DIR" ]    || MISSING+=(AIRFLOW_DAGS_DIR)
if [ ${#MISSING[@]} -gt 0 ]; then
    echo "    다음: $OUT/.env 의 ${MISSING[*]} 를 채운 뒤  cd $OUT && docker compose up -d"
else
    echo "    다음: cd $OUT && docker compose up -d"
fi
if $HAS_SECRETS; then
    echo "    참고: 모델의 env.file 을 secrets/ 에 옮겼다(권한 600). 이 폴더를 다룰 때 주의한다."
fi
