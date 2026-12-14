#!/usr/bin/env bash
#
# aws/build.sh — runs one build on a short-lived EC2 instance from the
# moq-media-builds CloudFormation stack (aws/stack.yaml) and leaves the
# binaries in s3://<bucket>/builds/<run id>/.
#
#   aws/build.sh [--wait] COMPONENT...   COMPONENT: ffmpeg, obs (x264 always)
#
#   aws/build.sh obs                       # launch and return
#   aws/build.sh --wait ffmpeg             # launch and wait for the result
#   aws/build.sh ffmpeg obs                # both on the same instance
#   FFMPEG_REF=my-branch aws/build.sh ffmpeg
#
# Each call is one instance: to build FFmpeg and OBS on separate instances,
# call it twice.
#
# It uploads this directory, as it is on disk, to the bucket and launches an
# instance whose user data (aws/instance-build.sh) builds with run.sh, uploads
# the result and terminates the instance. Uses the AWS CLI's current
# credentials and region. Options:
#
#   STACK        stack name (default moq-media-builds)
#   SUBNET_ID    subnet to launch in (default: the default VPC's)
#   MAX_MINUTES  upper bound on the instance's life, 20 to 60 (default 60)
#   plus the build options of run.sh: *_REPO, *_REF and
#   MOQ_CONGESTION_CONTROL.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STACK="${STACK:-moq-media-builds}"
MAX_MINUTES="${MAX_MINUTES:-60}"
if ! [[ "${MAX_MINUTES}" =~ ^[0-9]+$ ]] || (( MAX_MINUTES < 20 || MAX_MINUTES > 60 )); then
  echo "MAX_MINUTES must be between 20 and 60" >&2; exit 1
fi
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region || true)}}"
[[ -n "${REGION}" ]] || { echo "set AWS_REGION" >&2; exit 1; }
export AWS_DEFAULT_REGION="${REGION}"

USAGE="usage: aws/build.sh [--wait] ffmpeg|obs [ffmpeg|obs]"
WAIT=0
[[ "${1:-}" == "--wait" ]] && { WAIT=1; shift; }
(( $# > 0 )) || { echo "${USAGE}" >&2; exit 1; }
for component in "$@"; do
  [[ "${component}" == ffmpeg || "${component}" == obs ]] || { echo "${USAGE}" >&2; exit 1; }
done
COMPONENTS="$*"
# The components in the id keep two builds launched together apart.
RUN_ID="$(date -u +%Y%m%d-%H%M%S)-${COMPONENTS// /-}"

output() {
  aws cloudformation describe-stacks --stack-name "${STACK}" \
    --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text
}
BUCKET="$(output Bucket)"
LAUNCH_TEMPLATE="$(output LaunchTemplate)"
TOKEN_PARAMETER="$(output GitHubTokenParameter)"

# The token is only needed to build from a private fork: every default
# repository is public. Without the parameter the instance builds without one.
if ! aws ssm get-parameter --name "${TOKEN_PARAMETER}" --query Parameter.Name --output text \
    >/dev/null 2>&1; then
  TOKEN_PARAMETER=""
fi

# This directory, without build outputs, is what the instance builds from.
# COPYFILE_DISABLE and --no-xattrs keep macOS metadata (._* files) out of it.
COPYFILE_DISABLE=1 tar -czf - -C "${ROOT}" --no-xattrs \
    --exclude ./out --exclude ./work --exclude .DS_Store . \
  | aws s3 cp --quiet - "s3://${BUCKET}/sources/${RUN_ID}.tar.gz"

USER_DATA="$(mktemp)"
trap 'rm -f "${USER_DATA}"' EXIT
{
  echo '#!/bin/bash'
  for name in RUN_ID BUCKET TOKEN_PARAMETER MAX_MINUTES AWS_DEFAULT_REGION COMPONENTS \
              X264_REPO X264_REF FFMPEG_REPO FFMPEG_REF OBS_REPO OBS_REF OBS_TAGS_REPO \
              PLUGIN_REPO PLUGIN_REF MOQ5_REPO MOQ5_REF MOQ_CONGESTION_CONTROL; do
    [[ -n "${!name:-}" ]] && printf 'export %s=%q\n' "${name}" "${!name}"
  done
  cat "${ROOT}/aws/instance-build.sh"
} > "${USER_DATA}"

SUBNET_ARGS=()
[[ -n "${SUBNET_ID:-}" ]] && SUBNET_ARGS=(--subnet-id "${SUBNET_ID}")

INSTANCE="$(aws ec2 run-instances \
  --launch-template "LaunchTemplateId=${LAUNCH_TEMPLATE},Version=\$Latest" \
  "${SUBNET_ARGS[@]+"${SUBNET_ARGS[@]}"}" \
  --user-data "file://${USER_DATA}" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=moq-media-builds-${RUN_ID}}]" \
  --query 'Instances[0].InstanceId' --output text)"

DEST="s3://${BUCKET}/builds/${RUN_ID}"
echo "run ${RUN_ID} (${COMPONENTS}) on ${INSTANCE}"
echo "output:  ${DEST}/"
echo "status:  aws s3 cp ${DEST}/status -   (succeeded / failed, when it ends)"
echo "shell:   aws ssm start-session --target ${INSTANCE}   (log in /var/log/moq-media-build.log)"

(( WAIT )) || exit 0

echo "waiting (about half an hour)..."
while true; do
  sleep 60
  status="$(aws s3 cp --quiet "${DEST}/status" - 2>/dev/null || true)"
  if [[ -n "${status}" ]]; then
    echo "build ${status}"
    aws s3 ls "${DEST}/"
    [[ "${status}" == succeeded ]]
    exit
  fi
  state="$(aws ec2 describe-instances --instance-ids "${INSTANCE}" \
    --query 'Reservations[0].Instances[0].State.Name' --output text)"
  if [[ "${state}" == terminated ]]; then
    echo "the instance terminated without a status (a Spot interruption, or see" \
      "aws ec2 get-console-output --instance-id ${INSTANCE}); launch it again" >&2
    exit 1
  fi
done
