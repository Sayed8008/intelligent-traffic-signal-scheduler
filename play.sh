#!/usr/bin/env bash
# Standalone play mode: config.sh, ems_scheduler.sh, and compare.sh combined.
set -u

# All durations are simulation ticks. Set any weight to 0 to disable it.
# Larger value means a vehicle is released sooner from a green road and
# contributes more to its road's EMS score.
PRIORITY_FIRE=60
PRIORITY_AMBULANCE=50
PRIORITY_RESCUE=40
PRIORITY_REGULAR=10
PRIORITY_SCHOOL=20
PRIORITY_POLICE=30
EMS_W_CONGESTION=3
EMS_W_OLDEST_WAIT=1
EMS_W_RED_WAIT=2
EMS_W_PRIORITY_WAIT=2
# A vehicle's satisfaction is 50% after this many waiting ticks.
SATISFACTION_WAIT_SCALE=10

EMS_MIN_GREEN_TICKS=2
EMS_MAX_RED_TICKS=8

# Hour mode follows shared vehicle arrivals in a recent tick window.
TRAFFIC_WINDOW_TICKS=6
RUSH_ENTER_ARRIVALS=8
RUSH_EXIT_ARRIVALS=3

# Source this file after config.sh. The caller supplies lane counts and waits.

declare -ag EMS_AMBULANCES EMS_FIRES EMS_RESCUES EMS_REGULAR EMS_SCHOOLS EMS_POLICE EMS_OLDEST_WAIT
declare -ag EMS_RED_TICKS EMS_SCORES EMS_TOTAL_WAIT

ems_init() {
    local lane
    for lane in 0 1 2 3; do
        EMS_AMBULANCES[lane]=0
        EMS_FIRES[lane]=0
        EMS_RESCUES[lane]=0
        EMS_REGULAR[lane]=0
        EMS_SCHOOLS[lane]=0
        EMS_POLICE[lane]=0
        EMS_OLDEST_WAIT[lane]=0
        EMS_TOTAL_WAIT[lane]=0
        EMS_RED_TICKS[lane]=0
        EMS_SCORES[lane]=0
    done
    EMS_PHASE=idle
    EMS_CURRENT=-1
    EMS_GREEN_TICKS=0
    EMS_CHOICE=-1
}

ems_queue_size() {
    local lane=$1
    EMS_QUEUE_SIZE=$((EMS_AMBULANCES[lane] + EMS_FIRES[lane] + EMS_RESCUES[lane] +
        EMS_REGULAR[lane] + EMS_SCHOOLS[lane] + EMS_POLICE[lane]))
}

ems_calculate_scores() {
    local lane
    for lane in 0 1 2 3; do
        ems_queue_size "$lane"
        if (( EMS_QUEUE_SIZE == 0 )); then
            EMS_SCORES[lane]=0
            continue
        fi
        EMS_SCORES[lane]=$((
            PRIORITY_AMBULANCE * EMS_AMBULANCES[lane] +
            PRIORITY_FIRE * EMS_FIRES[lane] +
            PRIORITY_RESCUE * EMS_RESCUES[lane] +
            PRIORITY_REGULAR * EMS_REGULAR[lane] +
            PRIORITY_SCHOOL * EMS_SCHOOLS[lane] +
            PRIORITY_POLICE * EMS_POLICE[lane] +
            EMS_W_CONGESTION * EMS_QUEUE_SIZE +
            EMS_W_OLDEST_WAIT * EMS_OLDEST_WAIT[lane] +
            EMS_W_PRIORITY_WAIT * EMS_TOTAL_WAIT[lane] +
            EMS_W_RED_WAIT * EMS_RED_TICKS[lane]
        ))
    done
}

# Pick a nonempty lane. A lane at the red-time limit takes precedence;
# otherwise highest EMS wins. Ties go to the longest-red lane, then index.
ems_pick_lane() {
    local lane forced=-1 best=-1
    EMS_CHOICE=-1
    for lane in 0 1 2 3; do
        ems_queue_size "$lane"
        (( EMS_QUEUE_SIZE > 0 )) || continue
        if (( EMS_RED_TICKS[lane] >= EMS_MAX_RED_TICKS )); then
            if (( forced < 0 || EMS_RED_TICKS[lane] > EMS_RED_TICKS[forced] )); then
                forced=$lane
            fi
        fi
        if (( best < 0 || EMS_SCORES[lane] > EMS_SCORES[best] ||
              (EMS_SCORES[lane] == EMS_SCORES[best] && EMS_RED_TICKS[lane] > EMS_RED_TICKS[best]) )); then
            best=$lane
        fi
    done
    if (( forced >= 0 )); then
        EMS_CHOICE=$forced
    else
        EMS_CHOICE=$best
    fi
}

