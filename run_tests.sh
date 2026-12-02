#!/bin/bash
# Offline matcher checks. Does not build the app and does not link Core Audio.
set -euo pipefail
cd "$(dirname "$0")"
swiftc -swift-version 5 -o /tmp/aero-offline-recorder-detector-tests \
  App/Config.swift \
  App/MeetingDetector.swift \
  App/TranscriptFormat.swift \
  Tests/MeetingDetectorTests/AudioProcessesStub.swift \
  Tests/MeetingDetectorTests/main.swift
/tmp/aero-offline-recorder-detector-tests
