"""Baseline unit test.

Exists so `pytest tests/unit` can never legitimately exit 5 ("no tests
collected"). With this file present, exit 5 always means collection itself
broke — which is a real failure the oracle should report, not absorb.
"""


def test_baseline_collection_works() -> None:
    assert True
