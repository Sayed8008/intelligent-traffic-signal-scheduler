#!/usr/bin/env bash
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
