#!/bin/bash
cd "$(dirname "$0")/.."; export $(cat out/session.env); exec gdbus call --session -d org.gnome.Shell -o /org/gnome/Shell -m org.gnome.Shell.Eval "$1"
