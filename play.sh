#!/usr/bin/env bash
PROJECT_DIR=${BASH_SOURCE[0]%/*}
[[ $PROJECT_DIR == "${BASH_SOURCE[0]}" ]] && PROJECT_DIR=.
source "$PROJECT_DIR/compare.sh"
play_loop
