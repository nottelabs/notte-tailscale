"""Write the headscale versions of policy/notte.hujson.

Usage: make_policy.py POLICY OUT_DIR

headscale (v0.29) accepts the real policy except for one value: it has no
autogroup:admin, so tagOwners cannot name it. This script copies the real
policy and replaces that owner with the test user "admin@", and nothing
else, so the test runs the real grants, autoApprovers and tests sections.

It writes two files to OUT_DIR:
  notte.hujson  the policy headscale runs with,
  broad.hujson  the same policy plus a rule that lets every device reach
                every other device. headscale must reject it, because the
                policy's tests forbid tag:notte-exit and tag:notte from
                reaching tag:notte-exit.
"""

import os
import sys

OWNER = '["autogroup:admin"]'
TEST_OWNER = '["admin@"]'
BROAD_RULE = '\t"acls": [{"action": "accept", "src": ["*"], "dst": ["*:*"]}],\n'


def main() -> None:
    policy_path, out_dir = sys.argv[1:3]
    with open(policy_path) as f:
        policy = f.read()

    count = policy.count(OWNER)
    if count != 2:
        sys.exit(
            f"expected {OWNER} twice in {policy_path} (the two tagOwners entries), "
            f"found it {count} times; update tests/integration/make_policy.py"
        )
    adapted = policy.replace(OWNER, TEST_OWNER)

    # The policy object starts on the first line that is exactly "{".
    lines = adapted.splitlines(keepends=True)
    try:
        start = next(i for i, line in enumerate(lines) if line.rstrip("\n") == "{")
    except StopIteration:
        sys.exit(f"no line with a lone '{{' in {policy_path}")
    broad = "".join(lines[: start + 1] + [BROAD_RULE] + lines[start + 1 :])

    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "notte.hujson"), "w") as f:
        f.write(adapted)
    with open(os.path.join(out_dir, "broad.hujson"), "w") as f:
        f.write(broad)


if __name__ == "__main__":
    main()
