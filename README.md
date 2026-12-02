# Intelligent Traffic Signal Scheduling Simulator (Bash)

## Simple play mode

Run `bash play.sh`. Set the round-robin time quantum (TQ) for regular and rush hours, then optionally add your own cars. The hour mode switches automatically from recent traffic arrivals. Press Enter to move cars one tick, `a` to add more cars, or `q` to finish and see the report.

Example: enter `4` for regular-hour TQ, `2` for rush-hour TQ, `1` for North, then `AAARRR` for its vehicles. That burst immediately activates rush hour.

The simulator adds one background regular vehicle every two ticks, regardless of hour mode. A burst of eight or more arrivals within six ticks activates rush hour; when recent arrivals fall to three or fewer, it returns to regular hour. These thresholds are configurable in `config.sh`. Each arrival is sent to both algorithms at the same tick. You can add a vehicle string such as `AAAARRFAA` at any time.

The left panel uses the custom EMS scheduler; the right panel uses fixed-time round robin. They receive identical vehicle strings at the same simulation tick, release one vehicle per green tick, and use the same vehicle priority order.

## Full command mode

Run `bash compare.sh` for the numbered menu and extra commands.

## Files

- `config.sh`: traffic priorities, scoring weights, and timing settings.
- `ems_scheduler.sh`: adaptive EMS scheduling logic.
- `compare.sh`: shared simulation, display, reports, and both interactive modes. It loads the two files above.
- `play.sh`: standalone copy of all three scripts that starts in play mode.

When changing the modular scripts, update `play.sh` as well so both versions stay in sync.

## Input

The command mode asks for one choice at a time:

1. Choose `1` to add vehicles.
2. Choose a road: `1` North, `2` East, `3` South, or `4` West.
3. Enter a vehicle string such as `AAARRR`. The same string is added to that road in both simulations.
4. Choose `2` for one tick or `3` to run 20 ticks. Choose `4` for the report.

Vehicle letters and release priority, highest first: `F` Fire (60), `A` Ambulance (50), `C` Rescue (40), `P` Police (30), `S` School (20), `R` Regular (10). These values are configurable in `config.sh` and control both EMS scoring and release order within a green road. `C` means rescue because `R` is reserved for regular. Uppercase and lowercase input are accepted. While a run is active, enter `a` to pause and add a string through the same two prompts.

Each road shows its current queue as a string. For example, `N:AAARRR` means three ambulances followed by three regular vehicles waiting on North. A dash means empty. The road view shows the first 14 letters of a long queue; type `queues` to see every letter. `[G]` and `[R]` are the traffic lights. A crossing vehicle appears at the intersection as `{F}`, `{A}`, `{R}`, and so on; `{+}` means no vehicle crossed on that tick.

The play screen shows only roads and signals. Use the final report for statistics; in full command mode, type `scores` to inspect the four EMS scores.

## Vehicle release and scheduling

On each green tick, one vehicle leaves the green road. Within that road, the highest-priority type leaves first; vehicles of the same type leave in arrival order. Both algorithms follow this exact rule. During an all-red transition tick, no vehicle leaves.

EMS uses this configurable score for each nonempty road:

```text
EMS = priority_F*F + priority_A*A + priority_C*C
    + priority_R*R + priority_S*S + priority_P*P
    + 3*queue_length + 1*oldest_wait + 2*red_wait
```

Weights and timing limits are in `config.sh` (and included in `play.sh`). EMS selects the highest-score nonempty road, subject to a minimum green time and a maximum red wait to prevent starvation. Round robin rotates North → East → South → West, giving each road three green ticks by default. Every road change has one all-red tick. Set `FIXED_GREEN_TICKS=4 bash compare.sh` to change the fixed duration, or `TICK_DELAY=1 bash compare.sh` to slow automatic updates.

The report shows average satisfaction per vehicle type for EMS and round robin. Each passed vehicle scores `100 × SATISFACTION_WAIT_SCALE / (SATISFACTION_WAIT_SCALE + wait)`; waiting vehicles score zero. The report averages those scores across all vehicles of that type, so long queues reduce satisfaction even when a few cars pass. A passed vehicle keeps its score. With the default scale of 10 ticks, a 10-tick wait scores 50%. Throughput is vehicles passed per elapsed tick.

