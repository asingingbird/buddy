"""Test support for the dev scripts' running-Buddy check; not a dev tool."""
import re
import subprocess


def fake_pgrep(processes):
    """A subprocess.run stand-in that answers pgrep over (name, command line)
    pairs: the pattern is matched against the process name, or against the
    whole command line with -f; -x anchors it and -i ignores case."""
    def run(args, **kwargs):
        assert args[0] == 'pgrep', args
        flags, pattern = set(args[1:-1]), args[-1]
        case = re.I if '-i' in flags else 0
        match = re.fullmatch if '-x' in flags else re.search
        found = any(match(pattern, line if '-f' in flags else name, case)
                    for name, line in processes)
        return subprocess.CompletedProcess(args, 0 if found else 1)
    return run
