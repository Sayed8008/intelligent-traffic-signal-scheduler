#!/usr/bin/env bash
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