ems_age_red_lanes() {
    local lane
    for lane in 0 1 2 3; do
        ems_queue_size "$lane"
        if (( EMS_QUEUE_SIZE == 0 )) || { [[ $EMS_PHASE == green ]] && (( lane == EMS_CURRENT )); }; then
            EMS_RED_TICKS[lane]=0
        else
            (( EMS_RED_TICKS[lane] += 1 ))
        fi
    done
}

# Call once per simulated tick. EMS_CURRENT is -1 during an all-red tick.
# A minimum green period and one all-red tick precede every lane change.
ems_step() {
    ems_calculate_scores
    if [[ $EMS_PHASE == all_red ]]; then
        ems_pick_lane
        EMS_CURRENT=$EMS_CHOICE
        if (( EMS_CURRENT >= 0 )); then
            EMS_PHASE=green
            EMS_GREEN_TICKS=1
        else
            EMS_PHASE=idle
            EMS_GREEN_TICKS=0
        fi
    elif [[ $EMS_PHASE == idle ]]; then
        ems_pick_lane
        EMS_CURRENT=$EMS_CHOICE
        if (( EMS_CURRENT >= 0 )); then
            EMS_PHASE=green
            EMS_GREEN_TICKS=1
        fi
    else
        ems_pick_lane
        if (( EMS_CHOICE < 0 )); then
            EMS_PHASE=idle
            EMS_CURRENT=-1
            EMS_GREEN_TICKS=0
        elif (( EMS_CHOICE != EMS_CURRENT && EMS_GREEN_TICKS >= EMS_MIN_GREEN_TICKS )); then
            EMS_PHASE=all_red
            EMS_CURRENT=-1
            EMS_GREEN_TICKS=0
        else
            (( EMS_GREEN_TICKS += 1 ))
        fi
    fi
    ems_age_red_lanes
}

# Two synchronized simulations: the same arrivals and movement rules.


declare -A QUEUES PASSED TOTAL_WAIT EMERGENCY_PASSED EMERGENCY_WAIT MAX_WAIT LAST_TYPE ARRIVALS_AT_TICK
declare -A TYPE_COUNT TYPE_WAIT TYPE_SAT_SUM
declare -a LANE_NAMES=(North East South West)
for algo in EMS ROUND_ROBIN; do
    PASSED[$algo]=0
    TOTAL_WAIT[$algo]=0
    EMERGENCY_PASSED[$algo]=0
    EMERGENCY_WAIT[$algo]=0
    MAX_WAIT[$algo]=0
    LAST_TYPE[$algo]='+'
    for type in F A C P S R; do
        TYPE_COUNT[$algo:$type]=0
        TYPE_WAIT[$algo:$type]=0
        TYPE_SAT_SUM[$algo:$type]=0
    done
    for lane in 0 1 2 3; do QUEUES[$algo:$lane]=''; done
done
TICK=0
ARRIVALS=0
PLAY_MODE=0
HOUR_MODE=manual
REGULAR_TQ=3
RUSH_TQ=2
RECENT_ARRIVALS=0
REGULAR_TICKS=0
RUSH_TICKS=0
FIXED_GREEN_TICKS=${FIXED_GREEN_TICKS:-3}
TICK_DELAY=${TICK_DELAY:-0.5}
FIXED_CURRENT=0
FIXED_PHASE=green
FIXED_ELAPSED=0
ems_init

usage() {
    printf '1 Add vehicles  2 Next tick  3 Run 20 ticks  4 Report  5 Quit  6 Redraw\n'
    printf 'Vehicle letters: F=Fire A=Ambulance C=Rescue R=Regular S=School P=Police\n'
    printf 'Release order: F > A > C > P > S > R (one vehicle per green tick).\n'
    printf 'You can also type add 0 AAARRR, step 5, run 20, queues, or scores. Direct lanes: 0=North, 1=East, 2=South, 3=West.\n'
    printf 'During a run, type a and Enter to pause and add vehicles.\n'
}

