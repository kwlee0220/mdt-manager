#!/bin/bash
# save_docker_images.sh 로 만든 tar.gz 파일(docker save 결과를 gzip 으로 압축한 것)을 풀어 docker 로 불러온다.
# 파일을 여러 개 받으면 차례로 불러오고, 끝나면 불러온 이미지 목록을 보여 준다.
#
# 사용법:
#   load_docker_images.sh [옵션] <파일>.tar.gz [<파일>.tar.gz ...]
#
# 옵션:
#   -h, --help    도움말 출력
#
# 예:
#   load_docker_images.sh mdt-manager-1.7.3.tar.gz
#   load_docker_images.sh mdt-1.7.3.tar.gz postgres-16.tar.gz

set -euo pipefail

usage() {
    sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
}

FILES=()
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)  usage; exit 0 ;;
        --)         shift; FILES+=("$@"); break ;;
        -*)         echo "오류: 알 수 없는 옵션: $1" >&2; usage >&2; exit 2 ;;
        *)          FILES+=("$1"); shift ;;
    esac
done

if [ ${#FILES[@]} -eq 0 ]; then
    echo "오류: 불러올 tar.gz 파일을 하나 이상 지정하세요." >&2
    usage >&2
    exit 2
fi

command -v docker > /dev/null || { echo "오류: docker 명령을 찾을 수 없습니다." >&2; exit 1; }

# 불러오기 전에 모든 파일이 있고 gzip 형식인지 먼저 확인한다(파일 앞부분의 gzip 표식만 본다).
for f in "${FILES[@]}"; do
    if [ ! -f "$f" ]; then
        echo "오류: 파일이 없습니다: $f" >&2
        exit 1
    fi
    if [ "$(head -c 2 "$f" | od -An -tx1 | tr -d ' \n')" != "1f8b" ]; then
        echo "오류: gzip 파일이 아닙니다: $f" >&2
        exit 1
    fi
done

LOADED=()
for f in "${FILES[@]}"; do
    echo "불러오는 중: $f ($(du -h "$f" | cut -f1))"
    # 압축을 풀면서 docker load 에 넘긴다. 압축이 깨졌으면 gunzip 이 실패하고 pipefail 로 멈춘다.
    out="$(gunzip -c "$f" | docker load)"
    echo "$out" | sed 's/^/  /'
    while IFS= read -r line; do
        case "$line" in
            "Loaded image: "*)     LOADED+=("${line#Loaded image: }") ;;
            "Loaded image ID: "*)  LOADED+=("${line#Loaded image ID: } (태그 없음)") ;;
        esac
    done <<< "$out"
done

echo "불러온 이미지 (${#LOADED[@]}개):"
printf '  %s\n' "${LOADED[@]}"
