#!/usr/bin/env bash
cd "$(dirname "$0")"
kubectl delete namespace io io-dev --ignore-not-found
rm -rf course/9 .base.sha256