add_sequence() {
    local lane=$1 sequence=${2^^} quiet=${3:-0} algo index type
    if [[ ! $lane =~ ^[0-3]$ || ! $sequence =~ ^[FACRSP]+$ ]]; then
        printf 'Use lane 0-3 and a vehicle string using only F A C R S P (example: AAARRR).\n'
        return 1
    fi
    for algo in EMS ROUND_ROBIN; do
        for ((index=0; index<${#sequence}; index++)); do
            type=${sequence:index:1}
            QUEUES[$algo:$lane]+=" $type:$TICK"
        done
    done
    (( ARRIVALS += ${#sequence} ))
    ARRIVALS_AT_TICK[$TICK]=$(( ${ARRIVALS_AT_TICK[$TICK]:-0} + ${#sequence} ))
    (( quiet )) || printf 'Added %s to %s in both simulations.\n' "$sequence" "${LANE_NAMES[lane]}"
}

guided_add() {
    local choice sequence lane
    while true; do
        printf 'Choose road: 1 North, 2 East, 3 South, 4 West (Enter cancels) > '
        read -r choice || return 1
        [[ -z $choice ]] && return 0
        [[ $choice =~ ^[1-4]$ ]] && break
        printf 'Please enter 1, 2, 3, or 4.\n'
    done
    lane=$((choice - 1))
    printf 'F=Fire  A=Ambulance  C=Rescue  R=Regular  S=School  P=Police\n'
    while true; do
        printf 'Vehicle string for %s (example AAARRR; Enter cancels) > ' "${LANE_NAMES[lane]}"
        read -r sequence || return 1
        [[ -z $sequence ]] && return 0
        sequence=${sequence^^}
        if [[ $sequence =~ ^[FACRSP]+$ ]]; then
            add_sequence "$lane" "$sequence"
            return 0
        fi
        printf 'Use only F, A, C, R, S, P. C means Rescue; R means Regular.\n'
    done
}

lane_data() {
    local algo=$1 lane=$2 token type arrival wait
    local -a vehicles
    LANE_A=0 LANE_F=0 LANE_C=0 LANE_R=0 LANE_S=0 LANE_P=0 LANE_OLDEST=0 LANE_TOTAL_WAIT=0
    read -r -a vehicles <<< "${QUEUES[$algo:$lane]}"
    for token in "${vehicles[@]}"; do
        type=${token%%:*}
        arrival=${token#*:}
        wait=$((TICK - arrival))
        (( LANE_TOTAL_WAIT += wait ))
        (( wait > LANE_OLDEST )) && LANE_OLDEST=$wait
        case $type in
            A) (( LANE_A += 1 )) ;;
            F) (( LANE_F += 1 )) ;;
            C) (( LANE_C += 1 )) ;;
            R) (( LANE_R += 1 )) ;;
            S) (( LANE_S += 1 )) ;;
            P) (( LANE_P += 1 )) ;;
        esac
    done
}

refresh_ems() {
    local lane
    for lane in 0 1 2 3; do
        lane_data EMS "$lane"
        EMS_AMBULANCES[lane]=$LANE_A
        EMS_FIRES[lane]=$LANE_F
        EMS_RESCUES[lane]=$LANE_C
        EMS_REGULAR[lane]=$LANE_R
        EMS_SCHOOLS[lane]=$LANE_S
        EMS_POLICE[lane]=$LANE_P
        EMS_OLDEST_WAIT[lane]=$LANE_OLDEST
        EMS_TOTAL_WAIT[lane]=$LANE_TOTAL_WAIT
    done
}

fixed_step() {
    if [[ $FIXED_PHASE == all_red ]]; then
        FIXED_CURRENT=$(((FIXED_CURRENT + 1) % 4))
        FIXED_PHASE=green
        FIXED_ELAPSED=1
    elif (( FIXED_ELAPSED >= FIXED_GREEN_TICKS )); then
        FIXED_PHASE=all_red
        FIXED_ELAPSED=0
    else
        (( FIXED_ELAPSED += 1 ))
    fi
}

pass_vehicle() {
    local algo=$1 lane=$2 type index chosen=-1 token arrival wait priority best_priority=-1
    local -a vehicles
    read -r -a vehicles <<< "${QUEUES[$algo:$lane]}"
    # Both algorithms use exactly this movement rule.
    for index in "${!vehicles[@]}"; do
        type=${vehicles[index]%%:*}
        case $type in
            F) priority=$PRIORITY_FIRE ;;
            A) priority=$PRIORITY_AMBULANCE ;;
            C) priority=$PRIORITY_RESCUE ;;
            R) priority=$PRIORITY_REGULAR ;;
            S) priority=$PRIORITY_SCHOOL ;;
            P) priority=$PRIORITY_POLICE ;;
        esac
        if (( priority > best_priority )); then
            chosen=$index
            best_priority=$priority
        fi
    done
    (( chosen >= 0 )) || return 0
    token=${vehicles[chosen]}
    type=${token%%:*}
    arrival=${token#*:}
    wait=$((TICK - arrival))
    (( PASSED[$algo] += 1, TOTAL_WAIT[$algo] += wait ))
    (( TYPE_COUNT[$algo:$type] += 1, TYPE_WAIT[$algo:$type] += wait ))
    (( TYPE_SAT_SUM[$algo:$type] += 100000000 * SATISFACTION_WAIT_SCALE / (SATISFACTION_WAIT_SCALE + wait) ))
    (( wait > MAX_WAIT[$algo] )) && MAX_WAIT[$algo]=$wait
    if [[ $type == F || $type == A || $type == C || $type == P ]]; then
        (( EMERGENCY_PASSED[$algo] += 1, EMERGENCY_WAIT[$algo] += wait ))
    fi
    LAST_TYPE[$algo]=$type
    unset 'vehicles[chosen]'
    QUEUES[$algo:$lane]="${vehicles[*]}"
}

