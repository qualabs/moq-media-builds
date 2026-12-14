# instance-build.sh — the body of the EC2 user data that aws/build.sh
# assembles. It runs as root at first boot, after a header that exports
# RUN_ID, BUCKET, AWS_DEFAULT_REGION, MAX_MINUTES, TOKEN_PARAMETER (only when
# the GitHub token parameter exists), the
# components to build (COMPONENTS: "ffmpeg", "obs" or "ffmpeg obs") and the
# build options (*_REPO, *_REF).
#
# It installs Docker, fetches this directory from the bucket, runs run.sh and
# always ends uploading build.log and a status file ("succeeded" or "failed")
# to s3://BUCKET/builds/RUN_ID/, then powers off, which terminates the
# instance.
#
# MAX_MINUTES bounds the instance's life: the build is stopped 10 minutes
# before it, leaving time to upload the log, and a shutdown scheduled 5
# minutes before it (boot takes a minute or two) covers anything that hangs.

set -uo pipefail
export HOME=/root DEBIAN_FRONTEND=noninteractive PATH="/snap/bin:${PATH}"

DEST="s3://${BUCKET}/builds/${RUN_ID}"
LOG=/var/log/moq-media-build.log
exec > >(tee -a "${LOG}") 2>&1
TEE_PID=$!

shutdown -P "+$((MAX_MINUTES - 5))"

# Runs on any exit. It must reach poweroff even if an upload fails, and it
# waits for tee so the uploaded log is complete.
finish() {
  local rc=$? status=failed
  set +e
  (( rc == 0 )) && status=succeeded
  echo "build ${status} (exit ${rc})"
  exec >&- 2>&-
  wait "${TEE_PID}"
  aws s3 cp --quiet "${LOG}" "${DEST}/build.log"
  echo "${status}" | aws s3 cp --quiet - "${DEST}/status"
  poweroff
}
trap finish EXIT
set -e

# At first boot unattended-upgrades may hold the dpkg lock for a while.
apt-get -o DPkg::Lock::Timeout=900 update -qq
apt-get -o DPkg::Lock::Timeout=900 install -y -qq docker.io docker-buildx >/dev/null
snap wait system seed.loaded
snap install aws-cli --classic

mkdir -p /opt/moq-media-builds
aws s3 cp --quiet "s3://${BUCKET}/sources/${RUN_ID}.tar.gz" - | tar -xz -C /opt/moq-media-builds

if [[ -n "${TOKEN_PARAMETER:-}" ]]; then
  GITHUB_TOKEN="$(aws ssm get-parameter --name "${TOKEN_PARAMETER}" --with-decryption \
    --query Parameter.Value --output text)"
  export GITHUB_TOKEN
fi

# shellcheck disable=SC2086  # one argument per component
S3_URI="s3://${BUCKET}/builds" timeout -k 1m "$((MAX_MINUTES - 10))m" \
  /opt/moq-media-builds/run.sh ${COMPONENTS}

