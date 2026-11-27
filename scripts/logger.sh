#!/bin/sh

logger::log() {
  printf '[INFO] %s\n' "$*" >&3
}

logger::error() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}
