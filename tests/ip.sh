#!/bin/bash
# The address of the PC, for what goes to it without SSH.
"$(dirname "$0")/pc.sh" "hostname -I" | cut -d" " -f1
