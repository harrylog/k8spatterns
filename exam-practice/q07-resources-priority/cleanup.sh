#!/usr/bin/env bash
cd "$(dirname "$0")"
kubectl delete namespace amalthea --ignore-not-found
kubectl delete priorityclass amalthea-high --ignore-not-found
rm -rf course
