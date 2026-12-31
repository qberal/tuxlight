#!/bin/bash
cd "$(dirname "$0")/.."; export $(cat out/session.env); exec ./linux/target/release/tuxlight ${1:-host} 2>>out/join.log
