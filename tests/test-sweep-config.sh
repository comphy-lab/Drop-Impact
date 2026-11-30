#!/bin/bash
# Exercise sweep job preparation only. Do not invoke the simulation toolchain.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir "tmp with spaces"
export TMPDIR="$scratch/tmp with spaces"

# Use a base with spaces in its path and no trailing newline.
printf 'CaseNo=1717\nWe=23\nOhd=0.1' > "test base.params"
cat > good.params <<'PARAMS'
# Case entries retain the specified axis order.
 BASE_CONFIG = "test base.params"
 CASE_START = 1400
 CASE_END = 1403
 SWEEP_We = 50, 60 # two values
 SWEEP_Ohd = '.001, 2E-3'
PARAMS

bash "$root/runParameterSweep.sh" --dry-run good.params > good.out
grep -qx 'Case 1400:' good.out
grep -qx 'Case 1403:' good.out
grep -qx 'Generated 4 parameter combinations' good.out
grep -qx 'Dry run complete. No simulations executed.' good.out
[[ -z "$(ls -A "$TMPDIR")" && ! -e simulationCases ]]

# Check the exact parameter files produced by the common job-preparation code.
source "$root/src-local/parse_params.sh"
validate_sweep_config good.params
TEMP_DIR="$scratch/generated"
mkdir "$TEMP_DIR"
CASE_NUM=$CASE_START
COMBINATION_COUNT=0
DRY_RUN=0
VERBOSE=0
generate_combinations 0
[[ "$COMBINATION_COUNT" == 4 ]]
parse_param_file "$TEMP_DIR/case_1403.params"
[[ "$(get_param CaseNo)" == 1403 && "$(get_param We)" == 60 &&
   "$(get_param Ohd)" == 2E-3 ]]

reject() {
    local key_line=$1 expected=$2
    {
        printf 'BASE_CONFIG=test base.params\nCASE_START=1400\nCASE_END=1401\n'
        printf '%s' "$key_line"
    } > rejected.params
    if bash "$root/runParameterSweep.sh" --dry-run rejected.params > bad.out 2>&1; then
        echo "Expected invalid config to fail" >&2
        return 1
    fi
    grep -qF "$expected" bad.out
    [[ -z "$(ls -A "$TMPDIR")" && ! -e simulationCases ]]
}
reject "SWEEP_We=1,2,3" "Too many combinations"
reject "SWEEP_We=1,,2" "Invalid sweep value"
reject "SWEEP_We=1,2," "Empty sweep list item"
reject "SWEEP_Missing=1" "Unknown sweep parameter"
reject "SWEEP_MAXlevel=9.5" "Invalid sweep value"
reject "SWEEP_output_dir=" "Empty value"
reject "this is not an assignment" "must be a key=value assignment"
reject $'SWEEP_We=1\nSWEEP_We=2' "Duplicate sweep parameter"
reject $'CASE_END=1402\nSWEEP_We=1' "Duplicate CASE_END"

# Preview the versioned example without invoking a run.
cd "$root"
bash "$root/runParameterSweep.sh" --dry-run > "$scratch/default.out"
grep -qx 'Case 1306:' "$scratch/default.out"
grep -qx 'Case 1561:' "$scratch/default.out"
grep -qx 'Generated 256 parameter combinations' "$scratch/default.out"
echo 'Sweep configuration tests passed.'
