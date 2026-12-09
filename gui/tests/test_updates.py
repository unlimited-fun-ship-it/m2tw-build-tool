#!/usr/bin/env python3
"""Unit tests for the GitHub update checker (standard library only)."""
import io
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from gui.m2tw_build_manager import updates  # noqa: E402


class FakeResponse(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def fake_opener(payload):
    def opener(request, timeout=0):
        return FakeResponse(json.dumps(payload).encode('utf-8'))
    return opener


def test_parse_version():
    assert updates.parse_version('v0.0024') == (0, 24, 0)
    assert updates.parse_version('v0.0025') == (0, 25, 0)
    assert updates.parse_version('v1.2.3-rc1') == (1, 2, 3)


def test_newer_detection():
    result = updates.check_for_updates(
        'v0.0024', fopen=fake_opener({'tag_name': 'v0.0025'}))
    assert result.ok and result.newer
    assert 'Update available' in result.message()

    same = updates.check_for_updates(
        'v0.0025', fopen=fake_opener({'tag_name': 'v0.0025'}))
    assert same.ok and not same.newer
    assert 'Up to date' in same.message()


def test_error_handling():
    def failing(request, timeout=0):
        raise OSError('offline')
    result = updates.check_for_updates('v0.0025', fopen=failing)
    assert not result.ok
    assert 'could not reach GitHub' in result.message()


if __name__ == '__main__':
    test_parse_version()
    test_newer_detection()
    test_error_handling()
    print('update checker tests: OK')
