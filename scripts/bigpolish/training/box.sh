#!/bin/bash
# EC2 user data for the Spot GPU box that trains and scores the half-size
# model. Filled in by launch.sh. It runs STORE/jobs/NAME.sh in name order as
# they appear, once each, and copies each job's log to STORE/logs. It powers
# off at its deadline, or after IDLE_MINUTES without a job.
set -x
export STORE=__STORE__ WORK=/opt/half
deadline=__DEADLINE__
IDLE_MINUTES=25
shutdown -h +$(( (deadline - $(date +%s)) / 60 ))
mkdir -p $WORK/logs && cd $WORK
export HOME=/root HF_HOME=$WORK/huggingface HF_HUB_DISABLE_PROGRESS_BARS=1
source /opt/pytorch/bin/activate
idle_since=$(date +%s)
while true; do
  # Exact timestamps: a changed file of the same size is otherwise skipped.
  aws s3 sync $STORE/jobs jobs --exact-timestamps --only-show-errors
  aws s3 sync $STORE/code code --exact-timestamps --only-show-errors
  for job in $(ls jobs/*.sh 2>/dev/null | sort); do
    name=$(basename $job .sh)
    [ -e logs/$name.log ] && continue
    # A replacement box skips the jobs the lost one finished, but always needs its own setup.
    [ $name != 1-setup ] && aws s3 ls $STORE/finished/$name && { touch logs/$name.log; continue; }
    bash -eux $job > logs/$name.log 2>&1 &
    process=$!
    while kill -0 $process 2>/dev/null; do sleep 15; aws s3 cp logs/$name.log $STORE/logs/$name.log --only-show-errors; done
    wait $process; status=$?
    echo "EXIT $status" >> logs/$name.log
    aws s3 cp logs/$name.log $STORE/logs/$name.log --only-show-errors
    [ $status -eq 0 ] && echo done | aws s3 cp - $STORE/finished/$name
    idle_since=$(date +%s)
  done
  [ $(( $(date +%s) - idle_since )) -gt $(( IDLE_MINUTES * 60 )) ] && shutdown -h now
  sleep 10
done
