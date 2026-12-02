#!/bin/bash
# 인자로 받은 docker 이미지들을 docker save 로 저장해 하나의 tar.gz 파일로 만든다.
# 다른 서버에서는 `docker load -i <파일>.tar.gz` 로 불러온다(docker load 는 gzip 을 바로 읽는다).
#
# 사용법:
#   save_docker_images.sh [옵션] <이미지>:<버전> [<이미지>:<버전> ...]
#
# 옵션:
#   -o, --output <파일>   만들 파일 (기본: 이미지가 하나면 <이미지 이름>-<버전>.tar.gz,
#                         여럿이면 docker-images-<YYYYmmdd-HHMMSS>.tar.gz. 현재 폴더에 만든다)
#   -f, --force           출력 파일이 이미 있으면 덮어쓴다
#   -h, --help            도움말 출력
#
# 예:
#   save_docker_images.sh mdt-manager:1.3.0
#   save_docker_images.sh -o mdt-1.3.0.tar.gz mdt-manager:1.3.0 mdt-workflow:1.3.0 postgres:16

set -euo pipefail

usage() {
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
}

OUTPUT=""
FORCE=false
IMAGES=()

while [ $# -gt 0 ]; do
    case "$1" in
        -o|--output)
            [ $# -ge 2 ] || { echo "오류: $1 에 파일 이름이 필요합니다." >&2; exit 2; }
            OUTPUT="$2"; shift 2 ;;
        -f|--force)  FORCE=true; shift ;;
        -h|--help)   usage; exit 0 ;;
        --)          shift; IMAGES+=("$@"); break ;;
        -*)          echo "오류: 알 수 없는 옵션: $1" >&2; usage >&2; exit 2 ;;
        *)           IMAGES+=("$1"); shift ;;
    esac
done

if [ ${#IMAGES[@]} -eq 0 ]; then
    echo "오류: 저장할 이미지를 하나 이상 지정하세요." >&2
    usage >&2
    exit 2
fi

command -v docker > /dev/null || { echo "오류: docker 명령을 찾을 수 없습니다." >&2; exit 1; }

# 형식(<이미지>:<버전>)과 존재 여부를 먼저 모두 확인한다. 레지스트리 주소의 포트(host:5000/img)와
# 헷갈리지 않도록, 마지막 '/' 뒤에 ':' 이 있어야 버전이 있는 것으로 본다.
MISSING=()
for img in "${IMAGES[@]}"; do
    last="${img##*/}"
    if [[ "$last" != *:* || "${last##*:}" == "" || "${last%%:*}" == "" ]]; then
        echo "오류: '<이미지>:<버전>' 형식이 아닙니다: $img" >&2
        exit 2
    fi
    if ! docker image inspect "$img" > /dev/null 2>&1; then
        MISSING+=("$img")
    fi
done
if [ ${#MISSING[@]} -gt 0 ]; then
    echo "오류: 이 머신에 없는 이미지가 있습니다:" >&2
    printf '  %s\n' "${MISSING[@]}" >&2
    exit 1
fi

if [ -z "$OUTPUT" ]; then
    if [ ${#IMAGES[@]} -eq 1 ]; then
        last="${IMAGES[0]##*/}"
        OUTPUT="${last%%:*}-${last##*:}.tar.gz"
    else
        OUTPUT="docker-images-$(date +%Y%m%d-%H%M%S).tar.gz"
    fi
fi
if [ -e "$OUTPUT" ] && [ "$FORCE" != true ]; then
    echo "오류: 출력 파일이 이미 있습니다: $OUTPUT (덮어쓰려면 -f)" >&2
    exit 1
fi

# 중간에 실패해도 불완전한 파일이 남지 않도록 임시 파일에 쓴 뒤 이름을 바꾼다.
OUT_DIR="$(dirname "$OUTPUT")"
mkdir -p "$OUT_DIR"
TMP="$(mktemp "$OUT_DIR/.save_docker_images.XXXXXX")"
trap 'rm -f "$TMP"' EXIT

echo "저장할 이미지:"
printf '  %s\n' "${IMAGES[@]}"
docker save "${IMAGES[@]}" | gzip > "$TMP"
# mktemp 는 권한 600 으로 만들므로 일반 파일처럼 umask 에 맞춘 권한으로 바꾼다.
chmod "$(printf '%o' $(( 0666 & ~0$(umask) )))" "$TMP"
mv -f "$TMP" "$OUTPUT"
trap - EXIT

echo "만든 파일: $OUTPUT ($(du -h "$OUTPUT" | cut -f1))"
echo "불러오기: docker load -i $OUTPUT"
