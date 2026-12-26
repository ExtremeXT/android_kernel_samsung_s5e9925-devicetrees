#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KERNEL_DIR="${KERNEL_DIR:-$(cd "${SCRIPT_DIR}/.." && pwd)/9925_6dot6}"
OUT_DIR="${OUT_DIR:-${SCRIPT_DIR}/out}"
JOBS="${JOBS:-$(nproc)}"
CPP="${CPP:-cpp}"
DTC="${DTC:-dtc}"
FDTOVERLAY="${FDTOVERLAY:-fdtoverlay}"

EXYNOS_DIR="${SCRIPT_DIR}/exynos"
SAMSUNG_DIR="${SCRIPT_DIR}/samsung"
BASE_DTS="${EXYNOS_DIR}/s5e9925.dts"

ALL_DEVICES=(b0s g0s r0s r11s)
BUILD_DTB=1
DO_VERIFY=0
DO_DECOMPILE=0
DO_CLEAN=0
DEVICES=()

usage() {
	cat <<EOF
Usage: $(basename "$0") [options] [device...]

Build exynos/s5e9925.dtb and samsung split device tree overlays (.dtbo).

Devices:
  b0s, g0s, r0s, r11s (default: all)

Options:
  -k, --kernel <dir>   Kernel tree providing include/dt-bindings
                       (default: ${KERNEL_DIR})
  -o, --out <dir>      Output directory (default: ${OUT_DIR})
  -j, --jobs <n>       Parallel jobs (default: ${JOBS})
      --no-dtb         Skip building base s5e9925.dtb
      --verify         Verify every built .dtbo applies onto s5e9925.dtb via fdtoverlay
      --decompile      Also decompile each built .dtb/.dtbo to .dts in OUT_DIR
      --clean          Remove OUT_DIR before building
  -h, --help           Show this help
EOF
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		-k|--kernel) KERNEL_DIR="$2"; shift 2 ;;
		-o|--out) OUT_DIR="$2"; shift 2 ;;
		-j|--jobs) JOBS="$2"; shift 2 ;;
		--no-dtb) BUILD_DTB=0; shift ;;
		--verify) DO_VERIFY=1; shift ;;
		--decompile) DO_DECOMPILE=1; shift ;;
		--clean) DO_CLEAN=1; shift ;;
		-h|--help) usage; exit 0 ;;
		-*)
			echo "Unknown option: $1" >&2
			usage >&2
			exit 1
			;;
		*)
			DEVICES+=("$1")
			shift
			;;
	esac
done

if [[ ${#DEVICES[@]} -eq 0 ]]; then
	DEVICES=("${ALL_DEVICES[@]}")
fi

INC_DIR="${KERNEL_DIR}/include"

if [[ ! -d "${INC_DIR}/dt-bindings" ]]; then
	echo "Error: dt-bindings headers not found at ${INC_DIR}/dt-bindings" >&2
	echo "Pass -k /path/to/kernel or set KERNEL_DIR." >&2
	exit 1
fi

for tool in "${CPP}" "${DTC}"; do
	if ! command -v "${tool}" >/dev/null 2>&1; then
		echo "Error: required tool '${tool}' not found in PATH" >&2
		exit 1
	fi
done

if [[ ${DO_VERIFY} -eq 1 ]]; then
	if ! command -v "${FDTOVERLAY}" >/dev/null 2>&1; then
		echo "Error: --verify requires '${FDTOVERLAY}' in PATH" >&2
		exit 1
	fi
	if [[ ${BUILD_DTB} -eq 0 ]]; then
		echo "Error: --verify cannot be combined with --no-dtb" >&2
		exit 1
	fi
fi

if [[ ${DO_CLEAN} -eq 1 ]]; then
	rm -rf "${OUT_DIR}"
fi
mkdir -p "${OUT_DIR}"

compile_dt() {
	local src="$1"
	local out="$2"
	local extra_inc="$3"
	local tmp_dts="${out}.tmp.dts"

	mkdir -p "$(dirname "${out}")"
	"${CPP}" -nostdinc \
		-I "${INC_DIR}" \
		-I "${SAMSUNG_DIR}" \
		-I "$(dirname "${src}")" \
		${extra_inc:+-I "${extra_inc}"} \
		-undef -x assembler-with-cpp \
		"${src}" > "${tmp_dts}"

	"${DTC}" -@ -q -I dts -O dtb -o "${out}" "${tmp_dts}"
	rm -f "${tmp_dts}"

	if [[ ${DO_DECOMPILE} -eq 1 ]]; then
		"${DTC}" -q -I dtb -O dts -o "${out%.*}.dts" "${out}"
	fi
}

BASE_DTB="${OUT_DIR}/exynos/s5e9925.dtb"
if [[ ${BUILD_DTB} -eq 1 ]]; then
	if [[ ! -f "${BASE_DTS}" ]]; then
		echo "Error: base DTS not found at ${BASE_DTS} (use --no-dtb to skip)" >&2
		exit 1
	fi
	echo "[DTB]  exynos/s5e9925.dtb"
	compile_dt "${BASE_DTS}" "${BASE_DTB}" "${EXYNOS_DIR}"
fi

# Collect .dtso targets
DTSO_LIST=()
for dev in "${DEVICES[@]}"; do
	if [[ ! -d "${SAMSUNG_DIR}/${dev}" ]]; then
		echo "Error: unknown device directory 'samsung/${dev}'" >&2
		exit 1
	fi
	while IFS= read -r -d '' f; do
		DTSO_LIST+=("$f")
	done < <(find "${SAMSUNG_DIR}/${dev}" -maxdepth 1 -name '*.dtso' -print0 | sort -z)
done

if [[ ${#DTSO_LIST[@]} -eq 0 ]]; then
	echo "Error: no .dtso files found" >&2
	exit 1
fi

build_one_dtbo() {
	local src="$1"
	local rel="${src#"${SAMSUNG_DIR}/"}"
	local out="${OUT_DIR}/samsung/${rel%.dtso}.dtbo"

	echo "[DTBO] samsung/${rel%.dtso}.dtbo"
	compile_dt "${src}" "${out}" ""

	if [[ ${DO_VERIFY} -eq 1 ]]; then
		local tmp_merged="${out}.merged.dtb"
		"${FDTOVERLAY}" -i "${BASE_DTB}" -o "${tmp_merged}" "${out}"
		rm -f "${tmp_merged}"
	fi
}

export SCRIPT_DIR SAMSUNG_DIR EXYNOS_DIR INC_DIR OUT_DIR BASE_DTB CPP DTC FDTOVERLAY DO_VERIFY DO_DECOMPILE
export -f compile_dt build_one_dtbo

printf '%s\0' "${DTSO_LIST[@]}" | xargs -0 -n 1 -P "${JOBS}" bash -c 'build_one_dtbo "$1"' _

echo "Done: built ${#DTSO_LIST[@]} DTBO(s)$( [[ ${BUILD_DTB} -eq 1 ]] && echo " + s5e9925.dtb" ) in ${OUT_DIR}"
