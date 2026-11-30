#!/bin/bash
#SBATCH --nodes=1
#SBATCH --ntasks=48
#SBATCH --cpus-per-task=1
#SBATCH --time=100:00:00
#SBATCH --partition=genoa
#SBATCH --mail-type=ALL
#SBATCH --mail-user=vatsal.sanjay@durham.ac.uk
#SBATCH --output=slurm-%j.out
#SBATCH --error=slurm-%j.err

# # runSweepSnellius.sbatch
#
# Run a parameter sweep on the Snellius HPC system. Each case is compiled
# and executed sequentially with MPI using the SLURM allocation.
#
# ## Usage
# `sbatch runSweepSnellius.sbatch`
#
# ## Inputs
# - `sweep.params` (edited before submission)
# - `simulationCases/dropImpact.c`
#
# ## Outputs
# - Case directories under `simulationCases/`
# - SLURM logs: `slurm-%j.out` and `slurm-%j.err`
#
# ============================================================
# Drop Impact - HPC Parameter Sweep Runner
# ============================================================
# This script runs parameter sweeps on Snellius HPC.
# Each case runs sequentially but uses MPI parallelization.
#
# BEFORE RUNNING:
# 1. Edit sweep.params to set parameter ranges and case numbers
# 2. Adjust SBATCH parameters above (especially --ntasks, --time)
# 3. Submit with: sbatch runSweepSnellius.sbatch
#
# SBATCH Parameters to Customize:
#   --ntasks: Number of MPI tasks per case (currently 192)
#   --time: Wall time for entire sweep (currently 100 hours)
#   --partition: Compute partition (currently genoa)
#   --mail-user: Email for job notifications
# ============================================================

set -e  # Exit on error (but we'll handle case failures gracefully)
set -o pipefail

# ============================================================
# Configuration
# ============================================================
# Use SLURM_SUBMIT_DIR (directory where sbatch was called) as the project root
SCRIPT_DIR="${SLURM_SUBMIT_DIR}"
SWEEP_FILE="${SCRIPT_DIR}/sweep.params"
cd "$SCRIPT_DIR"

# ============================================================
# Print Job Information
# ============================================================
echo "============================================="
echo "Drop Impact - HPC Parameter Sweep"
echo "============================================="
echo "Job started at: $(date)"
echo "Running on node: $(hostname)"
echo "Working directory: $(pwd)"
echo "Job ID: ${SLURM_JOB_ID}"
echo "Number of MPI tasks: ${SLURM_NTASKS}"
echo "Partition: ${SLURM_JOB_PARTITION}"
echo ""

# Read the run configuration as data; fail before setting up Basilisk.
source "${SCRIPT_DIR}/src-local/parse_params.sh"
validate_sweep_config "$SWEEP_FILE"
echo "Sweep file: $SWEEP_FILE"
echo "Base configuration: $BASE_CONFIG"
echo "Case number range: $CASE_START to $CASE_END"
echo ""

# ============================================================
# Load Required Modules
# ============================================================
echo "Loading modules..."
module purge
module load 2024
module load OpenMPI/5.0.3-GCC-13.3.0
echo "Modules loaded successfully"
echo ""

# ============================================================
# Setup Basilisk Environment
# ============================================================
echo "Setting up Basilisk environment..."
if ! command -v curl &> /dev/null; then
    echo "ERROR: curl not found (required for Basilisk install)" >&2
    exit 1
fi

echo "Installing Basilisk (ref-locked: v2026-01-13)..."
BASILISK_REF="v2026-01-13"
BASILISK_INSTALL_URL="https://raw.githubusercontent.com/comphy-lab/basilisk-C/main/reset_install_basilisk-ref-locked.sh"
LOCK_FILE="${SCRIPT_DIR}/basilisk/.comphy-lock"
LOCK_REF=""
if [ -f "$LOCK_FILE" ]; then
    LOCK_REF="$(awk -F= '$1=="ref"{print $2; exit}' "$LOCK_FILE" 2>/dev/null || true)"
fi
if [ ! -f "$LOCK_FILE" ] || [ "$LOCK_REF" != "$BASILISK_REF" ]; then
    echo "Lock mismatch or missing (found ref='${LOCK_REF:-none}') - performing hard install..."
    curl -fsSL "$BASILISK_INSTALL_URL" | bash -s -- --ref="$BASILISK_REF" --hard
else
    curl -fsSL "$BASILISK_INSTALL_URL" | bash -s -- --ref="$BASILISK_REF"
fi
if [ -f "${SCRIPT_DIR}/.project_config" ]; then
    source "${SCRIPT_DIR}/.project_config"
    echo "Basilisk environment loaded from .project_config"
    echo "BASILISK: $BASILISK"
else
    echo "ERROR: .project_config not found" >&2
    exit 1
fi
echo ""

echo "Sweep variables:"
for i in "${!SWEEP_VARS[@]}"; do
    echo "  ${SWEEP_VARS[$i]} = ${SWEEP_VALUES[$i]}"
