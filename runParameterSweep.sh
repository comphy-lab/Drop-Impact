#!/bin/bash
# # runParameterSweep.sh
#
# Generate a parameter sweep from `sweep.params` (or a custom sweep file) and
# run each case sequentially in `simulationCases/<CaseNo>/`.
#
# ## Usage
# `./runParameterSweep.sh [options] [sweep_file]`
#
# ## Inputs
# - `sweep_file`: sweep configuration (default: `sweep.params`)
# - `BASE_CONFIG` inside the sweep file (starting parameter set)
#
# ## Outputs
# - Case directories under `simulationCases/`
#
# ## Related
# - `runSimulation.sh`
# - `src-local/parse_params.sh`

set -euo pipefail  # Exit on error, unset variables, pipeline failures

# ============================================================
# Configuration
# ============================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source parameter parsing library
if [ -f "${SCRIPT_DIR}/src-local/parse_params.sh" ]; then
    source "${SCRIPT_DIR}/src-local/parse_params.sh"
else
    echo "ERROR: src-local/parse_params.sh not found" >&2
    exit 1
fi

# ============================================================
# Usage Information
# ============================================================
usage() {
    cat <<EOF
Usage: $0 [OPTIONS] [sweep_file]

Run parameter sweep with auto-incrementing CaseNo.
Creates case folders in simulationCases/<CaseNo>/ for each parameter combination.
Cases run sequentially (one at a time).

Options:
    -n, --dry-run        Show parameter combinations without running
    -v, --verbose        Verbose output
    -c, --compile-only   Compile only, don't run simulations
    -m, --mpi            Enable MPI parallel execution for all cases
    --cores N            Number of MPI cores (default: 4, requires --mpi)
    -h, --help          Show this help message

Parameter sweep file (default):
    $0 sweep.params

If no sweep file specified, uses sweep.params from current directory.

Sweep file format:
    BASE_CONFIG=default.params
    CASE_START=1000
    CASE_END=1011
    SWEEP_We=1.0,10.0,100.0
    SWEEP_Ohd=1e-4,1e-3,1e-2

CaseNo auto-increments from CASE_START for each parameter combination.

Examples:
    # Run sweep with default file (serial)
    $0

    # Dry run to see parameter combinations
    $0 --dry-run

    # Run sweep with MPI parallel execution (4 cores per case)
    $0 --mpi

    # Run sweep with 8 cores per case
    $0 --mpi --cores 8

    # Run custom sweep file
    $0 custom_sweep.params

For more information, see README.md
EOF
}

# ============================================================
# Parse Command Line Options
# ============================================================
DRY_RUN=0
VERBOSE=0
COMPILE_ONLY=0
MPI_ENABLED=0
MPI_CORES=4

while [[ $# -gt 0 ]]; do
    case $1 in
        -n|--dry-run)
            DRY_RUN=1
            shift
            ;;
        -v|--verbose)
            VERBOSE=1
            shift
            ;;
        -c|--compile-only)
            COMPILE_ONLY=1
            shift
            ;;
        -m|--mpi)
            MPI_ENABLED=1
            shift
            ;;
        --cores)
            MPI_CORES="${2:-}"
            if ! [[ "$MPI_CORES" =~ ^[0-9]+$ ]] || [ "$MPI_CORES" -lt 1 ]; then
                echo "ERROR: --cores requires a positive integer, got: $MPI_CORES" >&2
                exit 1
            fi
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "ERROR: Unknown option: $1" >&2
            usage
            exit 1
            ;;
        *)
            break
            ;;
    esac
done

# ============================================================
# Determine Sweep File
# ============================================================
SWEEP_FILE="${1:-sweep.params}"

if [ ! -f "$SWEEP_FILE" ]; then
    echo "ERROR: Sweep file not found: $SWEEP_FILE" >&2
    exit 1
fi

echo "========================================="
echo "Drop Impact - Parameter Sweep"
echo "========================================="
echo "Sweep file: $SWEEP_FILE"
[ $DRY_RUN -eq 1 ] && echo "Mode: Dry run (no execution)"
echo ""

# ============================================================
# Parse Sweep Configuration
# ============================================================
validate_sweep_config "$SWEEP_FILE"
echo "Base configuration: $BASE_CONFIG"
echo "Case number range: $CASE_START to $CASE_END"
echo ""

echo "Sweep variables:"
for i in "${!SWEEP_VARS[@]}"; do
    echo "  ${SWEEP_VARS[$i]} = ${SWEEP_VALUES[$i]}"
done
echo ""

# ============================================================
# Generate Parameter Combinations
# ============================================================
# Create temporary directory for generated parameter files
TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sweep.XXXXXX")
trap 'rm -rf -- "$TEMP_DIR"' EXIT

CASE_NUM=$CASE_START
COMBINATION_COUNT=0
generate_combinations 0

echo "Generated $COMBINATION_COUNT parameter combinations"

# Check if number of combinations matches the range
if [ $COMBINATION_COUNT -ne $EXPECTED_COUNT ]; then
    echo "WARNING: Generated $COMBINATION_COUNT combinations, but CASE_END suggests $EXPECTED_COUNT" >&2
    echo "         Consider adjusting CASE_END in sweep file" >&2
fi

echo ""

# Exit if dry run
if [ $DRY_RUN -eq 1 ]; then
    echo "Dry run complete. No simulations executed."
    exit 0
fi

# ============================================================
# Run Simulations
# ============================================================
echo "========================================="
echo "Running Simulations"
echo "========================================="

# Build list of parameter files
PARAM_FILES=()
for case_file in "$TEMP_DIR"/case_*.params; do
    PARAM_FILES+=("$case_file")
done

# Build flags to pass to runSimulation.sh
RUN_FLAGS=""
if [ $COMPILE_ONLY -eq 1 ]; then
    RUN_FLAGS="$RUN_FLAGS --compile-only"
fi
if [ $MPI_ENABLED -eq 1 ]; then
    RUN_FLAGS="$RUN_FLAGS --mpi --cores $MPI_CORES"
fi

# Run simulations sequentially (one at a time)
echo "Running $COMBINATION_COUNT simulations sequentially"
if [ $MPI_ENABLED -eq 1 ]; then
    echo "Each case will use MPI with $MPI_CORES cores"
fi
echo ""

for param_file in "${PARAM_FILES[@]}"; do
    ./runSimulation.sh $RUN_FLAGS "$param_file"
done

echo ""
echo "========================================="
echo "Parameter Sweep Complete"
echo "========================================="
echo "Total cases: $COMBINATION_COUNT"
echo "Case range: $CASE_START to $((CASE_START + COMBINATION_COUNT - 1))"
echo "Output location: simulationCases/"
echo ""
