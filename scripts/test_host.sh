#!/bin/bash
# Host-side (macOS) regression tests. No device or installed package is touched.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> install routing"
python3 tests/install_routing_test.py

echo "==> text input fallback"
python3 tests/text_input_fallback_test.py

echo "==> UI element serializer"
python3 tests/ui_element_serializer_test.py

echo "==> preferences localization"
python3 tests/prefs_localization_test.py

echo "==> OCR unit"
bash scripts/test_ocr_unit.sh

echo "All host tests passed."