simulation_tick() {
    LAST_TYPE[EMS]='+'
    LAST_TYPE[ROUND_ROBIN]='+'
    if (( PLAY_MODE )); then
        generate_arrivals
        update_hour_mode
        if [[ $HOUR_MODE == rush ]]; then
            (( RUSH_TICKS += 1 ))
        else
            (( REGULAR_TICKS += 1 ))
        fi
    fi
    refresh_ems
    ems_step
    fixed_step
    (( EMS_CURRENT >= 0 )) && pass_vehicle EMS "$EMS_CURRENT"
    [[ $FIXED_PHASE == green ]] && pass_vehicle ROUND_ROBIN "$FIXED_CURRENT"
    (( TICK += 1 ))
}

generate_arrivals() {
    local lane
    # Background arrivals do not depend on the active hour mode. This lets
    # a user-added burst trigger rush hour and later return to regular hour.
    if (( TICK % 2 == 0 )); then
        lane=$(((TICK / 2) % 4))
        add_sequence "$lane" R 1
    fi
    if (( TICK > 0 && TICK % 12 == 0 )); then
        lane=$(((TICK / 12) % 4))
        add_sequence "$lane" S 1
    fi
}

update_hour_mode() {
    local first tick
    first=$((TICK - TRAFFIC_WINDOW_TICKS + 1))
    (( first < 0 )) && first=0
    RECENT_ARRIVALS=0
    for ((tick=first; tick<=TICK; tick++)); do
        (( RECENT_ARRIVALS += ${ARRIVALS_AT_TICK[$tick]:-0} ))
    done
    if (( RECENT_ARRIVALS >= RUSH_ENTER_ARRIVALS )); then
        HOUR_MODE=rush
    elif (( RECENT_ARRIVALS <= RUSH_EXIT_ARRIVALS )); then
        HOUR_MODE=regular
    fi
    if [[ $HOUR_MODE == rush ]]; then
        FIXED_GREEN_TICKS=$RUSH_TQ
    else
        FIXED_GREEN_TICKS=$REGULAR_TQ
    fi
}

