"""Loads scripts/easm.py by path: it is a standalone script, not an installed package."""

import importlib.util
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "easm.py"


def load_easm():
    spec = importlib.util.spec_from_file_location("easm", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    sys.modules["easm"] = module
    spec.loader.exec_module(module)
    return module


@pytest.fixture(scope="session")
def easm():
    return load_easm()
