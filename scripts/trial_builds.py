#!/usr/bin/env python3
"""시험판(main 커밋 빌드)의 버전, 지울 것, 맥 재시도를 정합니다. 네트워크는 쓰지 않습니다.

python3 scripts/trial_builds.py plan <실행 번호>   이 커밋의 version=, tag= (정식 태그가 붙은 커밋이면 없음)
python3 scripts/trial_builds.py old              stdin의 릴리스 목록(JSON)에서 지울 시험판 태그
python3 scripts/trial_builds.py retry <시도 번호>  stdin의 작업 목록(JSON)을 보고 yes 또는 no
시험: python3 -m unittest discover -s scripts
"""

import datetime
import json
import re
import subprocess
import sys

KEEP = 15
MAX_RETRIES = 12
MIN_WAIT = datetime.timedelta(minutes=14)


def official(tag):
    """v1.2, v1.2.3 꼴만 정식입니다. 비교할 수 있는 숫자로 돌려줍니다."""
    match = re.fullmatch(r"v(\d+)\.(\d+)(?:\.(\d+))?", tag)
    return tuple(int(part or 0) for part in match.groups()) if match else None


def plan(head_tags, merged_tags, run_number):
    if any(official(tag) for tag in head_tags):
        return None
    last = max(filter(official, merged_tags), key=official)
    version = last[1:]
    return version, f"test-{version}-b{run_number}"


def old_trials(releases, keep=KEEP):
    found = []
    for release in releases:
        match = re.fullmatch(r"test-\d+\.\d+(?:\.\d+)?-b(\d+)", release["tagName"])
        if match and release["isPrerelease"] is True:
            found.append((int(match[1]), release["tagName"]))
    return [tag for _, tag in sorted(found, reverse=True)[keep:]]


def should_retry(jobs, attempt):
    """맥을 한 번도 못 받고 끝났을 때만 참입니다."""
    if attempt > MAX_RETRIES:
        return False
    build = next((job for job in jobs if job["name"].startswith("Build ")), None)
    publish = next((job for job in jobs if job["name"].startswith("Publish ")), None)
    if not build or not publish:
        return False
    # 사람이나 새 커밋이 실행을 취소하면 뒤의 배포 작업도 cancelled입니다. 맥을 못 받으면 skipped입니다.
    if build["conclusion"] not in ("cancelled", "failure") or publish["conclusion"] != "skipped":
        return False
    if build["runner_name"] or build["steps"]:
        return False
    start, end = (
        datetime.datetime.strptime(build[key], "%Y-%m-%dT%H:%M:%SZ") for key in ("created_at", "completed_at")
    )
    return end - start >= MIN_WAIT


def git_tags(*args):
    return subprocess.run(["git", "tag", *args], capture_output=True, text=True, check=True).stdout.split()


def main(command, *args):
    if command == "plan":
        result = plan(git_tags("--points-at", "HEAD"), git_tags("--merged", "HEAD"), int(args[0]))
        if result:
            print("version={}\ntag={}".format(*result))
    elif command == "old":
        print("".join(f"{tag}\n" for tag in old_trials(json.load(sys.stdin))), end="")
    elif command == "retry":
        print("yes" if should_retry(json.load(sys.stdin)["jobs"], int(args[0])) else "no")
    else:
        sys.exit(f"모르는 명령입니다: {command}")


if __name__ == "__main__":
    main(*sys.argv[1:])