remaining_data() {
    local algo=$1 lane token arrival wait
    local -a vehicles
    REMAINING=0 REMAINING_WAIT=0 REMAINING_EMERGENCY=0 REMAINING_EMERGENCY_WAIT=0 REMAINING_MAX=0
    for lane in 0 1 2 3; do
        read -r -a vehicles <<< "${QUEUES[$algo:$lane]}"
        for token in "${vehicles[@]}"; do
            arrival=${token#*:}
            wait=$((TICK - arrival))
            (( REMAINING += 1, REMAINING_WAIT += wait ))
            (( wait > REMAINING_MAX )) && REMAINING_MAX=$wait
            if [[ ${token%%:*} == F || ${token%%:*} == A || ${token%%:*} == C || ${token%%:*} == P ]]; then
                (( REMAINING_EMERGENCY += 1, REMAINING_EMERGENCY_WAIT += wait ))
            fi
        done
    done
}

queue_string() {
    local algo=$1 lane=$2 token
    local -a vehicles
    QUEUE_STRING=''
    read -r -a vehicles <<< "${QUEUES[$algo:$lane]}"
    for token in "${vehicles[@]}"; do
        QUEUE_STRING+=${token%%:*}
    done
    [[ -z $QUEUE_STRING ]] && QUEUE_STRING='-'
}

road_map() {
    local algo=$1 phase=$2 current=$3 lane center
    local -a strings=('-' '-' '-' '-') lights=('[R]' '[R]' '[R]' '[R]')
    for lane in 0 1 2 3; do
        queue_string "$algo" "$lane"
        strings[lane]=$QUEUE_STRING
        if (( ${#QUEUE_STRING} > 14 )); then
            strings[lane]="${QUEUE_STRING:0:11}..."
        fi
    done
    if [[ $phase == green ]] && (( current >= 0 )); then
        lights[current]='[G]'
    fi
    printf '                N:%s\n' "${strings[0]}"
    printf '                 ||\n'
    printf '                 ||\n'
    printf '                %s\n' "${lights[0]}"
    printf '                 ||\n'
    printf 'W:%-14s  E:%s\n' "${strings[3]}" "${strings[1]}"
    center="{${LAST_TYPE[$algo]}}"
    printf '   ======%s====%s====%s======\n' "${lights[3]}" "$center" "${lights[1]}"
    printf '                 ||\n'
    printf '                %s\n' "${lights[2]}"
    printf '                 ||\n'
    printf '                 ||\n'
    printf '                S:%s\n' "${strings[2]}"
}

panel() {
    local algo=$1 phase current
    if [[ $algo == EMS ]]; then
        phase=$EMS_PHASE current=$EMS_CURRENT
        printf 'EMS ADAPTIVE SCHEDULING\n'
    else
        phase=$FIXED_PHASE current=$FIXED_CURRENT
        printf 'ROUND ROBIN (TQ %d)\n' "$FIXED_GREEN_TICKS"
    fi
    if [[ $phase == green ]]; then
        printf 'Tick %-4d  GREEN: %-7s\n' "$TICK" "${LANE_NAMES[current]}"
    else
        printf 'Tick %-4d  ALL RED\n' "$TICK"
    fi
    road_map "$algo" "$phase" "$current"
}

render() {
    local row left right line
    local -a LEFT RIGHT
    refresh_ems
    ems_calculate_scores
    mapfile -t LEFT < <(panel EMS)
    mapfile -t RIGHT < <(panel ROUND_ROBIN)
    if [[ -t 1 ]]; then printf '\033[H\033[2J'; fi
    if (( PLAY_MODE )); then
        printf 'AUTO %s HOUR • TICK %d • %d ARRIVALS IN LAST %d TICKS\n\n' \
            "${HOUR_MODE^^}" "$TICK" "$RECENT_ARRIVALS" "$TRAFFIC_WINDOW_TICKS"
    else
        printf 'TRAFFIC SIMULATOR • TICK %d • SAME ARRIVALS\n\n' "$TICK"
    fi
    for ((row=0; row<${#LEFT[@]}; row++)); do
        left=${LEFT[row]}
        right=${RIGHT[row]:-}
        printf -v line '%-40s │ %s' "$left" "$right"
        if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
            line=${line//GREEN/$'\033[32mGREEN\033[0m'}
            line=${line//RED/$'\033[31mRED\033[0m'}
            line=${line//\[G\]/$'\033[32m[G]\033[0m'}
            line=${line//\[R\]/$'\033[31m[R]\033[0m'}
            line=${line//" G "/$' \033[32mG\033[0m '}
            line=${line//" R "/$' \033[31mR\033[0m '}
        fi
        printf '%s\n' "$line"
    done
    if (( PLAY_MODE )); then
        printf 'F Fire  A Ambulance  C Rescue  R Regular  S School  P Police\n'
        printf '\nArrivals: %d | Enter=move cars  a=add cars  q=finish\n' "$ARRIVALS"
    else
        printf '\nArrivals: %d | 1 add  2 next tick  3 run  4 report  5 quit\n' "$ARRIVALS"
    fi
}

print_report() {
    local algo difference magnitude percent direction
    local -A AVG EM_AVG MAX THROUGHPUT REM SAT
    for algo in EMS ROUND_ROBIN; do
        remaining_data "$algo"
        REM[$algo]=$REMAINING
        if (( ARRIVALS > 0 )); then
            AVG[$algo]=$(((TOTAL_WAIT[$algo] + REMAINING_WAIT) * 100 / ARRIVALS))
        else AVG[$algo]=0; fi
        if (( EMERGENCY_PASSED[$algo] + REMAINING_EMERGENCY > 0 )); then
            EM_AVG[$algo]=$(((EMERGENCY_WAIT[$algo] + REMAINING_EMERGENCY_WAIT) * 100 / (EMERGENCY_PASSED[$algo] + REMAINING_EMERGENCY)))
        else EM_AVG[$algo]=0; fi
        MAX[$algo]=${MAX_WAIT[$algo]}
        (( REMAINING_MAX > MAX[$algo] )) && MAX[$algo]=$REMAINING_MAX
        if (( TICK > 0 )); then THROUGHPUT[$algo]=$(((PASSED[$algo] * 1000 + TICK / 2) / TICK)); else THROUGHPUT[$algo]=0; fi
    done
    printf '\nTRAFFIC COMPARISON\n'
    printf '%d ticks | %d vehicles arrived in each simulation\n' "$TICK" "$ARRIVALS"
    if (( PLAY_MODE )); then
        printf 'Hours: %d regular ticks, %d rush ticks\n' "$REGULAR_TICKS" "$RUSH_TICKS"
        printf 'Round-robin green time: %d regular, %d rush ticks\n' "$REGULAR_TQ" "$RUSH_TQ"
    fi
    printf '\nPERFORMANCE\n'
    printf '%-32s %12s %12s\n' Metric EMS 'Round Robin'
    printf '%-32s %12d %12d\n' 'Passed' "${PASSED[EMS]}" "${PASSED[ROUND_ROBIN]}"
    printf '%-32s %12d %12d\n' 'Still waiting' "${REM[EMS]}" "${REM[ROUND_ROBIN]}"
    printf '%-32s %9d.%02d %9d.%02d\n' 'Average wait (ticks)' "$((AVG[EMS]/100))" "$((AVG[EMS]%100))" "$((AVG[ROUND_ROBIN]/100))" "$((AVG[ROUND_ROBIN]%100))"
    printf '%-32s %9d.%02d %9d.%02d\n' 'Emergency average wait (ticks)' "$((EM_AVG[EMS]/100))" "$((EM_AVG[EMS]%100))" "$((EM_AVG[ROUND_ROBIN]/100))" "$((EM_AVG[ROUND_ROBIN]%100))"
    printf '%-32s %12d %12d\n' 'Longest wait (ticks)' "${MAX[EMS]}" "${MAX[ROUND_ROBIN]}"
    printf '%-32s %8d.%03d %8d.%03d\n' 'Throughput (vehicles/tick)' "$((THROUGHPUT[EMS]/1000))" "$((THROUGHPUT[EMS]%1000))" "$((THROUGHPUT[ROUND_ROBIN]/1000))" "$((THROUGHPUT[ROUND_ROBIN]%1000))"
    printf '\nSATISFACTION BY VEHICLE TYPE\n'
    printf '%-13s %10s %12s\n' Type EMS 'Round Robin'
    local type type_name multiplier avg_sat algo lane token wait type_total type_score cents
    local -a pending
    for type in F A C P S R; do
        case $type in
            F) type_name=Fire; multiplier=$PRIORITY_FIRE ;;
            A) type_name=Ambulance; multiplier=$PRIORITY_AMBULANCE ;;
            C) type_name=Rescue; multiplier=$PRIORITY_RESCUE ;;
            P) type_name=Police; multiplier=$PRIORITY_POLICE ;;
            S) type_name=School; multiplier=$PRIORITY_SCHOOL ;;
            R) type_name=Regular; multiplier=$PRIORITY_REGULAR ;;
        esac
        # Passed vehicles earn 100*scale/(scale+wait); waiting vehicles earn 0.
        for algo in EMS ROUND_ROBIN; do
            type_total=${TYPE_COUNT[$algo:$type]}
            type_score=${TYPE_SAT_SUM[$algo:$type]}
            for lane in 0 1 2 3; do
                read -r -a pending <<< "${QUEUES[$algo:$lane]}"
                for token in "${pending[@]}"; do
                    [[ ${token%%:*} == "$type" ]] || continue
                    (( type_total += 1 ))
                done
            done
            if (( type_total > 0 )); then
                cents=$(((type_score / type_total + 5000) / 10000))
                if (( TYPE_COUNT[$algo:$type] == 0 )); then
                    SAT[$algo:$type]='0.00%'
                elif (( cents == 0 )); then
                    SAT[$algo:$type]='<0.01%'
                else
                    printf -v avg_sat '%d.%02d%%' "$((cents / 100))" "$((cents % 100))"
                    SAT[$algo:$type]=$avg_sat
                fi
            else
                SAT[$algo:$type]='N/A'
            fi
        done
        printf '%-13s %10s %12s\n' "$type_name" "${SAT[EMS:$type]}" "${SAT[ROUND_ROBIN:$type]}"
    done
    printf 'Queued vehicles score 0; N/A means none arrived.\n'
    printf '\nSUMMARY\n'
    difference=$((PASSED[EMS] - PASSED[ROUND_ROBIN]))
    if (( difference > 0 )); then printf 'EMS passed %d more vehicles.\n' "$difference"
    elif (( difference < 0 )); then printf 'EMS passed %d fewer vehicles.\n' "$((-difference))"
    else printf 'Both passed the same number of vehicles.\n'; fi
    if (( AVG[ROUND_ROBIN] == AVG[EMS] )); then
        printf 'Average wait: the same for both.\n'
    elif (( AVG[ROUND_ROBIN] > 0 )); then
        difference=$((AVG[ROUND_ROBIN] - AVG[EMS]))
        magnitude=${difference#-}
        percent=$(((magnitude * 10000 + AVG[ROUND_ROBIN] / 2) / AVG[ROUND_ROBIN]))
        if (( difference >= 0 )); then direction=lower; else direction=higher; fi
        printf 'EMS average wait: %d.%02d%% %s.\n' "$((percent / 100))" "$((percent % 100))" "$direction"
    else
        printf 'EMS average wait change: N/A (round robin wait is zero).\n'
    fi
    if (( PASSED[ROUND_ROBIN] == PASSED[EMS] )); then
        printf 'Throughput: the same for both.\n'
    elif (( PASSED[ROUND_ROBIN] > 0 )); then
        difference=$((PASSED[EMS] - PASSED[ROUND_ROBIN]))
        magnitude=${difference#-}
        percent=$(((magnitude * 10000 + PASSED[ROUND_ROBIN] / 2) / PASSED[ROUND_ROBIN]))
        if (( difference >= 0 )); then direction=higher; else direction=lower; fi
        printf 'EMS throughput: %d.%02d%% %s.\n' "$((percent / 100))" "$((percent % 100))" "$direction"
    else
        printf 'EMS throughput change: N/A (round robin passed none).\n'
    fi
}

show_queues() {
    local algo lane
    for algo in EMS ROUND_ROBIN; do
        printf '%s full queues:\n' "$algo"
        for lane in 0 1 2 3; do
            queue_string "$algo" "$lane"
            printf '  %-5s %s\n' "${LANE_NAMES[lane]}" "$QUEUE_STRING"
        done
    done
}

show_scores() {
    local lane
    refresh_ems
    ems_calculate_scores
    printf 'EMS scores at tick %d:\n' "$TICK"
    for lane in 0 1 2 3; do
        printf '  %-5s %d\n' "${LANE_NAMES[lane]}" "${EMS_SCORES[lane]}"
    done
}

handle_command() {
    local command=${1:-} arg1=${2:-} arg2=${3:-} arg3=${4:-} extra=${5:-}
    case $command in
        1|a|add)
            if [[ -z $arg1 ]]; then guided_add; else add_sequence "$arg1" "$arg2"; fi
            render ;;
        2|step)
            [[ ${arg1:-1} =~ ^[1-9][0-9]*$ ]] || { printf 'Count must be positive.\n'; return 1; }
            for ((step=0; step<${arg1:-1}; step++)); do simulation_tick; done
            render ;;
        3|run)
            [[ ${arg1:-20} =~ ^[1-9][0-9]*$ ]] || { printf 'Count must be positive.\n'; return 1; }
            run_ticks "${arg1:-20}" ;;
        6|status) render ;;
        4|report) print_report ;;
        queues) show_queues ;;
        scores) show_scores ;;
        help) usage ;;
        5|quit|exit) return 2 ;;
        '') ;;
        *) printf 'Unknown command. Type help.\n' ;;
    esac
}

