#!/bin/bash
set -e
xcodebuild -version; mkdir -p App/Resources
curl -fsSL -o App/Resources/efficientdet_lite0.tflite https://storage.googleapis.com/mediapipe-models/object_detector/efficientdet_lite0/float16/1/efficientdet_lite0.tflite
echo "4b59100025bea1235a84c1038879a6cccc9f6c49f5e41144e91e74d99e780993  App/Resources/efficientdet_lite0.tflite" | shasum -a 256 -c
which xcodegen || brew install --quiet xcodegen
xcodegen generate; pod install
