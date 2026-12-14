# moq-media-builds

Reproducible Linux builds of the encoders used by the MoQ benchmark:

- **moq-x264** ([qualabs/moq-x264](https://github.com/qualabs/moq-x264)): x264
  that inserts a latency SEI before the first slice of every frame.
- **FFmpeg** ([openmoq/FFmpeg](https://github.com/openmoq/FFmpeg), with the
  `moq` muxer) linked against moq-x264.
- **OBS** ([openmoq/obs-studio](https://github.com/openmoq/obs-studio)) with
  obs-x264 linked against moq-x264, plus the
  [obs-moq](https://github.com/openmoq/openmoq-plugin) plugin and OBS's own
  WHIP output.
- **libdatachannel**
  ([paullouisageneau/libdatachannel](https://github.com/paullouisageneau/libdatachannel)),
  built static so that WHIP output can be enabled.

FFmpeg and OBS are built from their sources **unchanged**: only the x264 they
link differs.

The latency SEI is always on; set `X264_LATENCY_SEI=0` in the environment of
the encoding process to turn it off.
- **SEI layout:** user_data_unregistered, UUID `benchmark-sei-ts`, then
  `t0_ns`, `frame_seq` and `frame_type` as ASCII hex (see
  `scripts/check-latency-sei.py`).
- **When t0 is stamped:** wall-clock time when the encoder returns the frame.

Everything runs inside a Docker image based on **Ubuntu 26.04**, which is also
the target: run the binaries on Ubuntu 26.04 x86_64.

Every source repository is public, and the defaults pin the commits of the
MHV'27 paper builds. The binaries those builds produced are published as the
`mhv27-paper-*` pre-releases of this repository, one per QUIC congestion
control, each with its `BUILDINFO.md` and `SHA256SUMS`. The paper builds
record FFmpeg as qualabs/moq-mpeg `3bca28af`; that commit has the same source
tree (`c6597bc0`) as openmoq/FFmpeg `b30809d1`, the default here.

## Requirements

- Docker. On Apple Silicon the image runs emulated (`linux/amd64`); a full
  build still takes about 20–30 minutes there.
- About 40 GB of free disk; 8 vCPU / 16 GB RAM recommended (OBS is the long
  part).
- No credentials: every default repository is public. `GITHUB_TOKEN` is only
  needed to build from a private fork, and is never written to disk or logs.

## Build

```bash
./run.sh ffmpeg        # or: obs, or: ffmpeg obs
```

Say what to build: `ffmpeg`, `obs`, or both. x264 is always built, and libmoq
with either.

The binaries land in `out/<timestamp>/`:

| File | Contents |
|---|---|
| `x264-<sha8>-linux-x86_64.tar.gz` | static PIC `libx264.a`, headers, `x264.pc`, `x264` CLI |
| `ffmpeg-<sha8>-x264-<sha8>-linux-x86_64.tar.gz` | `ffmpeg`, `ffprobe`, `COPYING.GPLv3`; x264, opus, OpenSSL and libmoq linked statically |
| `obs-studio-*.deb`, `obs-moq-*.deb` | OBS and the plugin |
| `BUILDINFO.md` | repository, ref and commit of every component, FFmpeg's source tree, and the QUIC congestion control |

Every step checks its output before moving on:
- **x264:** the CLI emits the SEI in every frame, and none with
  `X264_LATENCY_SEI=0`.
- **FFmpeg:** the same check through `-c:v libx264`, plus the presence of the
  `moq` muxer.
- **OBS:** `obs-x264.so` carries moq-x264 statically, does not need a shared
  `libx264` and does not export x264 symbols.

### Options

Set them in the environment of `run.sh`:

| Variable | Default |
|---|---|
| `X264_REPO` / `X264_REF` | `qualabs/moq-x264` / `648699ee2cd3fa57b4387aee9adaf6660cbc7fa1` |
| `FFMPEG_REPO` / `FFMPEG_REF` | `openmoq/FFmpeg` / `b30809d120253c004eda83ed4a6df18bfa34394d` |
| `OBS_REPO` / `OBS_REF` | `openmoq/obs-studio` / `d07a5781a7b9fbf5e3b08cfbdc31ff3344db6fc6` |
| `OBS_TAGS_REPO` | `obsproject/obs-studio` (release tags: OBS takes its version from `git describe` and the fork has none) |
| `PLUGIN_REPO` / `PLUGIN_REF` | `openmoq/openmoq-plugin` / `f9f42fc19faff1389dc67e4de52df3bfe748d8b4` |
| `LIBDATACHANNEL_REPO` / `LIBDATACHANNEL_REF` | `paullouisageneau/libdatachannel` / `v0.24.6` |
| `MOQ5_REPO` / `MOQ5_REF` | `qualabs/moq5` / `c55be9bc681cc356c748d9b95884e56beca82d98` (libmoq, tag `mhv27-paper-libmoq`) |
| `MOQ_CONGESTION_CONTROL` | `bbr`; also `bbr1`, `newreno`, `cubic`, `dcubic`, `prague`, `fastcc`, `c4` (compiled into libmoq) |
| `S3_URI` | unset; when set, the output is uploaded to `<S3_URI>/<timestamp>/` |

A ref can be a branch, a tag, a commit SHA or a ref like `refs/pull/12/merge`.

```bash
FFMPEG_REF=my-branch ./run.sh ffmpeg
```

### Incremental builds (`--dev`)

`./run.sh` builds from scratch every time. While working on the scripts, use
`--dev` instead:

```bash
./run.sh --dev obs
```

It keeps a container (`moq-media-dev`) and a volume with the sources and build
trees (`moq-media-work`) between runs, and mounts `./scripts` from the host.
x264 and libmoq are rebuilt only when their commit or script changes, and
FFmpeg and OBS rebuild only what changed. To start over:

```bash
docker rm -f moq-media-dev; docker volume rm moq-media-work
```

### Testing the output

```bash
./test.sh out/<timestamp>
```

Installs and runs the output in a clean `ubuntu:26.04` container, as on the
benchmark VM:
- **FFmpeg:** no missing libraries, `moq` muxer present, SEI on and off.
- **OBS:** both `.deb`s install with apt, OBS loads obs-moq and records a few
  seconds headless with obs-x264, with the SEI in every frame.


## Running it on AWS

`aws/stack.yaml` is a CloudFormation stack with what a build needs, and
`aws/build.sh` runs one build on a short-lived EC2 instance created from it.
Nothing runs between builds. Builds run on a `c7i.2xlarge` Spot instance by
default, a few US cents each; on-demand they cost about USD 0.15–0.36.

| Resource | Purpose |
|---|---|
| S3 bucket | `builds/<run id>/` holds binaries, `build.log` and `status`; `sources/` holds the copies of this directory the instances build from (expire after 7 days) |
| IAM role + instance profile | lets the instance read `sources/` and the optional token, write `builds/`, and accept Session Manager |
| Launch template | `c7i.2xlarge` (Spot unless `UseSpot=false`), latest Ubuntu 26.04 AMI, 60 GB gp3, terminates on poweroff |
| SSM parameter (optional, created by hand) | a GitHub token, as a SecureString, only to build from a private fork |

### One-time setup

AWS CLI v2 with credentials and a region:

```bash
aws cloudformation deploy --stack-name moq-media-builds \
  --template-file aws/stack.yaml --capabilities CAPABILITY_NAMED_IAM
```

To change the instance type, disk size or token parameter name, or to use
on-demand instances, add `--parameter-overrides InstanceType=… UseSpot=false`.

Only to build from a private fork, store a GitHub token (*Contents: Read-only*
on that fork) in the token parameter; `read -rs` keeps it out of the shell
history:

```bash
read -rs TOKEN && aws ssm put-parameter --name /moq-media-builds/github-token \
  --type SecureString --value "$TOKEN"; unset TOKEN
```

Spot instances cost about a third, but AWS can reclaim one with two minutes'
notice; that run ends without a `status` file and is simply launched again.
Spot has its own vCPU quota (*All Standard Spot Instance Requests*, code
`L-34B43A08`), which needs at least 8 for a `c7i.2xlarge`.

Permissions:
- **Deploying the stack** creates an IAM role and instance profile, so it needs
  IAM rights (e.g. `AdministratorAccess`); `PowerUserAccess` is not enough.
- **Launching builds** works with `PowerUserAccess` plus `iam:PassRole` on the
  instance role, which an admin can add to that permission set:

  ```json
  {"Effect": "Allow", "Action": "iam:PassRole",
   "Resource": "arn:aws:iam::<account>:role/moq-media-builds-instance",
   "Condition": {"StringEquals": {"iam:PassedToService": "ec2.amazonaws.com"}}}
  ```

### A build

```bash
aws/build.sh ffmpeg                       # FFmpeg on one instance
aws/build.sh obs                          # OBS on another
aws/build.sh --wait ffmpeg obs            # both on the same instance, and wait
FFMPEG_REF=my-branch aws/build.sh ffmpeg  # options as in run.sh
```

`aws/build.sh`:
1. uploads this directory as it is on disk, so local changes are built without
   pushing them anywhere;
2. launches an instance whose user data (`aws/instance-build.sh`) installs
   Docker, runs `run.sh`, uploads the output, the log and a `status` file to
   `s3://<bucket>/builds/<run id>/`, and powers off, which terminates the
   instance.

An instance never lives more than an hour: the build is stopped at 50 minutes
(status `failed`, log uploaded) and the instance powers off at 55 minutes from
boot whatever happens. `MAX_MINUTES` (20 to 60, default 60) lowers that bound.

`build.sh` prints the run id, the instance and the commands to check on it.
While it runs, `aws ssm start-session --target <instance>` opens a shell on it,
with no SSH or open ports.

Download the binaries:

```bash
aws s3 sync s3://<bucket>/builds/<run id>/ out/<run id>/
```

Deleting the stack keeps the bucket and its builds. Without CloudFormation,
any machine with Docker builds the same with `run.sh`, and `S3_URI` uploads the
result.

## Installing on the benchmark VM (Ubuntu 26.04 x86_64)

```bash
tar -xzf ffmpeg-*-linux-x86_64.tar.gz
./ffmpeg-*/ffmpeg -version

sudo apt install ./obs-studio-*.deb ./obs-moq-*.deb
xvfb-run -s "-screen 0 1920x1080x24" obs --startstreaming   # headless VM
```

Both packages install under `/usr/local` (OBS's default prefix; the plugin
follows it), so `obs` is `/usr/local/bin/obs`.

OBS needs a display: on a headless VM run it under Xvfb, which renders with
Mesa on the CPU.

## How the pieces are linked

- **FFmpeg** (`scripts/build-ffmpeg.sh`): built with moq-x264's `x264.pc` first
  in `PKG_CONFIG_PATH`. Third-party libraries are taken from a directory that
  only holds their `.a` files, so they link statically and the binary only
  needs glibc.
- **OBS** (`scripts/build-obs.sh`):
  - built and packaged with OBS's own `.github/scripts/build-ubuntu` and
    `package-ubuntu`.
  - With moq-x264 first in `PKG_CONFIG_PATH`, FindLibx264 picks its
    `libx264.a`, which ends up statically inside `obs-x264.so`.
  - The system FFmpeg OBS uses for other encoders keeps Ubuntu's `libx264`.
    That `libx264.so` is loaded into the same process, but it cannot take over
    obs-x264's calls: obs-x264 is linked with `-Wl,--exclude-libs,libx264.a`
    (through `LDFLAGS`), so it exports no x264 symbol and binds its x264 calls
    at link time.
  - obs-moq is built against that OBS install tree.
  - WHIP: OBS's `ubuntu` preset sets `ENABLE_WEBRTC: false`, since Ubuntu has
    no libdatachannel package, and a preset cache variable is re-applied on
    every configure, so `build-ubuntu` cannot be told otherwise. The tree it
    produces is configured a second time with `-DENABLE_WEBRTC=ON` and
    `LibDataChannel_DIR`, where an explicit `-D` wins; only `obs-webrtc` and
    the relink are rebuilt. Without it the package has no `obs-webrtc.so` and
    OBS cannot publish over WHIP.
- **libdatachannel** (`scripts/build-libdatachannel.sh`): static and PIC, with
  the WebSocket client, examples and tests off — OBS signals WHIP over libcurl
  and only uses the PeerConnection side. Static keeps the `.deb` free of a new
  runtime dependency.
  - Its installed `LibDataChannelConfig.cmake` declares no dependency of its
    own, which only works for a shared build. A static one exports
    `Threads::Threads` in its link interface, and obs-webrtc never calls
    `find_package(Threads)` itself — OBS does, but in `libobs/`, a sibling
    directory whose imported targets it does not inherit. The script appends
    the `find_dependency(Threads)` the package is missing and then configures
    a throwaway consumer the way obs-webrtc does, so a package that would
    break the OBS build fails here instead, in a second.
- **libmoq** (`scripts/build-libmoq.sh`): qualabs/moq5 in picoquic source-tree
  mode, static and PIC.

## Notes on the image

- `docker/tar` sends extraction to `bsdtar`. On Apple Silicon, GNU tar 1.35
  fails every extraction under amd64 emulation ("Function not implemented"),
  and OBS's build unpacks CEF with it. On a real x86_64 host it makes no
  difference.
- `libnspr4`, `libnss3` and `libxrandr2` are runtime libraries of OBS's
  prebuilt CEF, which OBS's scripts expect to be present, as they are on
  GitHub's runners.
- OBS's scripts only run with `CI` set, and the openmoq fork has no tags, so
  `build-all.sh` fetches release tags from `OBS_TAGS_REPO` for
  `git describe`.