run_ticks() {
    local count=$1 index command arg1 arg2 arg3 extra
    for ((index=0; index<count; index++)); do
        simulation_tick
        render
        if [[ -t 0 ]]; then
            printf 'Running: enter a to add vehicles, or press Enter to continue > '
            if read -r -t "$TICK_DELAY" command arg1 arg2 arg3 extra; then
                if [[ $command == a || $command == 1 || $command == add ]]; then
                    if [[ -z ${arg1:-} ]]; then
                        guided_add || true
                    else
                        add_sequence "${arg1:-}" "${arg2:-}" || true
                    fi
                    render
                elif [[ $command == quit || $command == exit ]]; then
                    break
                fi
            fi
        fi
    done
    print_report
}

read_quantum() {
    local label=$1 default=$2 entered
    while true; do
        printf '%s round-robin TQ [%d] > ' "$label" "$default"
        read -r entered || return 1
        [[ -z $entered ]] && entered=$default
        if [[ $entered =~ ^[1-9][0-9]*$ ]]; then
            QUANTUM_VALUE=$entered
            return 0
        fi
        printf 'Enter a positive whole number of ticks.\n'
    done
}

configure_play() {
    printf 'Vehicle priority: F Fire %d > A Ambulance %d > C Rescue %d\n' \
        "$PRIORITY_FIRE" "$PRIORITY_AMBULANCE" "$PRIORITY_RESCUE"
    printf '                  P Police %d > S School %d > R Regular %d\n' \
        "$PRIORITY_POLICE" "$PRIORITY_SCHOOL" "$PRIORITY_REGULAR"
    read_quantum 'Regular-hour' 3 || return 1
    REGULAR_TQ=$QUANTUM_VALUE
    read_quantum 'Rush-hour' 2 || return 1
    RUSH_TQ=$QUANTUM_VALUE
    HOUR_MODE=regular
    FIXED_GREEN_TICKS=$REGULAR_TQ
    printf 'Hour mode switches automatically: rush at %d arrivals in %d ticks, regular at %d or fewer.\n' \
        "$RUSH_ENTER_ARRIVALS" "$TRAFFIC_WINDOW_TICKS" "$RUSH_EXIT_ARRIVALS"
}

play_loop() {
    local action
    configure_play || return 0
    PLAY_MODE=1
    printf 'Add your own cars now, or press Enter to begin with automatic traffic.\n'
    guided_add || return 0
    update_hour_mode
    render
    while true; do
        printf 'Press Enter, a, or q > '
        read -r action || break
        case $action in
            '') simulation_tick; render ;;
            a|A) guided_add || break; update_hour_mode; render ;;
            q|Q) break ;;
            *) printf 'Use Enter to move cars, a to add, or q to finish.\n' ;;
        esac
    done
    print_report
}

main() {
    local command arg1 arg2 arg3 extra result
    usage
    render
    while true; do
        printf 'Choose 1-6 (or type a command) > '
        read -r command arg1 arg2 arg3 extra || break
        handle_command "$command" "$arg1" "$arg2" "$arg3" "$extra"
        result=$?
        (( result == 2 )) && break
    done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    play_loop
fi
