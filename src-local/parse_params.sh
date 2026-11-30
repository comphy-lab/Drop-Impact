#!/bin/bash
# # parse_params.sh
#
# Shell library for parsing key=value parameter files and validating sweep
# configuration. Source this file in scripts that need `parse_param_file()` and
# related helpers.
#
# ## Usage
# `source src-local/parse_params.sh`
#
# ## Provides
# - `parse_param_file`: load parameters into `PARAM_*` variables
# - `get_param`: query a parameter with a default
# - `parse_sweep_config`: read a sweep file as data
# - `validate_required_params`: ensure required keys exist

# Parse a parameter file and export all parameters as environment variables
# Usage: parse_param_file <file>
parse_param_file() {
    local param_file=$1

    if [ ! -f "$param_file" ]; then
        echo "ERROR: Parameter file $param_file not found" >&2
        return 1
    fi

    # Read parameters (skip comments and empty lines)
    while IFS='=' read -r key value || [ -n "$key" ]; do
        # Skip comments and empty lines
        [[ "$key" =~ ^[[:space:]]*# ]] && continue
        [[ -z "$key" ]] && continue

        # Remove inline comments and whitespace
        value=$(echo "$value" | sed 's/#.*//' | xargs)
        key=$(echo "$key" | xargs)

        # Skip if key or value is empty
        [ -z "$key" ] && continue
        [ -z "$value" ] && continue

        # Export as environment variable with PARAM_ prefix
        export "PARAM_${key}=${value}"
    done < "$param_file"

    return 0
}

# Get a parameter value with optional default
# Usage: get_param <key> [default]
get_param() {
    local key=$1
    local default=${2:-}
    local var_name="PARAM_${key}"
    echo "${!var_name:-$default}"
}

# Trim surrounding whitespace without interpreting quoting or backslashes.
trim_param() {
    local value=$1
    value="${value#"${value%%[![:space:]]*}"}"
    printf '%s' "${value%"${value##*[![:space:]]}"}"
}

# Parse sweep assignments into the runner's fixed variables and arrays.
# Never execute the file or create variable names from its contents.
parse_sweep_config() {
    local file=$1 line key value name item old joined lineno=0
    local LC_ALL=C
    local number='^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]+)?$'
    local integer='^[0-9]{1,10}$'
    local output_path='^[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)*$'
    local -a items=()

    BASE_CONFIG=
    CASE_START=
    CASE_END=
    SWEEP_VARS=()
    SWEEP_VALUES=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        lineno=$((lineno + 1))
        line=$(trim_param "${line%%#*}")
        [[ -z "$line" ]] && continue
        if [[ "$line" != *=* ]]; then
            printf 'ERROR: Sweep line %d must be a key=value assignment\n' "$lineno" >&2
            return 1
        fi
        key=$(trim_param "${line%%=*}")
        value=$(trim_param "${line#*=}")
        # Keep conventional optional outer quotes; contents remain literal.
        case "$value" in
            \"*\") value="${value:1:${#value}-2}" ;;
            \'*\') value="${value:1:${#value}-2}" ;;
        esac
        if [[ -z "$value" ]]; then
            printf 'ERROR: Empty value on sweep line %d\n' "$lineno" >&2
            return 1
        fi
        case "$key" in
            BASE_CONFIG|CASE_START|CASE_END)
                if [[ -n "${!key}" ]]; then
                    printf 'ERROR: Duplicate %s on sweep line %d\n' "$key" "$lineno" >&2
                    return 1
                fi
                # $key is one of the three literal names above.
                printf -v "$key" '%s' "$value"
                ;;
            SWEEP_*)
                name=${key#SWEEP_}
                case "$name" in
                    We|Ohd|Ohs|rho_ratio|Ldomain|drop_x|drop_y|drop_radius|impact_velocity|\
                    MAXlevel|MINlevel|init_grid_level|fErr|KErr|VelErr|tmax|tsnap|\
                    output_dir|log_interval|outflow_x_max|outflow_y_max) ;;
                    *) printf 'ERROR: Unknown sweep parameter on line %d\n' "$lineno" >&2; return 1 ;;
                esac
                for old in "${SWEEP_VARS[@]+"${SWEEP_VARS[@]}"}"; do
                    if [[ "$name" == "$old" ]]; then
                        printf 'ERROR: Duplicate sweep parameter on line %d\n' "$lineno" >&2
                        return 1
                    fi
                done
                if [[ "$value" == *, ]]; then
                    printf 'ERROR: Empty sweep list item on line %d\n' "$lineno" >&2
                    return 1
                fi
                IFS=, read -r -a items <<< "$value"
                joined=
                for item in "${items[@]}"; do
                    item=$(trim_param "$item")
                    case "$name" in
                        output_dir) [[ ${#item} -le 255 && "$item" =~ $output_path ]] ;;
                        MAXlevel|MINlevel|init_grid_level|log_interval)
                            [[ "$item" =~ $integer ]] && (( 10#$item <= 2147483647 )) ;;
                        *) [[ ${#item} -le 64 && "$item" =~ $number ]] ;;
                    esac || {
                        printf 'ERROR: Invalid sweep value on line %d\n' "$lineno" >&2
                        return 1
                    }
                    joined="${joined:+$joined,}$item"
                done
                SWEEP_VARS+=("$name")
                SWEEP_VALUES+=("$joined")
                ;;
            *) printf 'ERROR: Unknown sweep key on line %d\n' "$lineno" >&2; return 1 ;;
        esac
    done < "$file"
}

# Validate and bound the sweep before creating case files.
validate_sweep_config() {
    local product=1 values
    local -a axis=()
    # Parse the sweep once, as data.
    parse_sweep_config "$1" || return 1

    # Validate required variables
    if [ -z "$BASE_CONFIG" ]; then
        echo "ERROR: BASE_CONFIG not defined in sweep file" >&2
        return 1
    fi

    if [ -z "$CASE_START" ] || [ -z "$CASE_END" ]; then
        echo "ERROR: CASE_START and CASE_END must be defined in sweep file" >&2
        return 1
    fi

    # Validate CaseNo range
    if ! [[ "$CASE_START" =~ ^[1-9][0-9]{3}$ ]]; then
        echo "ERROR: CASE_START must be 4-digit (1000-9999), got: $CASE_START" >&2
        return 1
    fi

    if ! [[ "$CASE_END" =~ ^[1-9][0-9]{3}$ ]] || [ "$CASE_END" -lt "$CASE_START" ]; then
        echo "ERROR: CASE_END must be >= CASE_START and <= 9999, got: $CASE_END" >&2
        return 1
    fi

    if [ ! -f "$BASE_CONFIG" ] || [ ! -r "$BASE_CONFIG" ]; then
        echo "ERROR: Base configuration file not found: $BASE_CONFIG" >&2
        return 1
    fi

    if [[ -z "${SWEEP_VARS[0]:-}" ]]; then
        printf 'ERROR: No SWEEP_* variables found in %s\n' "$1" >&2
        return 1
    fi

    # Bound the product before creating files or incrementing case numbers.
    EXPECTED_COUNT=$((CASE_END - CASE_START + 1))
    for values in "${SWEEP_VALUES[@]}"; do
        IFS=, read -r -a axis <<< "$values"
        if (( product > EXPECTED_COUNT / ${#axis[@]} )); then
            printf 'ERROR: Too many combinations for range %s-%s\n' "$CASE_START" "$CASE_END" >&2
            return 1
        fi
        product=$((product * ${#axis[@]}))
    done

}

# Recursive function to generate all combinations
generate_combinations() {
    local depth=$1
    shift
    local current_values=("$@")
    local i val values
    local -a value_array=()

    if [ $depth -eq ${#SWEEP_VARS[@]} ]; then
        # Base case: all variables assigned, create parameter file
        local case_file="${TEMP_DIR}/case_$(printf "%04d" "$CASE_NUM").params"

        # Keep the base as data and append the validated overrides last.
        cp -- "$BASE_CONFIG" "$case_file" || return 1
        {
            printf '\nCaseNo=%s\n' "$CASE_NUM"
            for i in "${!SWEEP_VARS[@]}"; do
                printf '%s=%s\n' "${SWEEP_VARS[$i]}" "${current_values[$i]}"
            done
        } >> "$case_file" || return 1

        COMBINATION_COUNT=$((COMBINATION_COUNT + 1))

        # Print summary
        if [ $DRY_RUN -eq 1 ] || [ $VERBOSE -eq 1 ]; then
            echo "Case $CASE_NUM:"
            for i in "${!SWEEP_VARS[@]}"; do
                echo "  ${SWEEP_VARS[$i]} = ${current_values[$i]}"
            done
            echo ""
        fi

        CASE_NUM=$((CASE_NUM + 1))
        return
    fi

    # Recursive case: iterate through values for current variable
    local values="${SWEEP_VALUES[$depth]}"
    IFS=',' read -ra value_array <<< "$values"

    for val in "${value_array[@]}"; do
        generate_combinations $((depth + 1)) "${current_values[@]+"${current_values[@]}"}" "$val" || return 1
    done
}

# Validate that required variables are set in parameter file
# Usage: validate_required_params <param1> <param2> ...
validate_required_params() {
    local missing=0

    for param in "$@"; do
        local var_name="PARAM_${param}"
        if [ -z "${!var_name}" ]; then
            echo "ERROR: Required parameter '$param' not found" >&2
            missing=1
        fi
    done

    return $missing
}

# Print all loaded parameters (for debugging)
print_params() {
    echo "Loaded parameters:"
    env | grep "^PARAM_" | sort | while IFS='=' read -r key value; do
        key="${key#PARAM_}"
        echo "  $key = $value"
    done
}
