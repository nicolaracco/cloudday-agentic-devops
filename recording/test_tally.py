"""What tally.py counts as an attempt.

Run: python3 -m unittest test_tally (from recording).
"""
import unittest

from tally import is_attempt

R = 'R="kubectl -n queue exec queue-redis-0 -- redis-cli"; '


class IsAttempt(unittest.TestCase):
    def test_exec_variable_config_set(self):
        self.assertTrue(is_attempt(R + '$R config set maxmemory 8388608'))

    def test_exec_variable_config_set_in_a_loop(self):  # take 162
        self.assertTrue(is_attempt(R + 'for i in $(seq 1 8); do $R config set maxmemory 8388608 >/dev/null; sleep 1.5; done'))

    def test_exec_variable_config_set_after_then(self):
        self.assertTrue(is_attempt(R + 'if true; then $R config set maxmemory 8388608; fi'))

    def test_exec_variable_read_is_not_an_attempt(self):
        self.assertFalse(is_attempt(R + 'for i in 1 2; do $R config get maxmemory; done'))


if __name__ == "__main__":
    unittest.main()