done
echo ""

# ============================================================
# Generate Parameter Combinations
# ============================================================
echo "Generating parameter combinations..."
# Use project storage, not a node-local scratch directory.
TEMP_DIR=$(mktemp -d "${SCRIPT_DIR}/.sweep_tmp.XXXXXX")
trap 'rm -rf -- "$TEMP_DIR"' EXIT
CASE_NUM=$CASE_START
COMBINATION_COUNT=0
DRY_RUN=0
VERBOSE=1
generate_combinations 0
CASE_FILES=("$TEMP_DIR"/case_*.params)

echo "Generated $COMBINATION_COUNT parameter combinations"

# Check if number of combinations matches the range
if [ $COMBINATION_COUNT -ne $EXPECTED_COUNT ]; then
    echo "WARNING: Generated $COMBINATION_COUNT combinations, but CASE_END suggests $EXPECTED_COUNT" >&2
    echo "         Consider adjusting CASE_END in sweep file" >&2
fi

echo ""

# ============================================================
# Run Simulations
# ============================================================
echo "============================================="
echo "Running $COMBINATION_COUNT Simulations"
echo "============================================="
echo "Each case runs with ${SLURM_NTASKS} MPI tasks"
echo ""

# Counters for tracking
SUCCESSFUL_CASES=0
FAILED_CASES=0

for param_file in "${CASE_FILES[@]}"; do
    # Parse parameter file to get CaseNo
    parse_param_file "$param_file"
    CASE_NO=$(get_param "CaseNo")

    if [ -z "$CASE_NO" ]; then
        echo "ERROR: CaseNo not found in $param_file" >&2
        ((FAILED_CASES++)) || true
        continue
    fi

    CASE_DIR="${SCRIPT_DIR}/simulationCases/${CASE_NO}"

    echo "========================================="
    echo "Case $CASE_NO ($(date))"
    echo "========================================="

    # Create case directory
    if [ ! -d "$CASE_DIR" ]; then
        echo "Creating case directory: $CASE_DIR"
        mkdir -p "$CASE_DIR"
    else
        echo "Case directory exists (will use restart if available)"
    fi

    # Copy parameter file to case directory
    cp "$param_file" "$CASE_DIR/case.params"
    echo "Parameter file copied to case directory"

    # Copy source file to case directory
    SRC_FILE_ORIG="${SCRIPT_DIR}/simulationCases/dropImpact.c"
    SRC_FILE_LOCAL="$CASE_DIR/dropImpact.c"
    EXECUTABLE="$CASE_DIR/dropImpact"

    if [ ! -f "$SRC_FILE_ORIG" ]; then
        echo "ERROR: Source file $SRC_FILE_ORIG not found" >&2
        ((FAILED_CASES++)) || true
        continue
    fi

    cp "$SRC_FILE_ORIG" "$SRC_FILE_LOCAL"
    echo "Source file copied to case directory"

    # Change to case directory for compilation
    cd "$CASE_DIR"

    # Compile with MPI
    echo "Compiling with MPI..."
    if CC99='mpicc -std=c99 -D_GNU_SOURCE=1' qcc -I../../src-local \
        -Wall -O2 -D_MPI=1 -disable-dimensions \
        dropImpact.c -o dropImpact -lm 2>&1; then
        echo "Compilation successful"
    else
        echo "ERROR: Compilation failed for case $CASE_NO" >&2
        ((FAILED_CASES++)) || true
        cd "$SCRIPT_DIR"
        continue
    fi

    # Check for restart file
    if [ -f "restart" ]; then
        echo "Restart file found - simulation will resume from checkpoint"
    fi

    # Run simulation with srun
    echo "Running simulation with ${SLURM_NTASKS} MPI tasks..."
    echo "Command: srun -n ${SLURM_NTASKS} ./dropImpact case.params"
    echo ""

    if srun -n ${SLURM_NTASKS} ./dropImpact case.params; then
        echo ""
        echo "Case $CASE_NO completed successfully"
        ((SUCCESSFUL_CASES++)) || true
    else
        EXIT_CODE=$?
        echo ""
        echo "ERROR: Case $CASE_NO failed with exit code $EXIT_CODE" >&2
        ((FAILED_CASES++)) || true
    fi

    # Return to root directory
    cd "$SCRIPT_DIR"
    echo ""
done

# ============================================================
# Final Summary
# ============================================================
echo "============================================="
echo "Parameter Sweep Complete"
echo "============================================="
echo "Job completed at: $(date)"
echo "Total cases: $COMBINATION_COUNT"
echo "Successful: $SUCCESSFUL_CASES"
echo "Failed: $FAILED_CASES"
echo "Output location: simulationCases/"
echo "============================================="
echo ""

# Exit with error if any cases failed
if [ $FAILED_CASES -gt 0 ]; then
    echo "WARNING: $FAILED_CASES case(s) failed. Check logs for details." >&2
    exit 1
fi

exit 0
