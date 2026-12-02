#!/usr/bin/env python3
"""Compatibility wrapper; the automation lives in distribute_testflight.py."""
import runpy
from pathlib import Path

runpy.run_path(str(Path(__file__).with_name("distribute_testflight.py")), run_name="__main__")
